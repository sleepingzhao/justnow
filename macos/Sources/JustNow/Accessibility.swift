import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import os

typealias AXNode = AXUIElement

/// Public constants introduced in macOS 27.3. Resolve the exported
/// CFStringRef constants (not their undocumented string values) at runtime,
/// so building with a pre-27.3 SDK still supports scoped access on newer Macs.
private enum ScopeConstants {
    static let handle = dlopen(nil, RTLD_LAZY)
    static func constant(_ name: String) -> CFString? {
        guard let handle, let symbol = dlsym(handle, name),
            let value = symbol.load(as: UnsafeRawPointer?.self)
        else { return nil }
        return Unmanaged<CFString>.fromOpaque(value).takeUnretainedValue()
    }
    static let targetKey = constant("kAXTrustedCheckOptionTargetBundleIdentifier")
    static let allApps = constant("kAXTrustedCheckTargetAllApplications")
}

/// Narrow wrappers around the public Accessibility API. Keep AX calls on
/// the serial worker. Do not walk webpages or enumerate rows in file lists.
enum AX {
    private static let log = Logger(subsystem: "app.justnow.macos", category: "fixture-access")
    private static let logLock = NSLock()
    private static var lastMarker: [String: TimeInterval] = [:]
    private static let fixtureID = "app.justnow.fixture"

    static var scopedOS: Bool {
        if #available(macOS 27.3, *) { return true }
        return false
    }

    // Advisory UI summary only. Never use this to authorize a particular target.
    static var trusted: Bool { AXIsProcessTrusted() }

    static var allApplicationsTrusted: Bool {
        guard scopedOS else { return trusted }
        guard let allApps = ScopeConstants.allApps else { return false }
        return check(bundle: allApps as String)
    }

    private static func check(bundle: String, prompt: Bool = false) -> Bool {
        guard let targetKey = ScopeConstants.targetKey else { return false }
        let options: [String: Any] = [
            targetKey as String: bundle,
            kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt,
        ]
        return AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    // This API is called only by the user-initiated settings flow, never by polling.
    static func requestAccess(forBundle bundle: String) -> Bool {
        guard scopedOS, !bundle.isEmpty, bundle != Bundle.main.bundleIdentifier else { return false }
        return check(bundle: bundle, prompt: true)
    }

    static func authorized(_ pid: pid_t) -> Bool {
        guard pid > 0, pid != getpid(),
            let app = NSWorkspace.shared.frontmostApplication,
            app.processIdentifier == pid
        else { return false }
        let allowed: Bool
        if scopedOS {
            // Do not cache the advisory result. Revocations and focus changes
            // can happen during a tree walk. Never fall back to global trust.
            guard let bundle = app.bundleIdentifier, !bundle.isEmpty else { return false }
            allowed = check(bundle: bundle)
        } else {
            allowed = trusted
        }
        trace(pid, allowed ? "scope.allowed" : "scope.denied")
        return allowed
    }

    static func trace(_ pid: pid_t, _ marker: String) {
        // Never log user application IDs, paths, AX titles/values or clipboard
        // content. Only the known synthetic fixture emits diagnostic markers.
        guard NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == fixtureID else { return }
        // Bound and rate-limit repetitive diagnostics.
        logLock.lock()
        let now = ProcessInfo.processInfo.systemUptime
        if let previous = lastMarker[marker], now - previous < 2 {
            logLock.unlock()
            return
        }
        if lastMarker.count >= 64 { lastMarker.removeAll(keepingCapacity: true) }
        lastMarker[marker] = now
        logLock.unlock()
        log.notice("\(marker, privacy: .public)")
    }

    // Only the serial AX worker touches this latch. A refused attribute must
    // never be interpreted as an empty selection, absent sheet or missing field.
    private(set) static var accessDenied = false
    static func beginPass() { accessDenied = false }

    private static func permitted(_ node: AXUIElement) -> pid_t? {
        guard !accessDenied else { return nil }
        // The owning PID is local metadata; never inspect AX attributes to
        // establish trust. Refuse system-wide and unrelated process elements.
        var pid: pid_t = 0
        guard AXUIElementGetPid(node, &pid) == .success, authorized(pid) else {
            accessDenied = true
            if let foreground = NSWorkspace.shared.frontmostApplication {
                trace(foreground.processIdentifier, "element.ownerDenied")
            }
            return nil
        }
        return pid
    }

    private static func succeeded(_ status: AXError, pid: pid_t, operation: String) -> Bool {
        switch status {
        case .apiDisabled:
            accessDenied = true
            trace(pid, operation + ".apiDisabled")
        case .cannotComplete:
            trace(pid, operation + ".cannotComplete")
        default: break
        }
        return status == .success
    }

    static func raw(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        guard let pid = permitted(element) else { return nil }
        var value: CFTypeRef?
        guard succeeded(AXUIElementCopyAttributeValue(element, key as CFString, &value),
            pid: pid, operation: "read." + key) else {
            return nil
        }
        return value
    }

    static func element(_ owner: AXUIElement, _ key: String) -> AXUIElement? {
        guard let value = raw(owner, key), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    static func elements(_ owner: AXUIElement, _ key: String, limit: Int = 32) -> [AXUIElement] {
        guard let pid = permitted(owner) else { return [] }
        var values: CFArray?
        guard succeeded(AXUIElementCopyAttributeValues(owner, key as CFString, 0, limit, &values),
            pid: pid, operation: "list." + key)
        else { return [] }
        return values as? [AXUIElement] ?? []
    }

    static func text(_ element: AXUIElement, _ key: String) -> String {
        raw(element, key) as? String ?? ""
    }

    static func flag(_ element: AXUIElement, _ key: String) -> Bool {
        (raw(element, key) as? NSNumber)?.boolValue == true
    }

    static func bounds(_ element: AXUIElement) -> CGRect? {
        guard let p = raw(element, "AXPosition"), CFGetTypeID(p) == AXValueGetTypeID(),
            let s = raw(element, "AXSize"), CFGetTypeID(s) == AXValueGetTypeID()
        else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &origin),
            AXValueGetValue(s as! AXValue, .cgSize, &size),
            origin.x.isFinite, origin.y.isFinite, size.width.isFinite, size.height.isFinite,
            size.width > 0, size.height > 0
        else { return nil }
        return CGRect(origin: origin, size: size)
    }

    static func same(_ a: AXUIElement?, _ b: AXUIElement?) -> Bool {
        guard let a, let b else { return false }
        return CFEqual(a, b)
    }

    static func isFrontmost(_ app: AXUIElement, pid: pid_t) -> Bool {
        guard authorized(pid), permitted(app) == pid else { return false }
        let active = flag(app, "AXFrontmost")
        trace(pid, active ? "frontmost.verified" : "frontmost.unverified")
        return active && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    // The original mouse event must reach AppKit before mouseDown returns.
    // Use a bounded, read-only host check independent of the worker's AX pass.
    static func stillFocused(_ target: DialogTarget) -> Bool {
        guard authorized(target.pid) else { return false }
        let app = AXUIElementCreateApplication(target.pid)
        let deadline = ProcessInfo.processInfo.systemUptime + 0.05
        func canRead(_ node: AXNode) -> Bool {
            var owner: pid_t = 0
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            return remaining > 0.001 && AXUIElementGetPid(node, &owner) == .success && owner == target.pid
                && authorized(target.pid)
                && AXUIElementSetMessagingTimeout(node, Float(remaining)) == .success
        }
        func attached(to window: AXNode) -> [AXNode] {
            guard canRead(window) else { return [] }
            var values: CFArray?
            let status = AXUIElementCopyAttributeValues(window, "AXSheets" as CFString, 0, 2, &values)
            if status == .success, let sheets = values as? [AXNode], !sheets.isEmpty { return sheets }
            guard status == .success || status == .attributeUnsupported || status == .noValue,
                canRead(window),
                AXUIElementCopyAttributeValues(window, "AXChildren" as CFString, 0, 12, &values) == .success,
                let children = values as? [AXNode], children.contains(where: { same($0, target.dialog) })
            else { return [] }
            var sheets: [AXNode] = []
            for child in children {
                var role: CFTypeRef?
                guard canRead(child),
                    AXUIElementCopyAttributeValue(child, "AXRole" as CFString, &role) == .success
                else { return [] }
                if role as? String == "AXSheet" { sheets.append(child) }
            }
            return sheets
        }
        for _ in 0..<2 {
            guard canRead(app) else { return false }
            var ref: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(app, "AXFocusedWindow" as CFString, &ref)
            if status == .noValue || status == .cannotComplete { continue }
            guard status == .success, let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return false }
            let window = ref as! AXNode
            return target.matchesFocus(window, sheets: { attached(to: window) }) && authorized(target.pid)
        }
        return false
    }

    static func press(_ button: AXUIElement) -> Bool {
        guard flag(button, "AXEnabled"), let pid = permitted(button) else { return false }
        return succeeded(AXUIElementPerformAction(button, "AXPress" as CFString), pid: pid, operation: "press")
    }

    static func application(_ pid: pid_t) -> AXNode {
        let app = AXUIElementCreateApplication(pid)
        if authorized(pid) {
            _ = succeeded(AXUIElementSetMessagingTimeout(app, 0.20), pid: pid, operation: "timeout")
        }
        return app
    }

    static func writable(_ field: AXNode) -> Bool {
        guard let pid = permitted(field) else { return false }
        var value = DarwinBoolean(false)
        return succeeded(AXUIElementIsAttributeSettable(field, "AXValue" as CFString, &value),
            pid: pid, operation: "settable") && value.boolValue
    }

    static func setText(_ field: AXNode, _ path: String) -> Bool {
        guard let pid = permitted(field) else { return false }
        return succeeded(AXUIElementSetAttributeValue(field, "AXValue" as CFString, path as CFString),
            pid: pid, operation: "setValue")
    }

    static func post(_ key: LocationKey, to pid: pid_t) -> Bool {
        guard !accessDenied, authorized(pid) else { return false }
        let code: CGKeyCode = key == .goTo ? 5 : 36  // G or Return
        let modifiers: CGEventFlags = key == .goTo ? [.maskShift, .maskCommand] : []
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true),
            let up = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: false)
        else { return false }
        down.flags = modifiers
        up.flags = modifiers
        guard authorized(pid) else { return false }
        down.postToPid(pid)
        // No global posting and no prompting. The OS still controls delivery;
        // this return only means that the synthetic pair was dispatched.
        // Complete the pair only while the same target remains permitted.
        guard authorized(pid) else { return false }
        up.postToPid(pid)
        trace(pid, key == .goTo ? "event.goToDispatched" : "event.enterDispatched")
        return true
    }
}
