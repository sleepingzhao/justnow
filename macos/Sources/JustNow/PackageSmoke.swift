import AppKit
import SwiftUI

/// Exercise the installed executable without inspecting other apps or touching user state.
@MainActor
enum PackageSmoke {
    struct Failed: Error { let check: String }
    static func run() throws {
        // Drive the fake window sequence and its clock together. A cold AppKit
        // event loop on a CI host can outlast the entire simulated transition.
        func checkWindow(_ hits: [Int], expected: Bool, waits: Int) throws {
            var tick = 0
            let exposed = HandoffTarget.exposed(source: 12, destination: 34,
                now: { Double(tick) / 1000 }, wait: { tick += 1 },
                hitTest: { tick < hits.count ? hits[tick] : 0 })
            guard exposed == expected, tick == waits else {
                throw Failed(check: "chooser visibility after \(tick) simulated milliseconds")
            }
        }
        try checkWindow([34], expected: true, waits: 0)
        try checkWindow([12, 12, 34], expected: true, waits: 2)
        try checkWindow([56, 34], expected: false, waits: 0)
        try checkWindow([0, 34], expected: false, waits: 0)
        try checkWindow(Array(repeating: 12, count: 26) + [34], expected: false, waits: 25)
        var pending = HandoffProgress()
        guard !pending.expired(at: 0, buttonDown: false),
              pending.expired(at: 2.1, buttonDown: false)
        else { throw Failed(check: "drag start timeout") }
        var progress = HandoffProgress()
        progress.phase = .dragging
        guard !progress.expired(at: 0, buttonDown: false),
              !progress.expired(at: 2.1, buttonDown: false),
              !progress.expired(at: 6, buttonDown: true),
              !progress.expired(at: 12, buttonDown: false),
              progress.expired(at: 17.1, buttonDown: false)
        else { throw Failed(check: "release alone cannot complete a live drag") }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("JustNowSmoke-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let sample = root.appendingPathComponent("示例 #1.txt")
        try Data("sample".utf8).write(to: sample)
        let grant = try FolderGrant(url: root)
        let result = FolderGrant.scan([grant])
        guard result.unavailable.isEmpty, result.files.count == 1,
            result.files.first?.url.resolvingSymlinksInPath().path == sample.resolvingSymlinksInPath().path,
            Selection.usable(sample)
        else { throw Failed(check: "native folder bookmark to Rust recent-file scanner") }

        // Verify the exact original file URL and only a file-URL representation.
        // This uses an in-memory NSPasteboardItem, not the user's clipboard.
        guard let writer = OriginalFileDrag.writer(for: sample),
            writer.types == [.fileURL],
            let encoded = writer.string(forType: .fileURL),
            URL(string: encoded)?.path == sample.path,
            OriginalFileDrag.writer(for: root) == nil,
            OriginalFileDrag.writer(for: root.appendingPathComponent("missing")) == nil
        else { throw Failed(check: "native drag original-file representation") }
        guard let data = FileHandoff.pressPreview.tiffRepresentation,
              let pixels = NSBitmapImageRep(data: data), pixels.hasAlpha,
              pixels.pixelsWide > 0, pixels.pixelsHigh > 0 else { throw Failed(check: "press preview") }
        for x in 0..<pixels.pixelsWide {
            for y in 0..<pixels.pixelsHigh where pixels.colorAt(x: x, y: y)?.alphaComponent != 0 {
                throw Failed(check: "unexpected visible press preview")
            }
        }

        let model = AppController(isolated: true)
        model.folders = [grant]
        model.files = result.files
        model.standalone = true
        let panel = CompanionPanel(app: model)
        let settings = NSHostingView(rootView: SettingsView(app: model))
        settings.layoutSubtreeIfNeeded()
        panel.contentView?.layoutSubtreeIfNeeded()
        guard !panel.isVisible, !panel.canBecomeKey,
            settings.fittingSize.width > 0, let preview = panel.contentView,
            row(.clipboard, in: preview) == nil,
            Bundle.main.url(forResource: "JustNow", withExtension: "icns") != nil
        else { throw Failed(check: "offscreen companion/settings UI or bundled icon") }

        // Check that an actual row owns its hit area even inside SwiftUI's
        // scroll view. No synthetic click or drag session is needed.
        model.standalone = false
        model.selectionArea = .rows
        let inset = CompanionPanel(app: model)
        inset.setContentSize(NSSize(width: 276, height: 232))
        guard let content = inset.contentView else { throw Failed(check: "inset content") }
        content.layoutSubtreeIfNeeded()
        func row(_ source: NativeFileSource, in view: NSView) -> NativeFileDragView? {
            if let surface = view as? NativeFileDragView, surface.source == source { return surface }
            for child in view.subviews {
                if let found = row(source, in: child) { return found }
            }
            return nil
        }
        guard let imageRow = row(.clipboard, in: content),
              imageRow.app === model, imageRow.visibleRect.width > 225
        else { throw Failed(check: "clipboard row only in the inset panel") }
        for x in [12, imageRow.bounds.midX, imageRow.bounds.maxX - 12] {
            let point = imageRow.convert(CGPoint(x: x, y: imageRow.bounds.midY), to: nil)
            guard inset.handoffRow(at: point) === imageRow else {
                throw Failed(check: "clipboard row hit testing across its full width")
            }
        }
        guard let surface = row(.file(result.files[0].url), in: content),
              surface.enabled, surface.app === model, !surface.visibleRect.isEmpty,
              content.hitTest(surface.convert(CGPoint(x: surface.bounds.midX, y: surface.bounds.midY),
                                              to: content.superview)) === surface
        else { throw Failed(check: "file row hit testing") }
        let stationary = surface.convert(CGPoint(x: surface.bounds.midX, y: surface.bounds.midY), to: nil)
        for _ in 0..<3 {
            guard inset.handoffRow(at: stationary) === surface else {
                throw Failed(check: "stationary row before mouse entry")
            }
        }
        surface.enabled = false
        guard inset.handoffRow(at: stationary) == nil else { throw Failed(check: "disabled row") }
        surface.enabled = true
        guard inset.handoffRow(at: CGPoint(x: 12, y: 12)) == nil else { throw Failed(check: "non-row area") }
        model.selectionArea = .outside
        guard inset.handoffRow(at: stationary) == nil else { throw Failed(check: "preview uses native drag") }
        model.selectionArea = .icons
        model.listChoices = [.icons, .rows]
        let edge = CompanionPanel(app: model)
        edge.setContentSize(NSSize(width: PanelGeometry.minListWidth, height: PanelGeometry.minListHeight))
        guard let edgeContent = edge.contentView else { throw Failed(check: "edge content") }
        edgeContent.layoutSubtreeIfNeeded()
        for source in [NativeFileSource.clipboard, .file(result.files[0].url)] {
            guard let view = row(source, in: edgeContent), !view.bounds.intersection(view.visibleRect).isEmpty else {
                throw Failed(check: "edge list row")
            }
            let y = view.convert(view.bounds.intersection(view.visibleRect), to: nil).midY
            guard edge.handoffRow(at: NSPoint(x: 36, y: y)) === view,
                  edge.handoffRow(at: NSPoint(x: 125, y: y)) == nil,
                  !view.acceptsHandoff(at: NSPoint(x: PanelGeometry.iconOverlap, y: y))
            else { throw Failed(check: "only the icon column offers a stationary drop") }
            view.click?()
            edgeContent.layoutSubtreeIfNeeded()
            guard model.iconHint == source, !model.busy, model.notice.isEmpty,
                  model.preparedImage == nil, model.handoff == nil,
                  edge.handoffRow(at: NSPoint(x: 36, y: y)) === view,
                  edge.handoffRow(at: NSPoint(x: 55, y: y)) === view
            else { throw Failed(check: "text clicks guide the same row without starting a selection") }
        }
        model.switchListPosition(to: .outside)
        guard model.preferredArea == .icons else { throw Failed(check: "reject drag-only placement") }
        model.switchListPosition(to: .rows)
        guard model.preferredArea == .rows, model.iconHint == nil else { throw Failed(check: "switch clears the icon hint") }
        model.chooseImage()
        _ = model.beginSelection()
        guard model.iconHint == nil else { throw Failed(check: "selection clears the icon hint") }
        model.chooseFile(sample)
        guard model.iconHint == nil else { throw Failed(check: "ignore text clicks during selection") }
        model.switchListPosition(to: .icons)
        guard model.preferredArea == .rows else { throw Failed(check: "keep placement during selection") }
        model.cancelSelection()
        model.selectionArea = .needsSpace
        let compact = CompanionPanel(app: model)
        compact.setContentSize(NSSize(width: 160, height: 32))
        compact.contentView?.layoutSubtreeIfNeeded()
        guard let badge = compact.contentView, !model.usesHandoff,
              row(.clipboard, in: badge) == nil, row(.file(result.files[0].url), in: badge) == nil
        else { throw Failed(check: "size hint has no unavailable selection controls") }
        try history(model)
        print("PASS JustNow packaged app · offscreen AppKit/SwiftUI · folder bookmark → Rust recent files · exact native drag URL · file and clipboard hit testing · panel placement · history")
    }

    private static func history(_ model: AppController) throws {
        let history = model.history
        guard !history.enabled, !history.recording, history.entries.isEmpty else { throw Failed(check: "history opt-in") }
        // Isolated model, no shortcut registration or general pasteboard access.
        history.setEnabled(true)
        let link = HistoryEntry(.text("https://example.org/文档"))!
        history.accept(link)
        history.toggle(link.id)
        history.accept(HistoryEntry(.text("Example text"))!)
        model.settingsPage = .history
        let settings = NSHostingView(rootView: SettingsView(app: model))
        settings.layoutSubtreeIfNeeded()
        guard settings.fittingSize == SettingsView.size else { throw Failed(check: "history preferences size") }
        // The icon column also handles history screenshots at the smallest
        // width. Pointing anywhere beyond it must keep the original selection.
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        guard let data = image?.representation(using: .png, properties: [:]),
              let picture = HistoryEntry(.image(data, .png)) else { throw Failed(check: "history sample") }
        history.accept(picture)
        model.selectionArea = .icons
        let edge = CompanionPanel(app: model)
        edge.setContentSize(NSSize(width: PanelGeometry.minListWidth, height: PanelGeometry.minListHeight))
        edge.contentView?.layoutSubtreeIfNeeded()
        let center = NSPoint(x: 36, y: PanelGeometry.minListHeight - 47 - 54 - 36 - 24)
        guard let row = edge.handoffRow(at: center), row.source == .pastImage(picture.id),
              edge.handoffRow(at: NSPoint(x: 55, y: center.y)) === row,
              edge.handoffRow(at: NSPoint(x: 125, y: center.y)) == nil
        else { throw Failed(check: "history image icon bounds") }
        history.delete(picture.id)
        let panel = HistoryPanel(contentRect: NSRect(x: 0, y: 0, width: 448, height: 502),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let state = HistoryViewState()
        var chosen: String?
        // Compare opaque local test handles without querying a live window or sending events.
        let a = AXUIElementCreateApplication(getpid()), b = AXUIElementCreateSystemWide()
        let target = PasteTarget(pid: getpid(), window: a, field: b)
        guard target.matches(target), !target.matches(nil),
              !target.matches(PasteTarget(pid: getpid(), window: b, field: b)),
              !target.matches(PasteTarget(pid: getpid(), window: a, field: a)),
              !target.matches(PasteTarget(pid: getpid() + 1, window: a, field: b))
        else { throw Failed(check: "paste target identity") }
        try checkPasteRecovery(target)
        let view = NSHostingView(rootView: HistoryView(history: history, window: panel, state: state,
            probe: .ready(target), choose: { item in chosen = item.id; return true }))
        view.sizingOptions = []
        panel.contentView = view
        view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.08))
        guard !panel.isVisible, let key = panel.keyAction else { throw Failed(check: "history key actions") }
        state.confirmingClear = true
        key(36)
        key(53)
        guard !state.confirmingClear, chosen == nil, history.entries.count == 2, panel.contentView != nil
        else { throw Failed(check: "cancel clear without copying or dismissing") }
        key(125)
        key(36)
        guard chosen == link.id else { throw Failed(check: "history selection") }
        state.index = 0
        state.query = "文档"
        chosen = nil
        key(36)
        guard chosen == link.id else { throw Failed(check: "history search") }
        state.query = ""
        state.tab = 2
        chosen = nil
        key(36)
        guard chosen == link.id else { throw Failed(check: "favorite filter") }
        key(53)
        history.setEnabled(false)
        guard panel.contentView == nil, history.entries.isEmpty else { throw Failed(check: "history dismissal") }
    }

    private static func checkPasteRecovery(_ target: PasteTarget) throws {
        typealias Probe = PasteTarget.Probe
        var reads = 0
        func run(_ samples: [Probe], restoring original: PasteTarget? = nil, expired: Bool = false) -> Probe {
            reads = 0
            return PasteTarget.resolve(original: original, read: {
                defer { reads += 1 }
                return samples[min(reads, samples.count - 1)]
            }, wait: { _ in !expired && reads < 6 })
        }
        let other = PasteTarget(pid: target.pid, window: target.window, field: target.window)
        let window = PasteTarget(pid: target.pid, window: target.window, field: nil)
        let different = PasteTarget(pid: target.pid, window: AXUIElementCreateSystemWide(), field: nil)
        let foreign = PasteTarget(pid: target.pid + 1, window: target.window, field: nil)
        guard target.matches(run([.ready(target)]).target), reads == 1,
              target.matches(run([.missingField, .busy, .ready(target)]).target), reads == 3,
              target.matches(run([.missingWindow, .ready(target)], restoring: target).target), reads == 2,
              case .changed = run([.ready(other), .ready(target)], restoring: target), reads == 1,
              case .denied = run([.denied, .ready(target)]), reads == 1,
              case .changed = run([.changed, .ready(target)]), reads == 1,
              case .missingField = run([.missingField]), reads == 4,
              case .busy = run([.busy, .ready(target)], expired: true), reads == 1
        else { throw Failed(check: "paste recovery, cancellation and identity checks") }
        print("PASS paste focus · delayed editor and window · changed target · permission denied · timeout")
        guard window.matches(run([.ready(window)]).target), reads == 2,
              window.matches(run([.ready(window)], restoring: window).target), reads == 1,
              target.matches(run([.ready(window), .ready(target)]).target), reads == 2,
              window.matches(run([.ready(window), .busy, .ready(window)]).target), reads == 4,
              case .missingField = run([.ready(window)], expired: true), reads == 1,
              case .denied = run([.ready(window), .denied]), reads == 2,
              case .busy = run([.ready(window), .busy]), reads == 4,
              case .changed = run([.ready(window), .ready(different)]), reads == 2,
              case .changed = run([.ready(window), .ready(foreign)]), reads == 2,
              case .changed = run([.ready(different)], restoring: window),
              case .changed = run([.ready(foreign)], restoring: window),
              case .changed = run([.ready(target)], restoring: window),
              case .changed = run([.ready(window)], restoring: target),
              case .missingField = run([.missingField], restoring: target)
        else { throw Failed(check: "stable window and control identity before paste") }
        print("PASS paste window · two stable reads · same foreground window · no focus downgrade")
    }
}
