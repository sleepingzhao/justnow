import Foundation

enum DialogFocus {
    case verified, pending, changed
}

/// The platform driver must verify the same foreground dialog immediately
/// before every write. A cancellation can arrive during an AX call.
protocol DialogDriver {
    var active: Bool { get }
    var focus: DialogFocus { get }
    func showLocation() -> Bool
    func findLocationField() -> Bool
    func fillAndVerify(_ path: String) -> Bool
    func acceptLocation(_ path: String) -> Bool
    func selectedFiles() -> [URL]?
    func pressOpen(ifStillSelected file: URL) -> Bool
}

extension DialogDriver {
    var focus: DialogFocus { active ? .verified : .changed }
}

enum SelectionOutcome: Equatable {
    case changed, unavailable, cannotLocate, cannotFill, filled, review, opened

    var message: String {
        switch self {
        case .changed: return "目标窗口已变更，操作已停止"
        case .unavailable: return "文件已移动、不可用或路径不受支持"
        case .cannotLocate: return "无法定位路径栏，可将文件拖到原生窗口"
        case .cannotFill: return "无法核对路径，请检查原生窗口或拖入文件"
        case .filled: return "请核对路径，按回车并在原生窗口确认"
        case .review: return "请在原生窗口核对所选文件并确认"
        case .opened: return "已选择文件"
        }
    }
}

enum Selection {
    static func singleMatch(_ files: [URL]?, _ file: URL) -> Bool {
        guard let files, files.count == 1 else { return false }
        return SelectionPolicy.exactFile(files[0], matches: file)
    }

    static func usable(_ file: URL) -> Bool {
        guard file.isFileURL, !file.hasDirectoryPath, SelectionPolicy.allowedPath(file.path),
            let type = try? FileManager.default.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType
        else { return false }
        return type == .typeRegular
    }

    /// Runs on the serial AX worker. Manual mode never synthesizes Return, Go
    /// or Open. Some hosts can close a chooser as soon as Go is accepted.
    static func run(
        _ driver: DialogDriver, file: URL, automatic: Bool,
        wait: () -> Void = { Thread.sleep(forTimeInterval: 0.055) }
    ) -> SelectionOutcome {
        guard usable(file) else { return .unavailable }
        // A missing AXFocusedWindow can be a single frame in the transition
        // between a host and a sheet. Only repeat reads. Never replay a key,
        // a write, Go or Open, and never wait through a different target.
        func verified() -> Bool {
            for attempt in 0...5 {
                switch driver.focus {
                case .verified: return true
                case .changed: return false
                case .pending:
                    if attempt < 5 { wait() }
                }
            }
            return false
        }
        guard verified() else { return .changed }
        guard driver.showLocation() else { return .cannotLocate }
        for _ in 0..<26 {
            wait()
            guard verified() else { return .changed }
            guard driver.findLocationField() else { continue }
            guard driver.active, driver.fillAndVerify(file.path) else { return .cannotFill }
            guard automatic else { return .filled }
            guard driver.active, usable(file), driver.acceptLocation(file.path) else { return .review }
            for _ in 0..<24 {
                wait()
                guard verified() else { return .changed }
                guard singleMatch(driver.selectedFiles(), file) else { continue }
                guard driver.active, usable(file), driver.pressOpen(ifStillSelected: file) else {
                    return .review
                }
                return .opened
            }
            return .review
        }
        return .cannotLocate
    }
}
