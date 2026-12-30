import SwiftUI

let justNowTint = Color(red: 0.02, green: 0.56, blue: 0.49)

struct BrandMark: View {
    let size: CGFloat
    var body: some View {
        Image(nsImage: NSApplication.shared.applicationIconImage)
            .resizable().frame(width: size, height: size)
    }
}

struct FileBadge: View {
    let url: URL
    var tint: Color {
        switch url.pathExtension.lowercased() {
        case "pdf", "ppt", "pptx", "key": return .red
        case "png", "jpg", "jpeg", "webp", "gif", "heic", "tiff", "svg": return .purple
        case "xls", "xlsx", "csv", "numbers": return justNowTint
        case "zip", "rar", "tar", "gz", "7z", "dmg": return .orange
        default: return .blue
        }
    }
    var body: some View {
        let ext = url.pathExtension.uppercased()
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tint.opacity(0.12))
            if ext.isEmpty || ext.count > 5 {
                Image(systemName: "doc").foregroundColor(tint)
            } else {
                Text(ext).lineLimit(1).minimumScaleFactor(0.7).font(.system(size: 10, weight: .bold))
                    .foregroundColor(tint).padding(.horizontal, 2)
            }
        }.frame(width: 37, height: 35)
    }
}

@MainActor
final class PanelHover: ObservableObject {
    @Published var hovered: String?
    @Published var overImage = false
    @Published var overMark = false
}

@MainActor
struct PanelView: View {
    @ObservedObject var app: AppController
    @ObservedObject var hover: PanelHover

    private var hint: String {
        if app.busy { return "正在处理，请稍候…" }
        if !app.notice.isEmpty { return app.notice }
        if let hovered = hover.hovered, app.files.contains(where: { $0.id == hovered }) { return hovered }
        if !app.unavailable.isEmpty { return "部分目录不可用，请在设置中重新选择" }
        if app.standalone { return "拖出文件使用，点击可在访达中显示" }
        if app.insetList { return "" }
        if app.target?.action == nil { return "放大文件窗口可点选，也可拖动文件" }
        return app.automatic ? "点击尝试打开，也可直接拖出文件" : "点击填入路径，在系统窗口中确认"
    }

    var body: some View {
        Group {
            if app.folded {
                Button(action: app.closeOrFold) {
                    HStack(spacing: 3) {
                        BrandMark(size: 24)
                        Text("JustNow").font(.system(size: 13, weight: .semibold))
                        Image(systemName: "chevron.up").font(.system(size: 9, weight: .bold))
                            .foregroundColor(.secondary)
                    }.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(justNowTint.opacity(hover.overMark ? 0.16 : 0))
                .onHover { hover.overMark = $0 }
                .help("重新展开最近文件")
            } else {
                VStack(spacing: 0) {
                    header
                    clipboard
                    sectionTitle
                    if app.files.isEmpty {
                        empty
                    } else {
                        ScrollView {
                            VStack(spacing: 0) {
                                ForEach(app.files) { file in row(file) }
                            }.padding(.horizontal, 9)
                        }
                    }
                    Divider().padding(.horizontal, 14)
                    HStack(spacing: 6) {
                        Text(hint).font(.system(size: 11)).lineLimit(1).truncationMode(.middle)
                            .foregroundColor(.secondary).help(hint)
                        Spacer(minLength: 0)
                        iconButton("gearshape", "设置与权限", app.showSettings)
                    }.padding(.leading, 16).padding(.trailing, 10).frame(height: 36)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.regularMaterial)
        .background(Color(nsColor: .windowBackgroundColor).opacity(0.94))
        .clipShape(RoundedRectangle(cornerRadius: app.folded ? 10 : 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: app.folded ? 10 : 15, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.13), lineWidth: 1)
        )
        .tint(justNowTint)
    }

    private func iconButton(_ symbol: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium)).foregroundColor(.secondary)
                .frame(width: 26, height: 26).contentShape(Rectangle())
        }.buttonStyle(.plain).help(name).accessibilityLabel(name)
    }

    private var header: some View {
        HStack(spacing: 5) {
            BrandMark(size: 33)
            Text("JustNow").font(.system(size: 16, weight: .semibold, design: .rounded))
            Spacer()
            if app.scanning {
                ProgressView().controlSize(.small).padding(.trailing, 6)
            } else {
                iconButton("arrow.clockwise", "刷新最近文件") {
                    app.notice = ""
                    app.refresh()
                }
            }
            iconButton("xmark", app.standalone ? "关闭" : "收起为 JustNow 按钮", app.closeOrFold)
        }.padding(.horizontal, 10).frame(height: 47)
    }

    private var clipboardHint: String {
        if app.insetList { return "单击选中图片，回车打开" }
        if app.preparedImage != nil { return "可拖动右侧图标使用这张图片" }
        if app.target?.action != nil { return "点击使用剪贴板中的图片" }
        return "点击生成 PNG，再拖出图片"
    }

    private var clipboard: some View {
        HStack(spacing: 7) {
            Button(action: app.chooseImage) {
                HStack(spacing: 10) {
                    Image(systemName: "doc.on.clipboard").font(.system(size: 18, weight: .medium))
                        .foregroundColor(justNowTint).frame(width: 33)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("剪贴板图片")
                            .font(.system(size: 13, weight: .semibold))
                        Text(clipboardHint)
                            .foregroundColor(.secondary).font(.system(size: 11)).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }.frame(height: 54).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(app.busy)
            if !app.insetList, let image = app.preparedImage {
                Image(systemName: "photo.fill").font(.system(size: 18)).foregroundColor(justNowTint)
                    .padding(6).overlay(NativeFileDragSurface(source: .file(image), enabled: !app.busy, app: app))
                    .help("拖出这张临时 PNG")
            }
        }
        .padding(.horizontal, 9)
        .background(justNowTint.opacity(hover.overImage ? 0.17 : 0.085))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            if app.insetList {
                NativeFileDragSurface(source: .clipboard, enabled: !app.busy, app: app)
            }
        }
        .onHover { hover.overImage = $0 }
        .padding(.horizontal, 13)
    }

    private var sectionTitle: some View {
        HStack {
            Text("最近文件").fontWeight(.medium)
            Spacer()
            if app.insetList {
                Text("单击选中 · 回车打开")
            } else if !app.files.isEmpty {
                Text("\(app.files.count) 项")
            }
        }.font(.system(size: 11)).foregroundColor(.secondary)
            .padding(.horizontal, 17).frame(height: 36)
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Image(systemName: "folder").font(.system(size: 23)).foregroundColor(.secondary)
            Text(app.scanning ? "正在读取…" : (app.folders.isEmpty ? "先选择要显示的文件夹" : "还没有可用的最近文件"))
                .font(.system(size: 13, weight: .medium))
            if !app.scanning {
                Button("管理来源文件夹", action: app.showSettings)
                    .controlSize(.small)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func row(_ file: RecentFile) -> some View {
        Button {
            app.chooseFile(file.url)
        } label: {
            HStack(spacing: 10) {
                FileBadge(url: file.url)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: file.name).font(.system(size: 13, weight: .medium))
                        .lineLimit(1).truncationMode(.middle)
                    HStack(spacing: 5) {
                        Text(verbatim: file.source).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        Text(verbatim: file.age).lineLimit(1).fixedSize()
                    }.font(.system(size: 11)).foregroundColor(.secondary)
                }
            }.padding(.horizontal, 8).frame(height: 48)
                .background(
                    RoundedRectangle(cornerRadius: 9).fill(justNowTint.opacity(hover.hovered == file.id ? 0.12 : 0))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(app.busy)
        .overlay(
            NativeFileDragSurface(
                source: .file(file.url), enabled: !app.busy, app: app,
                click: { app.chooseFile(file.url) },
                hover: { inside in
                    if inside { hover.hovered = file.id }
                    else if hover.hovered == file.id { hover.hovered = nil }
                }))
        .help(file.url.path)
    }
}
