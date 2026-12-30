import AppKit
import ApplicationServices
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

@main
@MainActor
enum JustNow {
    static func main() {
        if CommandLine.arguments.dropFirst().elementsEqual(["--check-accessibility"]) {
            // Bare AX query: never request authorization, activate an app or inspect another process.
            print(AX.allApplicationsTrusted ? "accessibility: all applications granted" :
                (AX.trusted ? "accessibility: selected applications granted" : "accessibility: not granted"))
            return
        }
        if CommandLine.arguments.dropFirst().elementsEqual(["--check-paste-target"]) {
            print("paste target: " + PasteTarget.diagnostic())
            return
        }
        let app = NSApplication.shared
        if CommandLine.arguments.dropFirst().elementsEqual(["--self-test"]) {
            // No foreground activation, AX requests, pasteboard, user preferences or login items.
            app.setActivationPolicy(.prohibited)
            do { try PackageSmoke.run() } catch {
                fputs("JustNow: package self-test failed: \(error)\n", stderr)
                exit(1)
            }
            return
        }
        app.setActivationPolicy(.accessory)
        let delegate = AppController()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

/// A user can change the foreground app, revoke a permission, or pause
/// JustNow while the serial AX worker is waiting for a remote sheet.
final class OperationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    var cancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }
    func cancel() {
        lock.lock()
        stopped = true
        lock.unlock()
    }
}

@MainActor
final class AppController: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate, ObservableObject {
    @Published var folders: [FolderGrant]
    @Published var unavailable = Set<UUID>()
    @Published var files: [RecentFile] = []
    @Published var preparedImage: URL?
    @Published var notice = ""
    @Published var settingsNotice = ""
    @Published var showingPermissions = false
    @Published var settingsPage = SettingsView.Page.files
    @Published var scanning = false
    @Published var busy = false
    @Published var trusted = false
    @Published var allApplicationsTrusted = false
    @Published var paused = false
    @Published var automatic: Bool
    @Published var folded = false
    @Published var standalone = false
    @Published var selectionArea = PanelGeometry.SelectionArea.outside
    @Published var listChoices: [PanelGeometry.SelectionArea] = []
    @Published private(set) var iconHint: NativeFileSource?
    private var dismissIconHint: Task<Void, Never>?
    private(set) var preferredArea: PanelGeometry.SelectionArea
    private let layoutDefaults: UserDefaults?
    var canMoveList: Bool { listChoices.count > 1 }
    var usesHandoff: Bool { selectionArea == .icons || selectionArea == .rows }
    var handoff: FileHandoff?
    @Published var login: SMAppService.Status
    let history: History
    let historyShortcut = HistoryShortcut()
    var historyWindow: HistoryPanel?
    var historyFocus: Task<Void, Never>?
    init(isolated: Bool = false) {
        history = History(isolated: isolated)
        layoutDefaults = isolated ? nil : .standard
        preferredArea = layoutDefaults?.string(forKey: "dropListPosition") == PanelGeometry.SelectionArea.rows.rawValue
            ? .rows : .icons
        folders = isolated ? [] : FolderGrant.read()
        // Match Windows: a fresh install starts in direct selection mode.
        // Preserve any explicit choice; isolated self-tests never submit.
        automatic = !isolated && (UserDefaults.standard.object(forKey: "automaticSelection") == nil
                                 || UserDefaults.standard.bool(forKey: "automaticSelection"))
        login = isolated ? .notRegistered : SMAppService.mainApp.status
        super.init()
    }

    func switchListPosition(to area: PanelGeometry.SelectionArea) {
        guard canMoveList, listChoices.contains(area), !busy, !folded, !standalone else { return }
        clearIconHint()
        preferredArea = area
        layoutDefaults?.set(area.rawValue, forKey: "dropListPosition")
        notice = ""
        positionPanel()
    }

    // Keep feedback on the clicked row, even if the list is reordered.
    func showIconHint(for source: NativeFileSource) {
        guard selectionArea == .icons, !busy, !folded, !standalone else { return }
        dismissIconHint?.cancel()
        iconHint = source
        dismissIconHint = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard !Task.isCancelled else { return }
            self?.iconHint = nil
        }
    }

    func clearIconHint() {
        dismissIconHint?.cancel()
        dismissIconHint = nil
        if iconHint != nil { iconHint = nil }
    }

    let axWorker = DispatchQueue(label: "app.justnow.accessibility", qos: .userInitiated)
    let fileWorker = DispatchQueue(label: "app.justnow.library", qos: .utility)
    let clipboardImages = ClipboardImageStore()
    var settings: NSWindow?
    var panel: CompanionPanel?
    var demo: NSOpenPanel?
    var target: DialogTarget?
    var lastFolded: [DialogTarget] = []
    var operation: OperationToken?
    var scanningID: UUID?
    var probeID: UUID?
    var nextScan = Date.distantPast
    var nextProbe = Date.distantPast
    var fullProbeAfter = Date.distantPast
    var nextPermissionCheck = Date.distantPast
    private var statusItem: NSStatusItem?
    private var timer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenu()
        if history.enabled { configureHistoryKey(history.letter); history.poll() }
        clipboardImages.startCleanup()
        let center = NSWorkspace.shared.notificationCenter
        for event in [
            NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification,
            NSWorkspace.didWakeNotification,
        ] {
            center.addObserver(self, selector: #selector(frontChanged(_:)), name: event, object: nil)
        }
        let timer = Timer(
            timeInterval: 0.20, target: self, selector: #selector(onTimer(_:)), userInfo: nil, repeats: true)
        timer.tolerance = 0.04
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        if !UserDefaults.standard.bool(forKey: "hasLaunched") {
            UserDefaults.standard.set(true, forKey: "hasLaunched")
            showSettings()
        }
        tick()
    }

    func applicationWillTerminate(_ notification: Notification) {
        cancelHistoryFocus()
        historyShortcut.stop()
        historyWindow?.dismiss()
        timer?.invalidate()
        operation?.cancel()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return true
    }

    private func installMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let icon = NSImage(systemSymbolName: "arrow.up.right.square.fill", accessibilityDescription: "JustNow")
        icon?.isTemplate = true
        item.button?.image = icon
        if icon == nil { item.button?.title = "↗" }
        item.button?.toolTip = "JustNow · 最近文件"
        let menu = NSMenu()
        menu.delegate = self
        menuNeedsUpdate(menu)
        item.menu = menu
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        updatePermissions()
        func add(_ name: String, _ action: Selector, key: String = "", checked: Bool = false) {
            let item = NSMenuItem(title: name, action: action, keyEquivalent: key)
            item.target = self
            item.state = checked ? .on : .off
            menu.addItem(item)
        }
        add(standalone ? "关闭最近文件" : "显示最近文件", #selector(showRecent))
        if history.enabled {
            add("剪贴板历史   " + history.shortcut, #selector(showHistory))
            add(history.paused ? "继续记录剪贴板" : "暂停记录剪贴板", #selector(pauseHistory))
            add("清空历史和收藏", #selector(clearHistory))
        }
        add("试选文件…", #selector(showDemo))
        add("设置与权限…", #selector(showSettings), key: ",")
        menu.addItem(.separator())
        add("只填入路径，手动确认", #selector(toggleMode), checked: !automatic)
        add(paused ? "恢复自动跟随" : "暂停自动跟随", #selector(togglePause))
        add("登录时启动", #selector(toggleLogin), checked: login == .enabled)
        if login == .requiresApproval { add("在系统设置中批准…", #selector(openLoginSettings)) }
        menu.addItem(.separator())
        add("退出 JustNow", #selector(quit), key: "q")
    }

    @objc func quit() { NSApp.terminate(nil) }

    @objc func toggleMode() {
        cancelSelection()
        automatic.toggle()
        UserDefaults.standard.set(automatic, forKey: "automaticSelection")
        notice = ""
    }

    @objc func togglePause() {
        paused.toggle()
        if !standalone { detach() }
        nextProbe = .distantPast
        tick()
    }

    func updatePermissions() {
        let permission = AX.trusted
        let all = AX.allApplicationsTrusted
        if allApplicationsTrusted != all { allApplicationsTrusted = all }
        if trusted != permission {
            trusted = permission
            if permission { settingsNotice = "" }
            if !permission && !standalone && demo == nil { detach() }
            nextProbe = .distantPast
        }
        let status = SMAppService.mainApp.status
        if status != login { login = status }
        nextPermissionCheck = Date().addingTimeInterval(settings?.isVisible == true ? 1 : 5)
    }

    func requestAccess() {
        if AX.scopedOS {
            guard let settings else { return }
            let picker = NSOpenPanel()
            picker.title = "选择允许 JustNow 跟随窗口和粘贴的应用"
            picker.prompt = "请求此 App 的权限"
            picker.canChooseDirectories = false
            picker.canChooseFiles = true
            picker.treatsFilePackagesAsDirectories = false
            picker.allowsMultipleSelection = false
            picker.allowedContentTypes = [.applicationBundle]
            picker.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
            picker.beginSheetModal(for: settings) { [weak self] response in
                guard let self, response == .OK,
                    let url = picker.url, let id = Bundle(url: url)?.bundleIdentifier,
                    id != Bundle.main.bundleIdentifier
                else { return }
                let allowed = AX.requestAccess(forBundle: id)
                self.settingsNotice = allowed ? "所选 App 已允许" : "请在系统提示中确认所选 App 的授权"
                self.nextPermissionCheck = .distantPast
                self.nextProbe = .distantPast
            }
            return
        }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        if !AXIsProcessTrustedWithOptions(options as CFDictionary) {
            settingsNotice = "请在「隐私与安全性 → 辅助功能」中开启 JustNow。"
        }
        nextPermissionCheck = .distantPast
    }

    func openPrivacy() {
        if let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        {
            NSWorkspace.shared.open(url)
        }
    }

    @objc func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            switch service.status {
            case .enabled: try service.unregister()
            case .requiresApproval: break
            default: try service.register()
            }
            if service.status == .requiresApproval { openLoginSettings() }
        } catch {
            let alert = NSAlert()
            alert.messageText = "无法更改登录项"
            alert.informativeText = "请先把 JustNow.app 放入「应用程序」并重新启动。\n" + error.localizedDescription
            alert.addButton(withTitle: "好")
            alert.runModal()
        }
        login = service.status
    }

    @objc func openLoginSettings() { SMAppService.openSystemSettingsLoginItems() }

    /// Only this explicit, local trial is eligible. Directory and permission
    /// pickers in Settings must never become handoff destinations.
    @objc func showDemo() {
        NSApp.activate(ignoringOtherApps: true)
        if let demo {
            demo.makeKeyAndOrderFront(nil)
            return
        }
        guard settings?.attachedSheet == nil else { return }
        settings?.close()
        detach()
        let chooser = NSOpenPanel()
        chooser.title = "JustNow · 试选文件"
        chooser.prompt = "打开"
        chooser.message = "仅显示选中的文件路径，不会上传。"
        chooser.canChooseFiles = true
        chooser.canChooseDirectories = false
        chooser.allowsMultipleSelection = false
        chooser.canCreateDirectories = false
        chooser.directoryURL = folders.first?.resolve()
        demo = chooser
        nextScan = .distantPast
        chooser.begin { [weak self, weak chooser] response in
            guard let self, let chooser, self.demo === chooser else { return }
            self.demo = nil
            self.detach()
            guard response == .OK, let url = chooser.url else { return }
            let result = NSAlert()
            result.messageText = "已选中文件"
            result.informativeText = url.path
            result.addButton(withTitle: "好")
            result.runModal()
        }
    }

    func dismissDemo() {
        let chooser = demo
        demo = nil
        chooser?.cancel(nil)
    }

    @objc func showSettings() {
        cancelHistoryFocus()
        dismissDemo()
        detach()
        updatePermissions()
        if settings == nil {
            let rect = NSRect(origin: .zero, size: SettingsView.size)
            let window = NSWindow(
                contentRect: rect, styleMask: [.titled, .closable, .miniaturizable],
                backing: .buffered, defer: false)
            window.title = "JustNow 设置"
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.contentView = NSHostingView(rootView: SettingsView(app: self))
            window.center()
            settings = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settings?.makeKeyAndOrderFront(nil)
        if !folders.isEmpty { refresh() }
    }

    func windowWillClose(_ notification: Notification) {
        showingPermissions = false
        nextProbe = .distantPast
        settingsNotice = ""
    }

    func chooseFolders(replacing: UUID? = nil) {
        guard let settings else { return }
        FolderGrant.pick(attachedTo: settings, replacing: replacing) { [weak self] urls in
            guard let self else { return }
            do {
                var revised = self.folders
                for url in urls where url.isFileURL {
                    let grant = try FolderGrant(url: url, id: replacing ?? UUID())
                    revised.removeAll {
                        $0.id == replacing || $0.resolve()?.standardizedFileURL == url.standardizedFileURL
                    }
                    revised.append(grant)
                }
                try self.saveFolders(revised)
            } catch {
                self.settingsNotice = "无法保存所选目录，请重新选择。"
            }
        }
    }

    func removeFolder(_ id: UUID) {
        do { try saveFolders(folders.filter { $0.id != id }) } catch { settingsNotice = "无法更新目录设置。" }
    }

    private func saveFolders(_ revised: [FolderGrant]) throws {
        try FolderGrant.persist(revised)
        cancelSelection()
        folders = revised
        unavailable = []
        files = []
        scanningID = nil
        settingsNotice = ""
        refresh()
    }
}
