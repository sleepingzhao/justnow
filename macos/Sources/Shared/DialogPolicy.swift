import Foundation

/// Only match file choosers. An unrelated sheet called "Open" must not qualify.
struct DialogSignals {
    var role: String
    var subrole: String
    var identifier: String
    var title: String
    var action: String
    var actionID: String
    var hasCancel: Bool
    var hasFileView: Bool
    var hasSaveField: Bool

    static func normalized(_ value: String) -> String {
        value.lowercased().trimmingCharacters(
            in: .whitespacesAndNewlines
                .union(CharacterSet(charactersIn: ".…:：")))
    }

    static let nativeOpenIDs: Set<String> = ["open-panel", "openpanel", "nsopenpanel", "com.apple.appkit.openpanel"]

    static let openActions: Set<String> = [
        "open", "open file", "open files", "upload", "upload file", "upload files",
        "select file", "select files", "choose file", "choose files",
        "choose file to upload", "choose files to upload", "select files to upload",
        "打开", "打开文件", "開啟", "上传", "上传文件", "上傳", "选择文件", "选择多个文件",
        "选取文件", "选择要上传的文件", "选取要上传的文件", "選取檔案",
        "選擇檔案", "開く", "ouvrir", "öffnen", "abrir", "apri", "열기",
    ]

    static let exclusions = [
        "save", "export", "保存", "存储", "另存", "儲存", "导出", "輸出", "选择文件夹",
        "选择目录", "選擇檔案夾", "select folder", "choose folder", "select directory",
        "choose directory", "open folder", "new folder", "打开文件夹", "移到", "删除", "delete", "replace", "overwrite",
    ]

    var isOpen: Bool {
        guard role == "AXSheet" || role == "AXWindow" || role == "AXDialog" else { return false }
        let name = Self.normalized(action)
        let tag = identifier.lowercased()
        let actionTag = actionID.lowercased()
        let hints = [tag, title.lowercased(), name, actionTag].joined(separator: " ")
        if hasSaveField || Self.exclusions.contains(where: { hints.contains($0) }) { return false }
        let hasOpenID = DialogSignals.nativeOpenIDs.contains(tag)
        let openButton = Self.openActions.contains(name) || (name.isEmpty && actionTag == "open-button")
        guard hasCancel, openButton else { return false }
        return hasOpenID
            || (hasFileView
                && (role == "AXSheet" || role == "AXDialog"
                    || subrole == "AXDialog" || subrole == "AXSystemDialog" || actionTag == "open-button"))
    }
}

enum SelectionPolicy {
    static func allowedPath(_ path: String) -> Bool {
        path.hasPrefix("/") && path != "/"
            && !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    /// Never confirm based on a basename. Multiple sources may contain the same name.
    static func exactFile(_ selected: URL?, matches expected: URL) -> Bool {
        guard let selected, selected.isFileURL, expected.isFileURL,
            (selected.host ?? "").isEmpty || selected.host == "localhost",
            (expected.host ?? "").isEmpty || expected.host == "localhost",
            allowedPath(expected.path), !selected.hasDirectoryPath
        else { return false }
        return selected.standardizedFileURL.path == expected.standardizedFileURL.path
    }
}
