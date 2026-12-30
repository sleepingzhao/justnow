import ServiceManagement
import SwiftUI

@MainActor
struct SettingsView: View {
    static let size = CGSize(width: 512, height: 462)
    @ObservedObject var app: AppController

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                BrandMark(size: 56)
                VStack(alignment: .leading, spacing: 4) {
                    Text("JustNow").font(.system(size: 23, weight: .bold, design: .rounded))
                    Text("打开文件时，自动显示最近使用的文件。")
                        .font(.callout).foregroundColor(.secondary)
                }
                Spacer()
            }
            folders
            Divider()
            followRow
            Divider()
            HStack {
                Toggle(
                    "只填入路径，手动确认",
                    isOn: Binding(
                        get: { !app.automatic },
                        set: { value in
                            if value == app.automatic { app.toggleMode() }
                        }))
                Spacer()
                if app.login == .requiresApproval {
                    Button("批准登录项…", action: app.openLoginSettings)
                } else {
                    Toggle(
                        "登录时启动", isOn: Binding(get: { app.login == .enabled }, set: { _ in app.toggleLogin() }))
                }
            }
            Text(app.automatic ? "自动打开时，目标应用可能立即上传文件。" : "选中后由你确认打开。")
                .font(.callout).foregroundColor(app.automatic ? .orange : .secondary).fixedSize(
                    horizontal: false, vertical: true)
            Spacer(minLength: 0)
            HStack {
                if !app.settingsNotice.isEmpty {
                    Text(app.settingsNotice).lineLimit(2).font(.caption).foregroundColor(.orange)
                }
                Spacer(minLength: 6)
                Button("试选文件…", action: app.showDemo)
                Button("完成") { app.settings?.close() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(22).frame(width: Self.size.width, height: Self.size.height).tint(justNowTint)
    }

    private var folders: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("来源文件夹", systemImage: "folder").font(.headline)
                Spacer()
                Button {
                    app.chooseFolders()
                } label: {
                    Label("添加文件夹…", systemImage: "plus")
                }
            }
            Text("显示最近修改的 10 个文件，不含子文件夹。按住 ⌘ 可多选目录。")
                .font(.callout).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            Group {
                if app.folders.isEmpty {
                    Text("尚未选择目录，也可以只用剪贴板图片")
                        .font(.callout).foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(spacing: 0) {
                            ForEach(app.folders) { folder in
                                HStack(spacing: 8) {
                                    Image(systemName: "folder.fill").foregroundColor(justNowTint)
                                    Text(verbatim: folder.name).lineLimit(1).truncationMode(.middle)
                                    Spacer(minLength: 6)
                                    if app.unavailable.contains(folder.id) {
                                        Button("不可用，重新选择…") { app.chooseFolders(replacing: folder.id) }
                                            .font(.caption).controlSize(.small)
                                    }
                                    Button {
                                        app.removeFolder(folder.id)
                                    } label: {
                                        Image(systemName: "minus.circle").foregroundColor(.secondary).padding(3)
                                    }.buttonStyle(.plain).help("移除来源，不删除文件")
                                }.frame(height: 32).padding(.horizontal, 12)
                            }
                        }.padding(.vertical, 4)
                    }
                }
            }.frame(height: 106).background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.primary.opacity(0.1)))
        }
    }

    private var followRow: some View {
        HStack(spacing: 8) {
            Label("自动跟随", systemImage: "macwindow").font(.headline)
            if app.paused || !app.trusted {
                Text(app.paused ? "已暂停" : "未授权").font(.callout).foregroundColor(.secondary)
            }
            Spacer()
            Button("管理权限…") { app.showingPermissions = true }
                .popover(isPresented: $app.showingPermissions, arrowEdge: .bottom) {
                    permissionDetails
                }
        }
        .lineLimit(1)
    }

    private var permissionDetails: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(app.trusted
                ? (app.allApplicationsTrusted ? "已允许所有应用" : "已允许指定应用")
                : "允许 JustNow 跟随文件窗口")
                .font(.headline)
            Text(AX.scopedOS
                ? "只在已授权应用的原生打开框中自动弹出。点「选择应用…」添加，或在系统设置的「系统与 App 保护覆盖」中管理。"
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
