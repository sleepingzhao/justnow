import ServiceManagement
import SwiftUI

@MainActor
struct SettingsView: View {
    enum Page { case files, history }
    static let size = CGSize(width: 490, height: 498)
    @ObservedObject var app: AppController

    var body: some View {
        VStack(spacing: 0) {
            Picker("设置", selection: $app.settingsPage) {
                Text("文件选取").tag(Page.files)
                Text("剪贴板历史").tag(Page.history)
            }
            .labelsHidden().pickerStyle(.segmented).padding(.top, 14)

            Form {
                switch app.settingsPage {
                case .files:
                    folders
                    options
                case .history:
                    HistoryPreferences(history: app.history, app: app)
                }
            }
            .formStyle(.grouped)
            .toggleStyle(.switch)
            .id(app.settingsPage)

            Divider()
            HStack(spacing: 10) {
                if !app.settingsNotice.isEmpty {
                    Text(app.settingsNotice).lineLimit(2).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if app.settingsPage == .files { Button("试选文件…", action: app.showDemo) }
                Button("完成") { app.settings?.close() }.keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20).frame(height: 54)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var folders: some View {
        Section {
            HStack {
                Text("来源文件夹")
                Spacer()
                Button("添加文件夹…") { app.chooseFolders() }
            }
            if app.folders.isEmpty {
                Text("还没有来源文件夹，仍可选取剪贴板图片。").foregroundStyle(.secondary)
            } else {
                ForEach(app.folders) { folder in
                    HStack(spacing: 9) {
                        Image(systemName: "folder.fill").foregroundStyle(Color.accentColor)
                        Text(verbatim: folder.name).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 6)
                        if app.unavailable.contains(folder.id) {
                            Button("不可用，重新选择…") { app.chooseFolders(replacing: folder.id) }
                                .controlSize(.small)
                        }
                        removeButton("移除来源，不删除文件") { app.removeFolder(folder.id) }
                    }
                }
            }
        } footer: {
            Text("显示最近修改的 10 个文件，不含子文件夹。按住 ⌘ 可多选。")
        }
    }

    private var options: some View {
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("自动跟随文件窗口")
                    if app.paused || !app.trusted {
                        Text(app.paused ? "已暂停" : "需要授权").font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("管理权限…") { app.showingPermissions = true }
                    .popover(isPresented: $app.showingPermissions, arrowEdge: .bottom) { permissionDetails }
            }
            Toggle(isOn: Binding(get: { !app.automatic }, set: { manual in
                if manual == app.automatic { app.toggleMode() }
            })) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("只填入路径，手动确认")
                    Text(app.automatic ? "自动打开时，目标应用可能立即上传文件。" : "选中文件后，由你确认打开。")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if app.login == .requiresApproval {
                LabeledContent("登录时启动") { Button("批准登录项…", action: app.openLoginSettings) }
            } else {
                Toggle("登录时启动", isOn: Binding(
                    get: { app.login == .enabled }, set: { _ in app.toggleLogin() }))
            }
        }
    }

    private var permissionDetails: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(app.trusted
                ? (app.allApplicationsTrusted ? "已允许所有应用" : "已允许指定应用")
                : "允许 JustNow 跟随文件窗口和粘贴")
                .font(.headline)
            Text(AX.scopedOS
                ? "自动跟随和直接粘贴需要目标应用的控制权限。点「选择应用…」添加，或在系统设置的「系统与 App 保护覆盖」中管理。"
                : "在「隐私与安全性」的「辅助功能」中允许 JustNow。")
                .font(.callout).foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("系统设置…") {
                    app.showingPermissions = false
                    app.openPrivacy()
                }
                Spacer()
                if AX.scopedOS || !app.trusted {
                    Button(AX.scopedOS ? "选择应用…" : "请求权限") {
                        app.showingPermissions = false
                        DispatchQueue.main.async { app.requestAccess() }
                    }
                }
            }
        }
        .lineLimit(nil)
        .padding(16).frame(width: 310)
    }
}

private func removeButton(_ name: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Image(systemName: "minus.circle").foregroundStyle(.secondary).padding(3)
    }.buttonStyle(.plain).help(name).accessibilityLabel(name)
}

@MainActor
private struct HistoryPreferences: View {
    @ObservedObject var history: History
    let app: AppController

    var body: some View {
        Section {
            Toggle("记录新复制的文本、图片和文件", isOn: Binding(
                get: { history.enabled }, set: { app.enableHistory($0) }))
        } footer: {
            Text("开启后会在后台读取剪贴板，可能包含敏感信息。最多 50 条，仅保存在本机内存中。退出或关闭记录会清空历史和收藏。")
                .fixedSize(horizontal: false, vertical: true)
        }

        Section {
            LabeledContent("打开历史记录") {
                HStack(spacing: 6) {
                    Text("⌃ Control  +  ⌥ Option  +").foregroundStyle(.secondary)
                    Picker("快捷键字母", selection: Binding(
                        get: { history.letter }, set: { app.configureHistoryKey($0) })) {
                        ForEach(HistoryShortcut.letters, id: \.self) { Text($0) }
                    }.labelsHidden().frame(width: 60)
                }
            }
            if !history.hotKeyError.isEmpty { Text(history.hotKeyError).foregroundStyle(.orange) }
            if !history.status.isEmpty { Text(history.status).foregroundStyle(.orange) }
        } footer: {
            Text("单击或回车粘贴到原应用。未获控制权限或焦点改变时，只复制。")
        }.disabled(!history.enabled)

        Section {
            HStack {
                Text("排除的应用")
                Spacer()
                Button("添加应用…", action: addExclusions)
            }
            ForEach(history.excluded.sorted(), id: \.self) { bundle in
                HStack {
                    Text(verbatim: bundle).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    removeButton("取消排除") { history.exclude(bundle, false) }
                }
            }
        }.disabled(!history.enabled)

        if history.enabled {
            HStack {
                Button(history.paused ? "继续记录" : "暂停记录", action: app.pauseHistory)
                Spacer()
                Button("清空历史和收藏", action: app.clearHistory).disabled(history.entries.isEmpty)
            }
        }
    }

    private func addExclusions() {
        guard let settings = app.settings else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        panel.beginSheetModal(for: settings) { response in
            guard response == .OK else { return }
            for url in panel.urls {
                if let id = Bundle(url: url)?.bundleIdentifier { history.exclude(id, true) }
            }
        }
    }
}
