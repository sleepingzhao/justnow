import AppKit
import ApplicationServices

/// Use the frontmost window and, when exposed, its focused control.
/// Never inspect the editor's contents, selection or UI tree.
struct PasteTarget {
    let pid: pid_t
    let window: AXUIElement
    let field: AXUIElement?

    private func sameWindow(as other: PasteTarget) -> Bool {
        pid == other.pid && CFEqual(window, other.window)
    }

    func matches(_ other: PasteTarget?) -> Bool {
        guard let other, sameWindow(as: other) else { return false }
        switch (field, other.field) {
        case (nil, nil): return true
        case let (a?, b?): return CFEqual(a, b)
        default: return false
        }
    }

    enum Probe {
        case ready(PasteTarget)
        case denied, missingWindow, missingField, busy, changed

        var target: PasteTarget? {
            if case .ready(let value) = self { return value }
            return nil
        }

        var copyReason: String {
            switch self {
            case .denied: return "未获应用控制权限"
            case .missingWindow: return "未识别原窗口"
            case .missingField: return "未识别输入框"
            case .busy: return "应用未及时响应"
            case .changed: return "输入位置已改变"
            case .ready: return ""
            }
        }
    }

    // Keep these bounded AX calls off the AppKit event loop and independent
    // of the folder dialog worker's traversal and access-denied latch.
    private static let worker = DispatchQueue(label: "app.justnow.paste", qos: .userInitiated)

    static func capture(pid: pid_t, restoring original: PasteTarget? = nil) async -> Probe {
        let start = ProcessInfo.processInfo.systemUptime
        let deadline = start + (original == nil ? 0.48 : 0.36)
        let cancellation = OperationToken()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                worker.async {
                    let reader = FocusReader(pid: pid, deadline: deadline, cancelled: cancellation)
                    let result = reader.capture(restoring: original)
                    continuation.resume(returning: result)
                }
            }
        } onCancel: { cancellation.cancel() }
    }

    // The diagnostic uses the same read-only checks as the shortcut.
    static func diagnostic() -> String {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return "no app" }
        let reader = FocusReader(pid: pid, deadline: ProcessInfo.processInfo.systemUptime + 0.4,
                                 cancelled: OperationToken())
        switch reader.capture(restoring: nil) {
        case .ready(let target):
            return target.field == nil ? "stable window available" : "window and focus available"
        case .missingWindow: return "window unavailable"
        case .missingField: return "focus unavailable"
        case .denied: return "access denied"
        case .busy: return "no response"
        case .changed: return "app changed"
        }
    }

    @MainActor
    func sendPaste(version: Int) -> Bool {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: 9, keyDown: false),
              AX.authorized(pid), NSPasteboard.general.changeCount == version else { return false }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }
}

private final class FocusReader {
    typealias Probe = PasteTarget.Probe
    let pid: pid_t
    let deadline: TimeInterval
    let cancelled: OperationToken
    private let app: AXUIElement
    private var denied = false
    private var failed = false
    private var observedWindow: AXUIElement?
    private var observedField: AXUIElement?

    init(pid: pid_t, deadline: TimeInterval, cancelled: OperationToken) {
        self.pid = pid
        self.deadline = deadline
        self.cancelled = cancelled
        app = AXUIElementCreateApplication(pid)
    }

    private var remaining: TimeInterval { deadline - ProcessInfo.processInfo.systemUptime }

    private func permit(_ element: AXUIElement) -> Bool {
        var owner: pid_t = 0
        guard !cancelled.cancelled, !denied, remaining > 0,
              AXUIElementGetPid(element, &owner) == .success, owner == pid,
              AX.authorized(pid) else { return false }
        return AXUIElementSetMessagingTimeout(element, Float(min(0.12, max(0.001, remaining)))) == .success
    }

    private func element(_ node: AXUIElement, _ key: String) -> AXUIElement? {
        guard !failed, permit(node) else { failed = true; return nil }
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(node, key as CFString, &value) {
        case .success: break
        case .apiDisabled: denied = true; return nil
        case .noValue, .attributeUnsupported, .notImplemented: return nil
        default: failed = true; return nil
        }
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { failed = true; return nil }
        let result = value as! AXUIElement
        var owner: pid_t = 0
        guard AXUIElementGetPid(result, &owner) == .success, owner == pid else { failed = true; return nil }
        return result
    }

    private func sample() -> Probe {
        failed = false
        guard !cancelled.cancelled, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              pid != getpid() else { return .changed }
        guard !denied, AX.authorized(pid) else { return .denied }

        let window = element(app, "AXFocusedWindow")
        if let window, let observedWindow, !CFEqual(window, observedWindow) { return .changed }
        var field = element(app, "AXFocusedUIElement")
        if let window, field == nil || AX.same(window, field) || AX.same(app, field) {
            field = element(window, "AXFocusedUIElement")
        }
        // A focused editor can give us its containing window even when the
        // app-level AXFocusedWindow is temporarily unavailable.
        let owner = window ?? field.flatMap { element($0, "AXWindow") }
        guard !denied, AX.authorized(pid) else { return .denied }
        if AX.same(owner, field) || AX.same(app, field) { field = nil }
        // A retry can fill in a missing handle, but must never adopt a
        // different editor or window discovered partway through a request.
        if let owner, let observedWindow, !CFEqual(owner, observedWindow) { return .changed }
        if let field, let observedField, !CFEqual(field, observedField) { return .changed }
        observedWindow = observedWindow ?? owner
        observedField = observedField ?? field
        // A timeout, malformed response or foreign element is never evidence
        // that an application simply lacks a separate focused control.
        guard !failed else { return .busy }
        guard let owner, !CFEqual(app, owner) else { return .missingWindow }
        if field == nil, observedField != nil { return .missingField }
        return .ready(PasteTarget(pid: pid, window: owner, field: field))
    }

    func capture(restoring original: PasteTarget?) -> Probe {
        observedWindow = original?.window
        observedField = original?.field
        // Allow the nonactivating search panel to release keyboard focus.
        if original != nil { Thread.sleep(forTimeInterval: 0.035) }
        let result = PasteTarget.resolve(original: original, read: {
            guard !cancelled.cancelled, remaining > 0 else { return .busy }
            let result = sample()
            guard !cancelled.cancelled, remaining > 0 else { return .busy }
            return result
        }, wait: { delay in
            guard !cancelled.cancelled, !denied, remaining > delay else { return false }
            Thread.sleep(forTimeInterval: delay)
            return true
        })
        return denied ? .denied : result
    }
}

extension PasteTarget {
    // Require two matching reads before accepting a window without a control.
    // After selection, the original level of focus must still match.
    static func resolve(original: PasteTarget?, read: () -> Probe, wait: (TimeInterval) -> Bool) -> Probe {
        var delays = [0.025, 0.055, 0.095].makeIterator()
        var candidate: PasteTarget?
        while true {
            let result = read()
            switch result {
            case .denied, .changed: return result
            case .ready(let current):
                if let original { return original.matches(current) ? result : .changed }
                if let candidate, !candidate.sameWindow(as: current) { return .changed }
                if current.field != nil || candidate != nil { return result }
                candidate = current
                guard let delay = delays.next(), wait(delay) else { return .missingField }
            case .missingField, .missingWindow, .busy:
                candidate = nil
                guard let delay = delays.next(), wait(delay) else { return result }
            }
        }
    }
}
