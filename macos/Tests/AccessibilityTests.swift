import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

// Test target only. The production probe and location driver run against an
// in-memory tree here. The application instead links JustNow/Accessibility.swift.
final class AXNode {
    private var attributes: [String: Any] = [:]
    weak var parent: AXNode?
    var frame: CGRect? = CGRect(x: 240, y: 140, width: 840, height: 520)
    init(_ role: String, id: String = "", title: String = "") {
        self["AXRole"] = role
        self["AXIdentifier"] = id
        self["AXTitle"] = title
        self["AXEnabled"] = true
    }
    subscript(_ key: String) -> Any? {
        get { key == "AXParent" ? parent : attributes[key] }
        set { attributes[key] = newValue }
    }
    func children(_ nodes: AXNode...) {
        for node in nodes { node.parent = self }
        self["AXChildren"] = nodes
    }
}

enum AX {
    static var accessDenied = false
    static var deniedWindow: AXNode?
    static var trusted = true
    static func authorized(_ pid: pid_t) -> Bool { trusted }
    static func trace(_ pid: pid_t, _ marker: String) {}
    static let system = AXNode("AXSystemWide")
    static let app = AXNode("AXApplication")
    static var events: [String] = []
    static var onLocation: () -> Void = {}
    static var onGo: () -> Void = {}
    static var onFileURLRead: (() -> Void)?
    static func application(_ pid: pid_t) -> AXNode { app }
    static func isFrontmost(_ app: AXNode, pid: pid_t) -> Bool { flag(app, "AXFrontmost") }
    static func same(_ a: AXNode?, _ b: AXNode?) -> Bool { a != nil && a === b }
    static func bounds(_ node: AXNode) -> CGRect? { node.frame }
    static func raw(_ node: AXNode, _ key: String) -> Any? {
        let value = node[key]
        if key == "AXURL", value != nil { onFileURLRead?() }
        return value
    }
    static func flag(_ node: AXNode, _ key: String) -> Bool { node[key] as? Bool == true }
    static func text(_ node: AXNode, _ key: String) -> String { node[key] as? String ?? "" }
    static func element(_ node: AXNode, _ key: String) -> AXNode? { node[key] as? AXNode }
    static func elements(_ node: AXNode, _ key: String, limit: Int = 32) -> [AXNode] {
        if node === deniedWindow && key == "AXChildren" { accessDenied = true; return [] }
        return Array(((node[key] as? [AXNode]) ?? []).prefix(limit))
    }
    static func writable(_ field: AXNode) -> Bool { flag(field, "AXEditable") }
    static func setText(_ field: AXNode, _ path: String) -> Bool {
        events.append("fill")
        field["AXValue"] = path
        return true
    }
    static func press(_ button: AXNode) -> Bool {
        guard flag(button, "AXEnabled") else { return false }
        events.append(text(button, "AXIdentifier"))
        if text(button, "AXIdentifier") == "go-button" { onGo() }
        return true
    }
    static func post(_ key: LocationKey, to pid: pid_t) -> Bool {
        if key == .goTo {
            events.append("location")
            onLocation()
        } else {
            events.append("enter")
            onGo()
        }
        return true
    }
}

enum AccessibilityTests {
    static func run() throws {
        let app = AX.app
        let pid = getpid() + 1
        let host = AXNode("AXWindow")
        let dialog = AXNode("AXSheet", id: "open-panel")
        let open = AXNode("AXButton", id: "open-button", title: "打开")
        let cancel = AXNode("AXButton", id: "cancel-button", title: "取消")
        let search = AXNode("AXTextField", id: "search-field")
        let scroll = AXNode("AXScrollArea")
        let list = AXNode("AXOutline")
        scroll.children(list)
        search["AXEditable"] = true
        dialog.children(open, cancel, scroll, search)
        host.children(dialog)
        app["AXFocusedWindow"] = host
        app["AXFrontmost"] = true
        app["AXFocusedUIElement"] = search
        defer {
            AX.onGo = {}
            AX.onLocation = {}
            AX.onFileURLRead = nil
            app["AXFocusedWindow"] = nil
            app["AXFocusedUIElement"] = nil
        }
        func probe() -> DialogTarget? { DialogProbe.find(pid: pid) }
        AX.trusted = false
        precondition(probe() == nil, "Cannot monitor without AX trust")
        AX.trusted = true
        precondition(DialogProbe.find(pid: getpid()) == nil, "Ignore own folder picker")
        host["AXMinimized"] = true
        precondition(probe() == nil, "Ignore minimized dialogs")
        host["AXMinimized"] = false
        open["AXTitle"] = "保存"
        precondition(probe() == nil, "Save dialog")
        open["AXTitle"] = "打开"
        dialog["AXTitle"] = "选择文件夹"
        precondition(probe() == nil, "Folder dialog")
        dialog["AXTitle"] = ""
        let nativeOK = AXNode("AXButton", id: "OKButton", title: "打开")
        nativeOK["AXEnabled"] = false
        let nativeCancel = AXNode("AXButton", id: "CancelButton", title: "取消")
        dialog.children(nativeOK, nativeCancel, scroll, search)
        precondition(probe()?.action === nativeOK, "AppKit OKButton must match when disabled")
        nativeOK["AXTitle"] = "选择文件夹"
        precondition(probe() == nil, "An actual native folder picker is not a file chooser")
        dialog.children(open, cancel, scroll, search)
        let target = probe()!
        precondition(target.dialog === dialog && target.action === open, "Child sheet")
        host["AXSheets"] = [dialog]
        precondition(target.same(as: probe()), "Attached sheet")
        dialog.frame?.origin.x = 411
        precondition(DialogProbe.find(pid: pid, tracking: target)?.frame.minX == 411, "Track a moved window")
        dialog["AXSheets"] = [AXNode("AXSheet")]
        precondition(DialogProbe.find(pid: pid, tracking: target) == nil, "Hide behind a nested sheet")
        dialog["AXSheets"] = nil
        app["AXFocusedWindow"] = dialog
        dialog["AXRole"] = "AXWindow"
        dialog["AXSubrole"] = "AXDialog"
        precondition(target.same(as: probe()), "Standalone panel")
        AX.deniedWindow = dialog
        dialog["AXTitle"] = "打开"
        let preview = probe()!
        precondition(preview.action == nil && !target.same(as: preview))
        AX.accessDenied = false
        precondition(DialogProbe.find(pid: pid, tracking: preview)?.dialog === dialog && !AX.accessDenied)
        dialog["AXTitle"] = "选择文件夹"
        precondition(DialogProbe.find(pid: pid, tracking: preview) == nil)
        dialog["AXRole"] = "AXSheet"
        dialog["AXTitle"] = ""
        for label in ["", "选择文件夹", "选择", "Save", "Open Folder", "打开项目文件夹", "选取文件夹", "Upload Folder"] {
            AX.accessDenied = false
            dialog["AXDescription"] = label
            precondition(probe() == nil)
        }
        for id in ["NSOpenPanel", "com.apple.AppKit.OpenPanel", "openpanel", "open-panel"] {
            AX.accessDenied = false
            dialog["AXIdentifier"] = id
            dialog["AXDescription"] = "打开"
            precondition(probe()?.dialog === dialog)
        }
        for label in ["选取文件…", "选择要上传的文件", "Choose File to Upload"] {
            AX.accessDenied = false
            dialog["AXDescription"] = label
            guard let filePanel = probe(), filePanel.action == nil else {
                fatalError("Expected a restricted native file chooser")
            }
        }
        AX.accessDenied = false
        dialog["AXDescription"] = "打开"
        let sheetPreview = probe()!
        precondition(sheetPreview.action == nil)
        AX.accessDenied = false
        app["AXFocusedWindow"] = host
        precondition(sheetPreview.same(as: probe()), "Keep a restricted chooser when its parent has focus")
        AX.accessDenied = false
        precondition(sheetPreview.same(as: DialogProbe.find(pid: pid, tracking: sheetPreview)) && !AX.accessDenied,
                     "Tracking the parent must not revisit the refused subtree")
        precondition(sheetPreview.matchesFocus(dialog, sheets: { fatalError("Already focused") }))
        precondition(sheetPreview.matchesFocus(host, sheets: { AX.sheets(host) }))
        let replacement = AXNode("AXSheet", id: "open-panel")
        replacement["AXDescription"] = "打开"
        replacement.frame = dialog.frame
        host["AXSheets"] = [replacement]
        precondition(!sheetPreview.matchesFocus(host, sheets: { AX.sheets(host) }),
                     "Matching labels and geometry do not establish the same chooser")
        host["AXSheets"] = [dialog, replacement]
        precondition(!sheetPreview.matchesFocus(host, sheets: { AX.sheets(host) }) && probe() == nil,
                     "Never guess between multiple sheets")
        host["AXSheets"] = [dialog]
        app["AXFocusedWindow"] = dialog
        AX.deniedWindow = nil
        dialog["AXDescription"] = "选择文件夹"
        precondition(probe() == nil)
        dialog["AXDescription"] = ""
        app["AXFocusedWindow"] = nil
        app["AXMainWindow"] = dialog
        precondition(probe() == nil, "Never act on an unfocused main window")
        app["AXFocusedWindow"] = host

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("JustNow AX \(UUID()).txt")
        try Data().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let denied = LocationDriver(target: sheetPreview, cancelled: { false })
        precondition(Selection.run(denied, file: url, automatic: true, wait: {}) == .changed)
        precondition(!denied.showLocation() && AX.events.isEmpty)
        let row = AXNode("AXRow")
        let cell = AXNode("AXCell")
        let name = AXNode("AXStaticText")
        name["AXURL"] = url.absoluteString
        row.children(cell)
        cell.children(name)
        let field = AXNode("AXTextField")
        field["AXEditable"] = true
        let sheet = AXNode("AXSheet")
        let go = AXNode("AXButton", id: "go-button", title: "前往")
        sheet.children(field, go)
        sheet.parent = dialog
        AX.onLocation = {
            dialog["AXSheets"] = [sheet]
            app["AXFocusedUIElement"] = field
        }
        AX.onGo = {
            app["AXFocusedUIElement"] = list
            dialog["AXSheets"] = nil
            list["AXSelectedRows"] = [row]
        }
        func perform(automatic: Bool = true, wait: () -> Void = {}) -> SelectionOutcome {
            AX.events = []
            app["AXFocusedUIElement"] = search
            dialog["AXSheets"] = nil
            field["AXValue"] = nil
            let driver = LocationDriver(target: target, cancelled: { false })
            return Selection.run(driver, file: url, automatic: automatic, wait: wait)
        }
        precondition(perform(automatic: false) == .filled && AX.events == ["location", "fill"])
        precondition(AX.text(field, "AXValue") == url.path && search["AXValue"] == nil)
        precondition(perform() == .opened && AX.events == ["location", "fill", "go-button", "open-button"])
        // Modal transitions can temporarily clear AXFocusedWindow without
        // changing the foreground app. Do not write until the same host returns.
        let showSheet = AX.onLocation
        let finishSheet = AX.onGo
        var transitions = 0
        AX.onLocation = {
            showSheet()
            app["AXFocusedWindow"] = nil
        }
        AX.onGo = {
            finishSheet()
            app["AXFocusedWindow"] = nil
        }
        let delayed = perform {
            transitions += 1
            if transitions == 3 || transitions == 6 { app["AXFocusedWindow"] = host }
        }
        precondition(delayed == .opened && AX.events == ["location", "fill", "go-button", "open-button"],
                     "Interrupted focus while the location sheet opens and closes")
        app["AXFocusedWindow"] = host
        AX.onGo = finishSheet
        transitions = 0
        let replaced = perform {
            transitions += 1
            if transitions == 2 { app["AXFocusedWindow"] = AXNode("AXWindow") }
            if transitions == 3 { app["AXFocusedWindow"] = host }
        }
        precondition(replaced == .changed && transitions == 2 && AX.events == ["location"],
                     "An unrelated window ends the transaction without waiting for the original to return")
        app["AXFocusedWindow"] = host
        transitions = 0
        let revoked = perform {
            transitions += 1
            if transitions == 2 { AX.trusted = false }
        }
        precondition(revoked == .changed && transitions == 2 && AX.events == ["location"])
        AX.trusted = true
        app["AXFocusedWindow"] = host
        AX.onLocation = showSheet
        app["AXFocusedWindow"] = nil
        transitions = 0
        let coldClick = perform {
            transitions += 1
            if transitions == 2 { app["AXFocusedWindow"] = host }
        }
        precondition(coldClick == .opened && AX.events == ["location", "fill", "go-button", "open-button"],
                     "A brief missing focused window on first click must not drop or replay the action")
        app["AXFocusedWindow"] = nil
        transitions = 0
        let noWindow = perform { transitions += 1 }
        precondition(noWindow == .changed && transitions == 5 && AX.events.isEmpty)
        app["AXFocusedWindow"] = host
        print("PASS first click, attached chooser, transient focus, target change and permission revocation")
        // Run the real driver through the native standalone variant, including
        // AppKit's button IDs and the final selection readback before AXPress.
        app["AXFocusedWindow"] = dialog
        dialog["AXRole"] = "AXWindow"
        open["AXIdentifier"] = "OKButton"
        cancel["AXIdentifier"] = "CancelButton"
        let beforeOpen = ["location", "fill", "go-button"]
        precondition(perform() == .opened && AX.events == beforeOpen + ["OKButton"])
        precondition(perform(automatic: false) == .filled && AX.events == ["location", "fill"])
        open["AXEnabled"] = false
        precondition(perform() == .review && AX.events == beforeOpen, "No disabled Open action")
        open["AXEnabled"] = true
        let other = url.deletingLastPathComponent().appendingPathComponent("elsewhere")
            .appendingPathComponent(url.lastPathComponent)
        name["AXURL"] = other.absoluteString
        precondition(perform() == .review && AX.events == beforeOpen, "Same name in another directory")
        name["AXURL"] = url.absoluteString
        var reads = 0
        AX.onFileURLRead = {
            reads += 1
            name["AXURL"] = other.absoluteString
        }
        precondition(perform() == .review && AX.events == beforeOpen && reads == 2,
                     "Changed exact path between first read and Open")
        AX.onFileURLRead = nil
        name["AXURL"] = url.absoluteString
        let selectRow = AX.onGo
        AX.onGo = {
            selectRow()
            list["AXSelectedRows"] = [row, AXNode("AXRow")]
        }
        precondition(perform() == .review && AX.events == beforeOpen, "Second selected row")
        AX.onGo = {
            selectRow()
            app["AXFocusedWindow"] = nil
        }
        precondition(perform() == .changed && AX.events == beforeOpen, "Panel closed during Go")
        AX.onGo = selectRow
        app["AXFocusedWindow"] = host
        dialog["AXRole"] = "AXSheet"
        open["AXIdentifier"] = "open-button"
        cancel["AXIdentifier"] = "cancel-button"
        sheet.children(field)
        sheet["AXRole"] = "AXPopover"
        precondition(perform() == .opened && AX.events == ["location", "fill", "enter", "open-button"])
        name["AXURL"] = nil
        name["AXFilename"] = url.lastPathComponent
        precondition(
            perform() == .review && !AX.events.contains("open-button"), "No automatic basename matches")
        sheet["AXTitle"] = "新建文件夹"
        precondition(perform() == .cannotLocate && AX.events == ["location"], "No writes in New Folder")
        sheet["AXTitle"] = ""
        sheet["AXDefaultButton"] = AXNode("AXButton", title: "Rename")
        precondition(perform() == .cannotLocate && AX.events == ["location"], "Unrelated modal action")
        sheet["AXDefaultButton"] = nil
        field["AXSubrole"] = "AXSearchField"
        precondition(perform() == .cannotLocate && AX.events == ["location"], "Never type in Search")
        field["AXSubrole"] = "AXSecureTextField"
        precondition(perform() == .cannotLocate && AX.events == ["location"], "Never type in secure fields")
        field["AXSubrole"] = ""
        // Native 27.x GoToWindow can appear as a separately focused sheet.
        let goToWindow = AXNode("AXSheet", id: "GoToWindow")
        let pathField = AXNode("AXTextField", id: "PathTextField")
        pathField["AXEditable"] = true
        goToWindow.children(pathField)
        app["AXWindows"] = [host, goToWindow]
        AX.onLocation = {
            app["AXFocusedWindow"] = goToWindow
            app["AXFocusedUIElement"] = pathField
        }
        precondition(perform(automatic: false) == .filled, "Exact detached GoToWindow while original chooser remains")
        precondition(AX.text(pathField, "AXValue") == url.path && AX.events == ["location", "fill"])
        app["AXFocusedWindow"] = host
        app["AXWindows"] = [host, goToWindow, AXNode("AXWindow", id: "open-panel")]
        precondition(perform(automatic: false) == .changed && AX.events == ["location"],
                     "Ambiguous native chooser must never receive a path")
        app["AXWindows"] = nil
        app["AXFocusedWindow"] = host
        AX.onLocation = { app["AXFocusedUIElement"] = search }
        precondition(perform() == .cannotLocate && AX.events == ["location"], "Unchanged focus")
        AX.onLocation = { app["AXFocusedWindow"] = AXNode("AXWindow") }
        precondition(perform() == .changed && AX.events == ["location"], "Another window took focus")
        print("PASS AX simulated sheet, popover, standalone dialog and text-field guards")
    }
}
