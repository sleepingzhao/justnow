import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

private func require(_ ok: @autoclosure () -> Bool, _ description: String) {
    if !ok() { fatalError("FAIL: " + description) }
}

@main
struct PortableTests {
    static func main() throws {
        try files()
        try pixels()
        policies()
        try transactions()
        try AccessibilityTests.run()
        layout()
        print("PASS Swift ↔ Rust, file selection, image storage, safety policy and geometry")
    }

    static func files() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("justnow-\(UUID())", isDirectory: true)
        let root = tmp.appendingPathComponent("中文 下载", isDirectory: true)
        let nested = root.appendingPathComponent("nested", isDirectory: true)
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        let a = SourceFolder(url: root, label: "下载")
        let b = SourceFolder(url: nested, label: "子目录")
        let missing = SourceFolder(url: tmp.appendingPathComponent("missing"), label: "missing")
        require(Core.scan([]).files.isEmpty, "No implicit home access")
        for i in 0..<12 {
            let file = root.appendingPathComponent("测试 \(i).txt")
            try Data().write(to: file)
            try fm.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000 + Double(i))],
                ofItemAtPath: file.path)
        }
        for file in ["test.crdownload", "not.tmp", ".hidden", "~$lock.docx"] {
            try Data().write(to: root.appendingPathComponent(file))
        }
        try Data().write(to: nested.appendingPathComponent("报价单 🎈.pdf"))
        let top = Core.scan([a, a])
        require(top.files.count == 10 && top.files.first?.name == "测试 11.txt", "Top 10, root-only, filtered")
        require(top.files.last?.name == "测试 2.txt", "Deterministic ordering")
        let more = Core.scan([missing, a, b])
        require(more.failures == [missing.url], "Revoked path doesn't affect other folders")
        require(
            more.files.first?.source == "子目录" && more.files.first?.name == "报价单 🎈.pdf",
            "Multiple grants, Unicode")
        require(more.files.first?.age == "刚刚", "Relative time")
    }

    static func pixels() throws {
        require(!Core.canEncode(width: Int.max, height: Int.max), "No integer overflow")
        require(!Core.canEncode(width: 1, height: 0), "Zero height")
        require(Core.saveRGBA([0, 0], width: 1, height: 1) == nil, "Invalid buffer rejected")
        let image = Core.saveRGBA([255, 0, 0, 255, 0, 64, 0, 128], width: 2, height: 1)
        guard let image else { fatalError("Missing temporary image") }
        defer { try? FileManager.default.removeItem(at: image) }
        let data = try Data(contentsOf: image)
        require(Array(data.prefix(8)) == [137, 80, 78, 71, 13, 10, 26, 10], "Valid PNG signature")
        require(data.count > 24 && data[19] == 2 && data[23] == 1, "Valid dimensions")
        require(image.lastPathComponent.hasPrefix("JustNow-"), "Private filename")
        let attributes = try FileManager.default.attributesOfItem(atPath: image.path)
        require((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600, "User-only file mode")
    }

    static func policies() {
        var d = DialogSignals(
            role: "AXSheet", subrole: "", identifier: "open-panel",
            title: "", action: "打开", actionID: "open-button", hasCancel: true,
            hasFileView: false, hasSaveField: false)
        require(d.isOpen, "Chinese sheet")
        d.identifier = ""
        d.actionID = ""
        require(!d.isOpen, "Ignore generic alert")
        d.hasFileView = true
        d.action = "Upload"
        require(d.isOpen, "English upload sheet")
        for label in ["选取文件…", "选择要上传的文件", "Choose File to Upload", "Open Files…"] {
            d.action = label
            require(d.isOpen, "Explicit file chooser: \(label)")
        }
        for label in ["选取", "选取文件夹", "Choose Folder", "Open Directory", "Upload Folder"] {
            d.action = label
            require(!d.isOpen, "No handoff to ambiguous or folder destination")
        }
        d.action = "Upload"
        d.hasSaveField = true
        require(!d.isOpen, "Never touch Save As")
        d.hasSaveField = false
        for title in ["Save As", "选择文件夹", "Choose Directory", "选择目录", "导出"] {
            d.title = title
            require(!d.isOpen, "Reject \(title)")
        }
        d.title = "Open"
        d.action = "Choose"
        require(!d.isOpen, "Ambiguous choose action")
        let url = URL(fileURLWithPath: "/tmp/中文 1.txt", isDirectory: false)
        require(SelectionPolicy.exactFile(url, matches: url), "Unicode exact selection")
        require(
            !SelectionPolicy.exactFile(URL(fileURLWithPath: "/elsewhere/中文 1.txt"), matches: url),
            "No basename confirmation")
        require(!SelectionPolicy.exactFile(URL(string: "file://another-host/tmp/check.txt"),
            matches: URL(fileURLWithPath: "/tmp/check.txt")), "Remote file authority must not match a local file")
        require(!SelectionPolicy.exactFile(nil, matches: url), "Never confirm absent selection")
        require(
            !SelectionPolicy.allowedPath("relative") && !SelectionPolicy.allowedPath("/tmp/a\nb"),
            "Control characters")
    }

    private final class Driver: DialogDriver {
        var active = true
        var ready = true
        var readback = true
        var canPress = true
        var selection: [URL]?
        var events: [String] = []

        func showLocation() -> Bool {
            events.append("show")
            return true
        }
        func findLocationField() -> Bool { ready }
        func fillAndVerify(_ path: String) -> Bool {
            events.append(path)
            return readback
        }
        func acceptLocation(_ path: String) -> Bool {
            events.append("go")
            return true
        }
        func selectedFiles() -> [URL]? { selection }
        func pressOpen(ifStillSelected file: URL) -> Bool {
            if canPress { events.append("open") }
            return canPress
        }
    }

    static func transactions() throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent(
            "justnow-transaction-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        let file = tmp.appendingPathComponent("合同 #100% + 🎈.pdf", isDirectory: false)
        try Data().write(to: file)
        let other = tmp.appendingPathComponent("other/合同 #100% + 🎈.pdf", isDirectory: false)
        let link = tmp.appendingPathComponent("alias.pdf", isDirectory: false)
        try fm.createSymbolicLink(at: link, withDestinationURL: file)
        let d = Driver()
        func perform(_ auto: Bool = true, _ wait: () -> Void = {}) -> SelectionOutcome {
            d.events.removeAll()
            return Selection.run(d, file: file, automatic: auto, wait: wait)
        }
        require(!Selection.usable(tmp) && !Selection.usable(link), "Refuse folders and substituted symlinks")
        d.selection = [file]
        require(
            perform(false) == .filled && d.events == ["show", file.path], "Manual never presses Go or Open")
        require(
            perform() == .opened && d.events == ["show", file.path, "go", "open"], "Verified automatic flow")
        d.canPress = false
        require(perform() == .review && !d.events.contains("open"), "Second readback changed")
        d.canPress = true
        for selection: [URL]? in [nil, [], [other], [other, file], [file, file]] {
            d.selection = selection
            require(
                perform() == .review && d.events == ["show", file.path, "go"], "Unknown or multiple selection")
        }
        d.readback = false
        require(perform() == .cannotFill && !d.events.contains("go"), "Do not accept unverified entry")
        d.readback = true
        d.ready = false
        require(perform() == .cannotLocate && d.events == ["show"], "Timeout cannot type elsewhere")
        d.ready = true
        require(
            perform(true) { d.active = false } == .changed && d.events == ["show"], "Focus changed mid-flight")
        d.active = true
        d.selection = [file]
        require(
            perform(true) { if d.events.contains("go") { d.active = false } } == .changed
                && !d.events.contains("open"), "Cancel between Go and Open")
        d.active = true
        try fm.removeItem(at: file)
        require(perform() == .unavailable && d.events.isEmpty, "Deleted file triggers no UI action")
    }

    static func layout() {
        let r = CGRect(x: -1550, y: 100, width: 930, height: 600)
        let screen = CGRect(x: -1920, y: 0, width: 1920, height: 1000)
        let d = PanelGeometry.fromAccessibility(r, primaryTop: 1080)
        require(d.minY == 380, "Y coordinate conversion")
        require(
            PanelGeometry.destination(for: d, screens: [screen, CGRect(x: 0, y: 0, width: 1500, height: 950)])
                == screen, "Left screen")
        let frame = PanelGeometry.place(dialog: d, visible: screen, folded: false, button: nil, fileCount: 10)
        require(screen.contains(frame) && frame.minX == d.maxX + 8, "Dock on right on the left display")
        let visible = CGRect(x: 0, y: 0, width: 1512, height: 949)
        let centered = CGRect(x: 322, y: 220, width: 868, height: 510)
        let right = PanelGeometry.outsideList(dialog: centered, visible: visible, fileCount: 10)!
        require(right.minX == centered.maxX + 8 && right.maxX == visible.maxX - 6 &&
                right.maxY == centered.maxY, "Narrow the right column instead of covering the dialog")
        let atRight = centered.offsetBy(dx: 285, dy: 0)
        let left = PanelGeometry.outsideList(dialog: atRight, visible: visible, fileCount: 1)!
        require(left.maxX == atRight.minX - 8 && visible.contains(left), "Left when the right side cannot fit")
        for y: CGFloat in [24, 472] {
            let wide = CGRect(x: 80, y: y, width: 1300, height: 440)
            let outside = PanelGeometry.outsideList(dialog: wide, visible: visible, fileCount: 9)!
            require(visible.contains(outside) && !outside.intersects(wide), "Use vertical space before covering files")
        }
        require(PanelGeometry.outsideList(dialog: visible, visible: visible, fileCount: 3) == nil,
                "Do not mistake an overlapping frame for an outside placement")
        func layout(_ dialog: CGRect, _ drop: Bool, _ rows: Bool = false,
                    folded: Bool = false) -> PanelGeometry.Layout {
            PanelGeometry.layout(dialog: dialog, visible: visible, folded: folded, button: nil,
                                 fileCount: 10, needsDrop: drop, preferred: rows ? .rows : .icons)
        }
        require(layout(centered, false).frame == right && layout(centered, false).selection == .outside,
                "Accessible controls keep the complete list outside")
        let edge = layout(centered, true)
        require(edge.selection == .icons && visible.contains(edge.frame), "Dock labels outside the chooser")
        let legacy = PanelGeometry.layout(dialog: centered, visible: visible, folded: false,
                                         button: nil, fileCount: 10, needsDrop: true, preferred: .outside)
        require(legacy.frame == edge.frame && legacy.choices == [.icons, .rows],
                "A previous outside preference must not force dragging")
        require(edge.frame.intersection(centered).width == PanelGeometry.iconOverlap &&
                edge.frame.minX + PanelGeometry.iconPressWidth < centered.maxX &&
                edge.frame.minY >= centered.minY + 72 && edge.frame.maxY <= centered.maxY - 58,
                "All icon presses reach the file area, away from buttons and toolbar")
        let expanded = layout(centered, true, true)
        require(expanded.selection == .rows && centered.contains(expanded.frame), "Full-row mode is reversible")
        require(layout(atRight, false).frame.maxX == left.maxX && layout(atRight, false).selection == .outside,
                "Direct selection remains available on the left")
        require(layout(atRight, true).selection == .icons && layout(atRight, true, true).selection == .rows,
                "Keep the selected click mode when the right margin disappears")
        require(layout(visible, true).selection == .icons, "Still clickable on a maximized chooser")
        var previousX: CGFloat?
        for gap in stride(from: Int(visible.width - centered.width), through: 0, by: -1) {
            let dialog = centered.offsetBy(dx: visible.maxX - centered.maxX - CGFloat(gap), dy: 0)
            let docked = layout(dialog, true)
            let frame = docked.frame
            require(docked.selection == .icons && visible.contains(frame) &&
                    frame.width >= PanelGeometry.minListWidth && frame.minX >= dialog.minX + 184 &&
                    frame.minX + PanelGeometry.iconPressWidth < dialog.maxX &&
                    frame.minY >= dialog.minY + 72 && frame.maxY <= dialog.maxY - 58,
                    "Keep every icon in the file area throughout a horizontal move")
            if let previousX {
                require((0...1).contains(frame.minX - previousX), "No jump or side switch as the gap narrows")
            }
            previousX = frame.minX
        }
        for clipped in [CGRect(x: 1230, y: 60, width: 868, height: 500),
                        CGRect(x: 10, y: 120, width: 600, height: 300)] {
            let badge = layout(clipped, true)
            require(badge.selection == .needsSpace && badge.choices.isEmpty && visible.contains(badge.frame),
                    "An unusable file area shows a size hint instead of drag-only rows")
        }
        let maximized = layout(visible, false)
        require(maximized.selection == .outside && maximized.frame.minY >= visible.minY + 72 &&
                maximized.frame.maxY <= visible.maxY - 58,
                "Keep controls clear even if there is no space outside")
        for count in 0...10 {
            for x: CGFloat in [-400, 10, 195, 322, 470, 595, 1210] {
                let chooser = CGRect(x: x, y: 124.5, width: 868, height: 510)
                for mode in PanelGeometry.SelectionArea.allCases {
                    let view = PanelGeometry.layout(dialog: chooser, visible: visible, folded: false,
                                                   button: nil, fileCount: count, needsDrop: true, preferred: mode)
                    require(visible.contains(view.frame), "Moving a chooser must keep the panel on the same display")
                    if view.choices.contains(mode) {
                        require(view.selection == mode, "Honor preferred placement when it fits")
                    }
                    require(view.selection != .outside && !view.choices.contains(.outside),
                            "A chooser without accessible controls never falls back to drag-only")
                    if view.selection == .icons {
                        require(chooser.contains(CGPoint(x: view.frame.minX + PanelGeometry.iconPressWidth,
                                                         y: view.frame.midY)), "Icon column stays over chooser")
                    }
                }
            }
        }
        require(layout(centered, true, true, folded: true).selection == .outside,
                "Folding disables handoff")
        let narrow = CGRect(x: 0, y: 0, width: 780, height: 480)
        let full = PanelGeometry.place(dialog: narrow, visible: narrow, folded: true, button: nil, fileCount: 0)
        require(narrow.contains(full) && full.height == 32, "Reopen button on narrow display")
        let large = PanelGeometry.place(
            dialog: narrow, visible: narrow, folded: false, button: nil, fileCount: 10)
        require(narrow.contains(large), "Clip tall list")
        require(PanelGeometry.destination(for: d, screens: [narrow]) == nil, "Off-screen hidden")
        for count in [0, 1, 2, 10] {
            guard let inside = PanelGeometry.insetList(dialog: d, visible: screen, fileCount: count)
            else { fatalError("Missing list for ordinary chooser") }
            require(screen.contains(inside) && d.contains(inside), "Every file row is over the chooser")
            require(inside.minX >= d.minX + 184 && inside.minY >= d.minY + 72
                && inside.maxY <= d.maxY - 58, "Avoid sidebar, buttons and toolbar")
            require(inside.height >= 222 && inside.width >= 276, "At least one complete row")
        }
        for rect in [CGRect.zero, CGRect(x: 10, y: 10, width: 477, height: 440),
                     CGRect(x: 10, y: 10, width: 600, height: 361), d] {
            require(PanelGeometry.insetList(dialog: rect, visible: narrow, fileCount: 2) == nil,
                    "No stationary click on a small or offscreen window")
        }
        require(PanelGeometry.matchesWindow(d.offsetBy(dx: 0.5, dy: -1), expected: d), "Pixel rounding")
        require(!PanelGeometry.matchesWindow(d.offsetBy(dx: 2, dy: 0), expected: d), "Moved window")
        require(!PanelGeometry.matchesWindow(d.insetBy(dx: 0, dy: 12), expected: d), "Resized window")
        require(!PanelGeometry.matchesWindow(.zero, expected: .zero), "No empty match")
    }
}
