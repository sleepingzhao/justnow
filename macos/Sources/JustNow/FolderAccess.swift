import AppKit
import Foundation

/// JustNow runs outside App Sandbox for system-wide accessibility. Store only
/// folders the user explicitly picked. Never substitute a default on failure.
struct FolderGrant: Identifiable, Codable, Equatable {
    let id: UUID
    let name: String
    let bookmark: Data

    private static let defaultsKey = "sourceFolderBookmarks.v1"

    init(url: URL, id: UUID = UUID()) throws {
        self.id = id
        name = url.lastPathComponent
        bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    func resolve() -> URL? {
        var stale = false
        guard
            let url = try? URL(
                resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                relativeTo: nil, bookmarkDataIsStale: &stale),
            url.isFileURL, !stale
        else { return nil }
        return url
    }

    static func read() -> [FolderGrant] {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
            let grants = try? PropertyListDecoder().decode([FolderGrant].self, from: data)
        else { return [] }
        return grants
    }

    static func persist(_ grants: [FolderGrant]) throws {
        let data = try PropertyListEncoder().encode(grants)
        UserDefaults.standard.set(data, forKey: defaultsKey)
    }

    static func scan(_ grants: [FolderGrant]) -> (files: [RecentFile], unavailable: Set<UUID>) {
        var unavailable = Set<UUID>()
        var opened: [URL] = []
        var sources: [SourceFolder] = []
        var ids: [URL: UUID] = [:]
        defer { for url in opened { url.stopAccessingSecurityScopedResource() } }
        for grant in grants {
            guard let url = grant.resolve() else {
                unavailable.insert(grant.id)
                continue
            }
            if ids[url] != nil { continue }
            if url.startAccessingSecurityScopedResource() { opened.append(url) }
            ids[url] = grant.id
            let name = FileManager.default.displayName(atPath: url.path)
            sources.append(SourceFolder(url: url, label: name))
        }
        let result = Core.scan(sources)
        unavailable.formUnion(result.failures.compactMap { ids[$0] })
        return (result.files, unavailable)
    }

    @MainActor
    static func pick(attachedTo window: NSWindow, replacing: UUID?, onPick: @escaping ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.title = "添加最近文件来源"
        panel.prompt = replacing == nil ? "添加文件夹" : "重新选择"
        panel.message =
            replacing == nil
            ? "按住 ⌘ 可同时选中「下载」「桌面」「文稿」或其他文件夹。只列出第一层文件。"
            : "请选择要重新授权的文件夹。"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = replacing == nil
        panel.resolvesAliases = true
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        panel.beginSheetModal(for: window) { response in
            if response == .OK { onPick(panel.urls) }
        }
    }
}
