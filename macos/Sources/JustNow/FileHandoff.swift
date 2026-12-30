import AppKit

/// A physical press on a visible file row offers a file URL to the chooser
/// underneath it. AppKit owns the gesture, including cancellation and release.
/// Never move the pointer, synthesize an event, or infer an Open action.
@MainActor
final class FileHandoff: NSObject, NSDraggingSource {
    private enum Destination {
        case host(DialogTarget)
        case trial(NSOpenPanel)
    }

    private weak var app: AppController?
    private let destination: Destination
    private let number: Int
    private let file: URL
    private let bounds: CGRect
    private var began = false

    init?(app: AppController, file: URL, panel: NSPanel, event: NSEvent) {
        let point = panel.convertPoint(toScreen: event.locationInWindow)
        let number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: panel.windowNumber)
        guard number > 0, let top = NSScreen.screens.first?.frame.maxY,
            NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: panel.windowNumber) == number
        else { return nil }
        if let target = app.target, target.action == nil, !app.paused,
            AX.stillFocused(target), Self.matches(number, target)
        {
            destination = .host(target)
            bounds = PanelGeometry.fromAccessibility(target.frame, primaryTop: top)
        } else if let demo = app.activeDemo, demo.windowNumber == number {
            destination = .trial(demo)
            bounds = demo.frame
        } else {
            return nil
        }
        self.app = app
        self.number = number
        self.file = file
    }

    // Read metadata for the single window directly under the pressed row.
    private static func matches(_ number: Int, _ target: DialogTarget) -> Bool {
        guard let id = CGWindowID(exactly: number),
            let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
            info.count == 1, let entry = info.first,
            entry[kCGWindowOwnerPID as String] as? pid_t == target.pid,
            entry[kCGWindowIsOnscreen as String] as? Bool == true,
            let bounds = entry[kCGWindowBounds as String] as? NSDictionary,
            let frame = CGRect(dictionaryRepresentation: bounds)
        else { return false }
        return PanelGeometry.matchesWindow(frame, expected: target.frame)
    }

    private var current: Bool {
        guard let app, app.handoff === self, !app.standalone, !app.folded else { return false }
        switch destination {
        case .host(let target):
            return !app.paused && target.same(as: app.target) && AX.authorized(target.pid)
        case .trial(let demo):
            return app.activeDemo === demo && demo.windowNumber == number && demo.frame == bounds
        }
    }

    func begin(in view: NSView, event: NSEvent, gesture: NSGestureRecognizer?) {
        guard current, let writer = OriginalFileDrag.writer(for: file) else {
            finish(accepted: false)
            return
        }
        let item = NSDraggingItem(pasteboardWriter: writer)
        let point = view.convert(event.locationInWindow, from: nil)
        let icon = NSImage(systemSymbolName: "doc.fill", accessibilityDescription: nil) ?? NSImage(size: .zero)
        item.setDraggingFrame(NSRect(x: point.x - 12, y: point.y - 12, width: 24, height: 24), contents: icon)
        let session: NSDraggingSession?
        #if compiler(>=6.4)
        if #available(macOS 27, *), let gesture {
            session = view.beginDraggingSession(items: [item], gesture: gesture, source: self)
        } else {
            session = view.beginDraggingSession(with: [item], event: event, source: self)
        }
        #else
        session = view.beginDraggingSession(with: [item], event: event, source: self)
        #endif
        guard let session else { finish(accepted: false); return }
        session.animatesToStartingPositionsOnCancelOrFail = false
        guard app?.handoff === self else { return }
        // The start is asynchronous. Recover only if AppKit never started;
        // a released button does not mean the system has finished the drop.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, !self.began else { return }
            self.finish(accepted: false)
        }
    }

    func draggingSession(_ session: NSDraggingSession, willBeginAt point: NSPoint) {
        guard current, let panel = app?.panel else { return }
        began = true
        // Keep the source window ordered throughout the gesture. Removing
        // it before AppKit starts tracking can lose the original release.
        panel.ignoresMouseEvents = true
        panel.alphaValue = 0
        if case .host(let target) = destination { AX.trace(target.pid, "handoff.started") }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        guard current, bounds.contains(NSEvent.mouseLocation) else { return [] }
        switch destination {
        case .host(let target):
            return context == .outsideApplication && Self.matches(number, target) ? .copy : []
        case .trial:
            return .copy
        }
    }

    func draggingSession(_ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) {
        finish(accepted: !operation.isEmpty && bounds.contains(point))
    }

    private func finish(accepted: Bool) {
        guard let app, app.handoff === self else { return }
        guard current else { app.detach(); return }
        if case .host(let target) = destination {
            AX.trace(target.pid, accepted ? "handoff.accepted" : "handoff.incomplete")
        }
        app.cancelSelection()
        if accepted {
            // A drop is not proof of an exact selection. Leave confirmation
            // to the native panel and uncover it for review.
            app.closeOrFold()
        } else {
            app.notice = "请核对选中的文件，或重新点选"
        }
        app.nextProbe = .distantPast
        app.tick()
    }
}

extension AppController {
    func startHandoff(_ file: URL, from view: NSView, event: NSEvent, gesture: NSGestureRecognizer? = nil) {
        // A fresh press at the same point can be counted as a double or
        // triple click even after the previous attempt failed. Only an
        // in-flight operation, not AppKit's click count, blocks a retry.
        guard insetList, !busy, !folded, !standalone,
            let panel, panel.isVisible, view.window === panel, event.window === panel,
            event.type == .leftMouseDown,
            event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
            files.contains(where: { $0.url == file }) || preparedImage == file
        else { return }
        guard Selection.usable(file) else { notice = SelectionOutcome.unavailable.message; return }
        guard let transfer = FileHandoff(app: self, file: file, panel: panel, event: event)
        else {
            if let target { AX.trace(target.pid, "handoff.window-mismatch") }
            notice = SelectionOutcome.changed.message
            nextProbe = .distantPast
            return
        }
        _ = beginSelection()
        handoff = transfer
        transfer.begin(in: view, event: event, gesture: gesture)
    }
}
