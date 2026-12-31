import Foundation

/// Transaction scoped to one specific native panel. All operations here run
/// on a worker. Never paste into the current app or use a global key event.
final class LocationDriver: DialogDriver {
    private let target: DialogTarget
    private let app: AXNode
    private let cancelled: () -> Bool
    private var oldFields: [AXNode] = []
    private var location: AXNode?
    private var go: AXNode?

    init(target: DialogTarget, cancelled: @escaping () -> Bool) {
        self.target = target
        self.cancelled = cancelled
        app = AX.application(target.pid)
    }

    var active: Bool { focus == .verified }

    var focus: DialogFocus {
        guard target.action != nil, !AX.accessDenied, !cancelled(), AX.authorized(target.pid), AX.isFrontmost(app, pid: target.pid),
            AX.bounds(target.dialog) != nil, !AX.accessDenied
        else { return .changed }
        guard let window = AX.element(app, "AXFocusedWindow") else {
            return !cancelled() && !AX.accessDenied && AX.authorized(target.pid) ? .pending : .changed
        }
        guard !AX.flag(window, "AXMinimized"), !AX.accessDenied else { return .changed }
        if target.matchesFocus(window, sheets: { AX.sheets(window) }) {
            return !cancelled() && !AX.accessDenied ? .verified : .changed
        }
        // A go-to sheet may itself become the focused window.
        if AX.ancestors(window).contains(where: { AX.same($0, target.dialog) }) {
            return !cancelled() && !AX.accessDenied ? .verified : .changed
        }
        // Current AppKit can expose GoToWindow as a distinct focused sheet.
        // Require the exact identifier plus a unique live original chooser in this same app.
        guard AX.isNativeLocationWindow(window), uniqueOriginalChooser(), !AX.accessDenied, !cancelled()
        else { return .changed }
        return .verified
    }

    private func uniqueOriginalChooser() -> Bool {
        let windows = AX.elements(app, "AXWindows", limit: 12)
        var matches: [AXNode] = []
        for candidate in windows + windows.flatMap({ AX.sheets($0) }) {
            let id = AX.text(candidate, "AXIdentifier").lowercased()
            if DialogSignals.nativeOpenIDs.contains(id),
                AX.bounds(candidate) != nil, !matches.contains(where: { AX.same($0, candidate) })
            { matches.append(candidate) }
        }
        return matches.count == 1 && AX.same(matches[0], target.dialog)
    }

    private var focused: AXNode? {
        AX.element(app, "AXFocusedUIElement")
    }

    func showLocation() -> Bool {
        guard let action = target.action, let current = DialogProbe.find(pid: target.pid),
            target.same(as: current), AX.same(action, current.action),
            AX.sheets(target.dialog).isEmpty
        else { return false }
        oldFields = AX.controls(target.dialog).compactMap { item in
            item.role == "AXTextField" || item.role == "AXComboBox" ? item.node : nil
        }
        if let focused { oldFields.append(focused) }
        let posted = active && AX.post(.goTo, to: target.pid)
        AX.trace(target.pid, posted ? "selection-go-to-posted" : "selection-go-to-not-posted")
        return posted
    }

    private func isGoButton(_ node: AXNode) -> Bool {
        if AX.text(node, "AXIdentifier").lowercased() == "go-button" { return true }
        let title = DialogSignals.normalized(AX.text(node, "AXTitle"))
        return ["go", "前往", "前往文件夹", "移動", "aller", "gehe zu", "ir", "vai", "이동"].contains(title)
    }

    func findLocationField() -> Bool {
        guard let field = focused, !oldFields.contains(where: { AX.same(field, $0) }) else { return false }
        let role = AX.text(field, "AXRole")
        let tag = AX.text(field, "AXIdentifier").lowercased()
        let subrole = AX.text(field, "AXSubrole").lowercased()
        guard ["AXTextField", "AXComboBox"].contains(role),
            !subrole.contains("search"), !subrole.contains("secure"), !tag.contains("search"),
            !tag.contains("save"), !tag.contains("name-field")
        else { return false }
        guard AX.writable(field) else { return false }

        // Exclude the chooser's original text fields. Require a new sheet or
        // popover inside this very chooser, or an explicit location control.
        let chain = AX.ancestors(field)
        let owner = chain.firstIndex { AX.same($0, target.dialog) }
        let overlay = chain.prefix(owner ?? chain.count).first { parent in
            ["AXSheet", "AXPopover"].contains(AX.text(parent, "AXRole"))
        }
        let attached =
            overlay.map { candidate in
                AX.sheets(target.dialog).contains { AX.same($0, candidate) }
            } ?? false
        let exactLocation = tag == "pathtextfield" && chain.contains(where: AX.isNativeLocationWindow)
            && uniqueOriginalChooser()
        guard owner != nil || attached || exactLocation else { return false }
        let identified = tag.contains("go-to") || tag.contains("gotofolder") || tag.contains("goto-field")
        guard overlay != nil || identified || exactLocation else { return false }
        if let overlay {
            let title = DialogSignals.normalized(AX.text(overlay, "AXTitle"))
            let otherPrompt = ["new folder", "create", "save", "rename", "新建", "创建", "重新命名", "重命名", "储存", "保存"]
            guard !otherPrompt.contains(where: title.contains) else { return false }
            if let button = AX.element(overlay, "AXDefaultButton") {
                guard isGoButton(button) else { return false }
                go = button
            } else {
                go =
                    AX.controls(overlay, budget: 20).first { $0.role == "AXButton" && isGoButton($0.node) }?
                    .node
            }
        }
        location = field
        AX.trace(target.pid, "selection-found-location-field")
        return true
    }

    private func fieldIsCurrent(_ field: AXNode) -> Bool {
        active && AX.same(focused, field) && !cancelled()
    }

    func fillAndVerify(_ path: String) -> Bool {
        guard let field = location, SelectionPolicy.allowedPath(path), fieldIsCurrent(field),
            AX.setText(field, path),
            fieldIsCurrent(field)
        else { return false }
        let matches = AX.text(field, "AXValue") == path
        AX.trace(target.pid, matches ? "selection-filled-and-verified" : "selection-fill-readback-failed")
        return matches
    }

    func acceptLocation(_ path: String) -> Bool {
        guard let field = location, fieldIsCurrent(field), AX.text(field, "AXValue") == path else {
            return false
        }
        if let go { return isGoButton(go) && fieldIsCurrent(field) && AX.press(go) }
        // Newer macOS versions use a location popover with no Go button.
        guard AX.text(field, "AXValue") == path, fieldIsCurrent(field) else { return false }
        return AX.post(.enter, to: target.pid)
    }

    private func path(in row: AXNode) -> URL? {
        for node in [row] + AX.controls(row, budget: 10).map(\.node) {
            for key in ["AXURL", "AXFilename"] {
                let value = AX.raw(node, key)
                if let url = value as? URL, url.isFileURL { return url }
                if let path = value as? String {
                    if SelectionPolicy.allowedPath(path) {
                        return URL(fileURLWithPath: path, isDirectory: false)
                    }
                    if path.hasPrefix("file://"), let url = URL(string: path), url.isFileURL { return url }
                }
            }
        }
        return nil
    }

    func selectedFiles() -> [URL]? {
        guard !AX.same(location, focused), AX.sheets(target.dialog).isEmpty else { return nil }
        var files = Set<URL>()
        for (view, role) in AX.fileViews(target.dialog) {
            guard ["AXOutline", "AXTable", "AXBrowser", "AXList", "AXGrid"].contains(role) else { continue }
            if role == "AXBrowser" { continue } // each native column has its own lists
            var rows = AX.elements(view, "AXSelectedRows", limit: 2)
            if rows.isEmpty { rows = AX.elements(view, "AXSelectedChildren", limit: 2) }
            if rows.isEmpty { continue }
            guard rows.count == 1, let file = path(in: rows[0]) else { return nil }
            if file.hasDirectoryPath { continue }
            files.insert(file)
        }
        return Array(files)
    }

    func pressOpen(ifStillSelected file: URL) -> Bool {
        guard let current = DialogProbe.find(pid: target.pid), target.same(as: current),
            let action = current.action, AX.same(action, target.action), Selection.singleMatch(selectedFiles(), file),
            active, !cancelled()
        else { return false }
        return AX.press(action)
    }
}
