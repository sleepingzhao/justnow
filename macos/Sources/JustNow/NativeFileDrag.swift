import AppKit
import SwiftUI

/// User-directed drag only. Supply an existing file URL to the drag pasteboard,
/// not the general pasteboard and not a file promise/data-copy representation.
/// SwiftUI's NSItemProvider URL representation can materialize a temp copy;
/// AppKit's direct file URL keeps the original path available to the recipient.
@MainActor
enum OriginalFileDrag {
    static func writer(for file: URL) -> NSPasteboardItem? {
        guard Selection.usable(file) else { return nil }
        let item = NSPasteboardItem()
        guard item.setString(file.absoluteString, forType: .fileURL) else { return nil }
        return item
    }
}

enum NativeFileSource: Equatable {
    case file(URL)
    case clipboard
}

@MainActor
struct NativeFileDragSurface: NSViewRepresentable {
    let source: NativeFileSource
    var enabled = true
    var app: AppController?
    var click: (() -> Void)? = nil
    var hover: ((Bool) -> Void)? = nil

    func makeNSView(context: Context) -> NativeFileDragView {
        let view = NativeFileDragView()
        view.setAccessibilityElement(false) // Keep the underlying SwiftUI button accessible.
        if #available(macOS 27, *) { view.installFilePress() }
        return view
    }

    func updateNSView(_ view: NativeFileDragView, context: Context) {
        view.source = source
        view.enabled = enabled
        view.app = app
        view.click = click
        view.hover = hover
    }
}

/// Recognize the initial physical press immediately. A pan or long-press
/// threshold would require movement or lose a quick trackpad tap.
@available(macOS 27, *)
private final class FilePressGesture: NSGestureRecognizer {
    private(set) var press: NSEvent?

    override func mouseDown(with event: NSEvent) {
        guard let row = view as? NativeFileDragView, row.enabled, row.app?.insetList == true,
              event.type == .leftMouseDown, event.window === row.window,
              row.visibleRect.contains(row.convert(event.locationInWindow, from: nil)),
              event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
        else { state = .failed; return }
        press = event
        state = .began
    }

    override func mouseUp(with event: NSEvent) {
        if state == .began || state == .changed { state = .ended }
    }

    override func reset() {
        press = nil
        super.reset()
    }
}

@MainActor
final class NativeFileDragView: NSView, NSDraggingSource {
    var source: NativeFileSource?
    weak var app: AppController?
    var enabled = true
    var click: (() -> Void)?
    var hover: ((Bool) -> Void)?
    private var pressed: (event: NSEvent, file: URL)?
    private var monitoring: NSTrackingArea?
    private(set) var filePress: NSGestureRecognizer?

    @available(macOS 27, *)
    func installFilePress() {
        let gesture = FilePressGesture(target: self, action: #selector(pressedFile(_:)))
        gesture.delaysPrimaryMouseButtonEvents = true
        addGestureRecognizer(gesture)
        filePress = gesture
    }

    @available(macOS 27, *)
    @objc private func pressedFile(_ gesture: FilePressGesture) {
        guard gesture.state == .began, let event = gesture.press, enabled, let source,
              let app, app.insetList else { return }
        app.startHandoff(source, from: self, event: event, gesture: gesture)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override var isOpaque: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let monitoring { removeTrackingArea(monitoring) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        monitoring = area
    }

    override func mouseEntered(with event: NSEvent) { hover?(true) }
    override func mouseExited(with event: NSEvent) { hover?(false) }

    override func mouseDown(with event: NSEvent) {
        pressed = nil
        guard enabled, let source else { return }
        if let app, app.insetList {
            app.startHandoff(source, from: self, event: event)
            return
        }
        guard case .file(let file) = source else { return }
        pressed = (event, file)
    }

    override func mouseUp(with event: NSEvent) {
        let start = pressed
        pressed = nil
        guard enabled, let start, source == .file(start.file),
            bounds.contains(convert(event.locationInWindow, from: nil))
        else { return }
        click?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard enabled, let start = pressed, source == .file(start.file) else { return }
        let x = event.locationInWindow.x - start.event.locationInWindow.x
        let y = event.locationInWindow.y - start.event.locationInWindow.y
        guard x * x + y * y >= 16 else { return }
        // Once the user starts a drag, mouseUp must never execute the click action.
        pressed = nil
        guard let writer = OriginalFileDrag.writer(for: start.file) else { return }
        let draggingItem = NSDraggingItem(pasteboardWriter: writer)
        let here = convert(event.locationInWindow, from: nil)
        let icon = NSImage(systemSymbolName: "doc.fill", accessibilityDescription: nil) ?? NSImage(size: NSSize(width: 32, height: 32))
        draggingItem.setDraggingFrame(
            NSRect(x: here.x - 16, y: here.y - 16, width: 32, height: 32), contents: icon)
        let session = beginDraggingSession(with: [draggingItem], event: start.event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        // Never offer move/delete; Apps may select or copy the user-directed file.
        .copy
    }
}
