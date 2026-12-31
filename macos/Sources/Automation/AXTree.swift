import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

enum LocationKey { case goTo, enter }

extension AX {
    static func ancestors(_ node: AXNode, limit: Int = 14) -> [AXNode] {
        var result: [AXNode] = []
        var current = node
        for _ in 0..<limit {
            guard let parent = element(current, "AXParent"), !same(current, parent) else { break }
            result.append(parent)
            if text(parent, "AXRole") == "AXApplication" { break }
            current = parent
        }
        return result
    }

    /// Breadth first, stopping before file contents, browsers and text editors.
    static func controls(_ root: AXNode, budget: Int = 76) -> [(node: AXNode, role: String)] {
        var pending = elements(root, "AXChildren")
        var result: [(AXNode, String)] = []
        var index = 0
        while index < pending.count && index < budget {
            let node = pending[index]
            index += 1
            let role = text(node, "AXRole")
            result.append((node, role))
            switch role {
            case "AXGroup", "AXSplitGroup", "AXScrollArea", "AXLayoutArea", "AXUnknown", "AXRemoteFrame",
                "AXCell":
                if pending.count < budget {
                    pending += elements(node, "AXChildren", limit: min(24, budget - pending.count))
                }
            default: break
            }
        }
        return result
    }


    static func fileViews(_ dialog: AXNode, budget: Int = 110) -> [(node: AXNode, role: String)] {
        let fileRoles = ["AXBrowser", "AXList", "AXOutline", "AXTable", "AXGrid"]
        let containers = ["AXGroup", "AXSplitGroup", "AXScrollArea", "AXLayoutArea", "AXUnknown",
                          "AXRemoteFrame", "AXBrowser"]
        var pending = elements(dialog, "AXChildren", limit: 24)
        var views: [(AXNode, String)] = []
        var index = 0
        while index < pending.count && index < budget {
            let node = pending[index]
            index += 1
            let role = text(node, "AXRole")
            if text(node, "AXIdentifier").lowercased().contains("sidebar") { continue }
            if fileRoles.contains(role) { views.append((node, role)) }
            if containers.contains(role), pending.count < budget {
                pending += elements(node, "AXChildren", limit: min(24, budget - pending.count))
            }
        }
        return views
    }

    static func isNativeLocationWindow(_ node: AXNode) -> Bool {
        ["AXSheet", "AXWindow", "AXDialog", "AXPopover"].contains(text(node, "AXRole"))
            && text(node, "AXIdentifier").lowercased() == "gotowindow"
    }

    static func sheets(_ node: AXNode) -> [AXNode] {
        let listed = elements(node, "AXSheets", limit: 4)
        if !listed.isEmpty { return listed }
        return elements(node, "AXChildren", limit: 12).filter { text($0, "AXRole") == "AXSheet" }
    }
}

struct DialogTarget {
    let pid: pid_t
    let dialog: AXNode
    // A host window can be readable while its system-owned controls are not.
    // Never fabricate an Open control to make such windows actionable.
    let action: AXNode?
    let frame: CGRect
    let buttonFrame: CGRect?

    func same(as other: DialogTarget?) -> Bool {
        guard let other else { return false }
        return pid == other.pid && AX.same(dialog, other.dialog) && (action == nil) == (other.action == nil)
    }

    // AppKit can report either the sheet itself or its containing window.
    // A parent alone is never enough, even if its title or frame matches.
    func matchesFocus(_ window: AXNode, sheets: () -> [AXNode]) -> Bool {
        if AX.same(window, dialog) { return true }
        let attached = sheets()
        return attached.count == 1 && AX.same(attached[0], dialog)
    }
}

enum DialogProbe {
    static func find(pid: pid_t, tracking previous: DialogTarget? = nil) -> DialogTarget? {
        guard pid > 0, pid != getpid(), AX.authorized(pid) else { return nil }
        let app = AX.application(pid)
        guard AX.isFrontmost(app, pid: pid), let window = AX.element(app, "AXFocusedWindow"),
            !AX.flag(window, "AXMinimized"), !AX.accessDenied
        else { AX.trace(pid, "probe-no-focused-window"); return nil }

        // Resolve the focused sheet before inspecting protected children.
        // Depending on AppKit's presentation, focus can alternate between
        // the chooser and its host even without a change of application.
        var preview: DialogTarget?
        guard canInspect(window, pid: pid, preview: &preview) else { return nil }
        if let previous, previous.pid == pid, previous.action == nil, AX.same(window, previous.dialog) {
            return preview
        }
        let sheets = AX.sheets(window)
        guard AX.authorized(pid) else { return nil }
        if AX.accessDenied { return preview }
        guard sheets.count <= 1 else { return nil }
        let node = sheets.first ?? window
        if !sheets.isEmpty {
            guard canInspect(node, pid: pid, preview: &preview) else { return nil }
            if let previous, previous.pid == pid, previous.action == nil, AX.same(node, previous.dialog) {
                return preview
            }
            guard AX.sheets(node).isEmpty else { return nil }
        }
        let candidate = inspectChooser(node, pid: pid, tracking: previous)
        guard AX.authorized(pid) else { return nil }
        return AX.accessDenied ? preview : candidate
    }

    private static func canInspect(_ window: AXNode, pid: pid_t, preview: inout DialogTarget?) -> Bool {
        preview = nil
        // A folder chooser also uses open-panel. Require an explicit file action.
        let identifier = AX.text(window, "AXIdentifier").lowercased()
        if identifier == "save-panel" { return false }
        if DialogSignals.nativeOpenIDs.contains(identifier) {
            let role = AX.text(window, "AXRole")
            let label = DialogSignals.normalized(AX.text(window, role == "AXSheet" ? "AXDescription" : "AXTitle"))
            if DialogSignals.exclusions.contains(where: label.contains) { return false }
            if (role == "AXSheet" || role == "AXWindow"), DialogSignals.openActions.contains(label),
                let frame = AX.bounds(window), frame.width >= 320, frame.height >= 200 {
                preview = DialogTarget(pid: pid, dialog: window, action: nil, frame: frame, buttonFrame: nil)
            }
        }
        return !AX.accessDenied
    }

    private static func inspectChooser(_ node: AXNode, pid: pid_t, tracking previous: DialogTarget?) -> DialogTarget? {
        if let previous, pid == previous.pid, AX.same(node, previous.dialog),
            let action = previous.action, let frame = AX.bounds(node), let button = AX.bounds(action)
        {
            return DialogTarget(
                pid: pid, dialog: node, action: previous.action, frame: frame, buttonFrame: button)
        }
        return inspect(node, pid: pid)
    }

    static func inspect(_ node: AXNode, pid: pid_t) -> DialogTarget? {
        let role = AX.text(node, "AXRole")
        let subrole = AX.text(node, "AXSubrole")
        let identifier = AX.text(node, "AXIdentifier")
        guard
            role == "AXSheet" || role == "AXDialog"
                || (role == "AXWindow"
                    && (subrole == "AXDialog" || subrole == "AXSystemDialog"
                        || identifier.lowercased().contains("open") || AX.flag(node, "AXModal")))
        else { AX.trace(pid, "probe-not-file-dialog-role"); return nil }
        guard let frame = AX.bounds(node), frame.width >= 320, frame.height >= 200 else { AX.trace(pid, "probe-no-dialog-bounds"); return nil }
        let nativeOpen = DialogSignals.nativeOpenIDs.contains(identifier.lowercased())
        var action = AX.element(node, "AXDefaultButton")
        var cancel = AX.element(node, "AXCancelButton")
        var hasFileView = false
        var hasSaveField = false
        for (item, itemRole) in AX.controls(node) {
            switch itemRole {
            case "AXOutline", "AXTable", "AXBrowser", "AXList", "AXGrid":
                hasFileView = true
            case "AXButton":
                let tag = AX.text(item, "AXIdentifier").lowercased()
                if tag == "open-button" || (nativeOpen && tag == "okbutton") || AX.text(item, "AXSubrole") == "AXDefaultButton" { action = item }
                if tag == "cancel-button" || (nativeOpen && tag == "cancelbutton")
                    || [
                        "cancel", "取消", "キャンセル", "abbrechen", "annuler", "annulla",
                        "cancelar", "취소",
                    ].contains(AX.text(item, "AXTitle").lowercased())
                {
                    cancel = item
                }
            case "AXTextField", "AXComboBox":
                let tag = AX.text(item, "AXIdentifier").lowercased()
                if tag.contains("save") || tag == "name-field" || tag == "filename" { hasSaveField = true }
            default: break
            }
        }
        guard let action, !AX.same(action, cancel) else { AX.trace(pid, "probe-no-open-action"); return nil }
        var title = AX.text(node, "AXTitle")
        if role == "AXSheet" { title += " " + AX.text(node, "AXDescription") }
        let signals = DialogSignals(
            role: role, subrole: subrole, identifier: identifier,
            title: title, action: AX.text(action, "AXTitle"),
            actionID: AX.text(action, "AXIdentifier"), hasCancel: cancel != nil,
            hasFileView: hasFileView, hasSaveField: hasSaveField)
        guard signals.isOpen else { AX.trace(pid, "probe-rejected-signals"); return nil }
        AX.trace(pid, "probe-matched-open-panel")
        return DialogTarget(
            pid: pid, dialog: node, action: action, frame: frame, buttonFrame: AX.bounds(action))
    }
}
