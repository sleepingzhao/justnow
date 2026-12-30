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
        require(screen.contains(frame) && !frame.intersects(d), "Dock on right")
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
