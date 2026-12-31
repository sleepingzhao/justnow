import AppKit

/// A release is not an acknowledgement from the receiving file chooser.
/// Only recover a stalled session after a grace period without a pressed button.
struct HandoffProgress {
    enum Phase { case requested, dragging, waitingForImage }
    var phase = Phase.requested
    private var released: TimeInterval?

    mutating func expired(at now: TimeInterval, buttonDown: Bool) -> Bool {
        if buttonDown {
            released = nil
            return false
        }
        guard let released else { self.released = now; return false }
        return now - released >= (phase == .requested ? 2 : 5)
    }
}

/// WindowServer can still report the source for a frame after enabling
/// click-through. Let AppKit commit that change without taking any events
/// (in particular a queued mouseUp) away from the original gesture.
@MainActor
enum HandoffTarget {
    static func exposed(source: Int, destination: Int, hitTest: () -> Int) -> Bool {
        exposed(source: source, destination: destination, now: { ProcessInfo.processInfo.systemUptime }, wait: {
            _ = NSApp.nextEvent(matching: [], until: Date(timeIntervalSinceNow: 0.001),
                                inMode: .eventTracking, dequeue: false)
        }, hitTest: hitTest)
    }

    static func exposed(source: Int, destination: Int, now: () -> TimeInterval,
                        wait: () -> Void, hitTest: () -> Int) -> Bool {
        let deadline = now() + 0.025
        while true {
            let hit = hitTest()
            if hit == destination { return true }
            guard hit == source, now() < deadline else { return false }
            wait()
        }
    }
}

/// A physical press on a visible file row offers a file URL to the chooser
/// underneath it. AppKit owns the gesture, including cancellation and release.
/// Never move the pointer, synthesize an event, or infer an Open action.
@MainActor
final class FileHandoff: NSObject, NSDraggingSource {
    // A press is a selection, not a request to drag a second icon across
    // the screen. Provide a real empty image so AppKit keeps the original
    // hotspot without substituting a file preview while the button is down.
    static let pressPreview = NSImage(size: NSSize(width: 24, height: 24), flipped: false) { rect in
        NSColor.clear.setFill()
        rect.fill(using: .copy)
        return true
    }

    private enum Destination {
        case host(DialogTarget)
        case trial(NSOpenPanel)
    }

    private weak var app: AppController?
    private let destination: Destination
    private let number: Int
    private let bounds: CGRect
    private var progress = HandoffProgress()
    private var image: ClipboardFile?

    enum Rejection: String, Error {
        case obscured = "请移开遮挡文件框的窗口后重试"
        case focus = "未确认原文件框，请点一下文件框再选"
        case frame = "未对准文件框，请移回或放大窗口"
    }

    init(app: AppController, panel: NSPanel, event: NSEvent) throws {
        let point = panel.convertPoint(toScreen: event.locationInWindow)
        let number = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: panel.windowNumber)
        guard number > 0, let top = NSScreen.screens.first?.frame.maxY,
            NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: panel.windowNumber) == number
        else { throw Rejection.obscured }
        if let target = app.target, target.action == nil, !app.paused {
            guard AX.stillFocused(target) else { throw Rejection.focus }
            guard Self.matches(number, target) else { throw Rejection.frame }
            destination = .host(target)
            bounds = PanelGeometry.fromAccessibility(target.frame, primaryTop: top)
        } else if let demo = app.activeDemo, demo.windowNumber == number {
            destination = .trial(demo)
            bounds = demo.frame
        } else {
            throw Rejection.focus
        }
        self.app = app
        self.number = number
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

    func begin(_ source: NativeFileSource, in view: NativeFileDragView, event: NSEvent, gesture: NSGestureRecognizer?) {
        guard current, let app, let panel = app.panel, view.window === panel
        else { finish(accepted: false); return }
        let writer: NSPasteboardItem?
        switch source {
        case .file(let file):
            writer = OriginalFileDrag.writer(for: file)
        case .pastImage(let id):
            guard let data = app.history.image(id) else { finish(accepted: false); return }
            image = app.clipboardImages.prepare(data)
            writer = image?.writer()
        case .clipboard:
            // Read only after the row, press, permission and target have all
            // been checked. Never replay the press after encoding finishes.
            do {
                image = app.clipboardImages.prepare(try ClipboardImage.Request())
            } catch {
                finish(accepted: false, message: (error as? ClipboardImage.Failure)?.rawValue ?? "无法读取图片")
                return
            }
            guard current else { finish(accepted: false); return }
            writer = image?.writer()
        }
        guard let writer else { finish(accepted: false); return }
        let item = NSDraggingItem(pasteboardWriter: writer)
        let point = view.convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(NSRect(x: point.x - 12, y: point.y - 12, width: 24, height: 24),
                              contents: Self.pressPreview)
        // Keep the source ordered for the release. Confirm the original
        // chooser at the press and at the current pointer before offering it a file.
        let pressed = panel.convertPoint(toScreen: event.locationInWindow)
        panel.ignoresMouseEvents = true
        // Expose the chooser for hit testing while keeping the source
        // window alive for the original mouse-up event.
        if !AX.scopedOS { panel.alphaValue = 0 }
        let exposed = HandoffTarget.exposed(source: panel.windowNumber, destination: number) {
            NSWindow.windowNumber(at: pressed, belowWindowWithWindowNumber: 0)
        }
        guard exposed else { finish(accepted: false, message: Rejection.obscured.rawValue); return }
        guard current, app.panel === panel, panel.isVisible, view.window === panel,
              view.source == source, gesture == nil || gesture?.state == .began,
              NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) == number
        else { finish(accepted: false, message: SelectionOutcome.changed.message); return }
        let session: NSDraggingSession?
        if #available(macOS 27, *), let gesture {
            session = view.beginDraggingSession(items: [item], gesture: gesture, source: self)
        } else {
            session = view.beginDraggingSession(with: [item], event: event, source: self)
        }
        guard let session else { finish(accepted: false); return }
        session.animatesToStartingPositionsOnCancelOrFail = false
        guard app.handoff === self else { return }
        panel.alphaValue = 0
    }

    func draggingSession(_ session: NSDraggingSession, willBeginAt point: NSPoint) {
        guard current, let panel = app?.panel else { return }
        progress.phase = .dragging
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
        let accepted = !operation.isEmpty && bounds.contains(point)
        if accepted, let image, image.completed == nil {
            // Some destinations acknowledge the URL before its provider
            // finishes. Resolve this very press, without starting another drag.
            progress.phase = .waitingForImage
            image.onReady { [weak self] _ in self?.finish(accepted: true) }
        } else {
            finish(accepted: accepted)
        }
    }

    func checkProgress() {
        guard progress.expired(at: ProcessInfo.processInfo.systemUptime,
                               buttonDown: NSEvent.pressedMouseButtons & 1 != 0) else { return }
        finish(accepted: false, message: "未收到文件框确认，请核对已选文件")
    }

    private func finish(accepted: Bool, message: String? = nil) {
        guard let app, app.handoff === self else { return }
        guard current else { app.detach(); return }
        var failure = message
        if let image {
            switch image.completed {
            case .failure(let error):
                failure = (error as? ClipboardImage.Failure)?.rawValue ?? "无法生成图片"
            case nil:
                failure = failure ?? "图片正在准备，请稍后再点一次"
            case .success:
                break
            }
        }
        let selected = accepted && failure == nil
        if case .host(let target) = destination {
            AX.trace(target.pid, selected ? "handoff.accepted" : "handoff.incomplete")
        }
        app.cancelSelection()
        if selected {
            // A drop is not proof of an exact selection. Leave confirmation
            // to the native panel and uncover it for review.
            app.closeOrFold()
        } else {
            app.notice = failure ?? "请核对选中的文件，或重新点选"
        }
        app.nextProbe = .distantPast
        app.tick()
    }
}

extension AppController {
    func startHandoff(_ source: NativeFileSource, from view: NativeFileDragView, event: NSEvent,
                      gesture: NSGestureRecognizer? = nil) {
        // A fresh press at the same point can be counted as a double or
        // triple click even after the previous attempt failed. Only an
        // in-flight operation, not AppKit's click count, blocks a retry.
        guard usesHandoff, !busy, !folded, !standalone,
            let panel, panel.isVisible, view.window === panel, event.window === panel,
            event.type == .leftMouseDown,
            event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
            view.source == source, view.enabled, panel.handoffRow(at: event.locationInWindow) === view
        else { return }
        clearIconHint()
        if case .file(let file) = source {
            guard files.contains(where: { $0.url == file }), Selection.usable(file)
            else { notice = SelectionOutcome.unavailable.message; return }
        }
        let transfer: FileHandoff
        do {
            transfer = try FileHandoff(app: self, panel: panel, event: event)
        } catch {
            if let target { AX.trace(target.pid, "handoff.window-mismatch") }
            notice = (error as? FileHandoff.Rejection)?.rawValue ?? SelectionOutcome.changed.message
            nextProbe = .distantPast
            return
        }
        _ = beginSelection()
        handoff = transfer
        transfer.begin(source, in: view, event: event, gesture: gesture)
    }
}
