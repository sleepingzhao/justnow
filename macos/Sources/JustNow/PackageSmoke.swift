import AppKit
import SwiftUI

/// Exercise the installed executable without inspecting other apps or touching user state.
@MainActor
enum PackageSmoke {
    struct Failed: Error { let check: String }
    static func run() throws {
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
        model.insetList = true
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
        model.insetList = false
        guard inset.handoffRow(at: stationary) == nil else { throw Failed(check: "preview uses native drag") }
        print("PASS JustNow packaged app · offscreen AppKit/SwiftUI · folder bookmark → Rust recent files · exact native drag URL · file and clipboard row hit testing")
    }
}
