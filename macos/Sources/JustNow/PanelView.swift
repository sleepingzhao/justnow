import SwiftUI
import UniformTypeIdentifiers

// Both borderless panels use the system backdrop, including the user's
// transparency and contrast preferences. Keep the background out of hit testing.
extension View {
    func floatingSurface(radius: CGFloat = 18) -> some View {
        modifier(PanelSurface(radius: radius))
    }
}

private struct PanelSurface: ViewModifier {
    let radius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var scale

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background {
                if opaque {
                    Color(nsColor: .windowBackgroundColor)
                } else {
                    Rectangle().fill(.regularMaterial)
                }
            }
            .clipShape(shape)
            .overlay {
                shape.strokeBorder(Color.primary.opacity(contrast == .increased ? 0.42 : 0.16),
                                   lineWidth: 1 / scale).allowsHitTesting(false)
            }
    }
}

struct BrandMark: View {
    let size: CGFloat
    var body: some View {
        Image(nsImage: NSApplication.shared.applicationIconImage)
            .resizable().frame(width: size, height: size)
    }
}

@MainActor
struct FileBadge: View {
    let url: URL
    private static let icons: NSCache<NSString, NSImage> = {
        let icons = NSCache<NSString, NSImage>()
        icons.countLimit = 64
        return icons
    }()

    // Ask Finder for the type icon, without opening a file or fetching a
    // cloud thumbnail. Frequent panel updates reuse the same image.
    private var icon: NSImage {
        let type = UTType(filenameExtension: url.pathExtension) ?? .data
        let key = type.identifier as NSString
        if let image = Self.icons.object(forKey: key) { return image }
        let image = NSWorkspace.shared.icon(for: type)
        Self.icons.setObject(image, forKey: key)
        return image
    }

    var body: some View {
        Image(nsImage: icon).resizable().scaledToFit().frame(width: 32, height: 32)
            .accessibilityHidden(true)
    }
}

struct ImagePreview: View {
    let image: CGImage
    var body: some View {
        Image(decorative: image, scale: 1).resizable().scaledToFit()
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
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
    @ObservedObject var history: History

    init(app: AppController, hover: PanelHover) {
        self.app = app
        self.hover = hover
        self.history = app.history
    }

    private var hint: String {
        if app.busy { return "正在处理，请稍候…" }
        if !app.notice.isEmpty { return app.notice }
        if !app.usesHandoff, let hovered = hover.hovered,
           app.files.contains(where: { $0.id == hovered }) { return hovered }
        if !app.unavailable.isEmpty { return "部分目录不可用，请在设置中重新选择" }
        if app.standalone { return "拖出文件使用，点击可在访达中显示" }
        if app.usesHandoff { return app.selectionArea == .icons ? "点左侧图标选中 · 回车打开" : "单击选中 · 回车打开" }
        if app.target?.action == nil {
            return "请移回或放大文件框"
        }
        return app.automatic ? "单击尝试打开文件" : "点击填入路径，在系统窗口中确认"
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
                .background(Color.primary.opacity(hover.overMark ? 0.08 : 0))
                .onHover { hover.overMark = $0 }
                .help("重新展开最近文件")
            } else if app.selectionArea == .needsSpace {
                HStack(spacing: 4) {
                    Text("移回或放大文件框").font(.system(size: 12, weight: .medium))
                    iconButton("xmark", "收起", app.closeOrFold)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .help("文件区空间不足，移回屏幕或放大窗口后可继续点选")
            } else {
                VStack(spacing: 0) {
                    header
                    clipboard
                    sectionTitle
                    if app.files.isEmpty && app.dialogImages.isEmpty {
                        empty
                    } else {
                        ScrollView {
                            VStack(spacing: 0) {
                                ForEach(app.dialogImages) { image in savedImage(image) }
                                ForEach(app.files) { file in row(file) }
                            }.padding(.horizontal, 9)
                        }
                    }
                    Divider().padding(.horizontal, 14)
                    HStack(spacing: 6) {
                        Text(hint).font(.subheadline).lineLimit(1).truncationMode(.middle)
                            .foregroundColor(.secondary).help(hint)
                        Spacer(minLength: 0)
                        iconButton("gearshape", "设置与权限", app.showSettings)
                    }.padding(.leading, 16).padding(.trailing, 10).frame(height: 36)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .floatingSurface(radius: app.folded || app.selectionArea == .needsSpace ? 11 : 18)
    }

    private func iconButton(_ symbol: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium)).foregroundColor(.secondary)
                .frame(width: 26, height: 26).contentShape(Rectangle())
        }.buttonStyle(.plain).help(name).accessibilityLabel(name)
    }

    private var header: some View {
        HStack(spacing: 5) {
            BrandMark(size: 24)
            Text("JustNow").font(.headline).lineLimit(1)
            Spacer()
            if app.canMoveList {
                Menu {
                    Picker("列表位置", selection: Binding(
                        get: { app.selectionArea }, set: { app.switchListPosition(to: $0) }
                    )) {
                        ForEach(app.listChoices, id: \.self) { position in
                            switch position {
                            case .icons: Text("贴右边 · 点图标选中").tag(position)
                            case .rows: Text("框内 · 点整行选中").tag(position)
                            case .outside, .needsSpace: EmptyView()
                            }
                        }
                    }.pickerStyle(.inline)
                } label: {
                    Image(systemName: "sidebar.right").foregroundColor(.secondary)
                        .frame(width: 26, height: 26)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .disabled(app.busy).help("列表位置").accessibilityLabel("列表位置")
            }
            if app.scanning {
                ProgressView().controlSize(.small).padding(.trailing, 6)
            } else {
                iconButton("arrow.clockwise", "刷新最近文件") {
                    app.notice = ""
                    app.refresh()
                }
            }
            iconButton("xmark", app.standalone ? "关闭" : "收起为 JustNow 按钮", app.closeOrFold)
        }.padding(.leading, 14).padding(.trailing, 10).frame(height: 47)
    }

    private var clipboardHint: String {
        if app.preparedImage != nil { return "可拖动右侧图标使用这张图片" }
        if app.standalone { return "点击生成 PNG，再拖出图片" }
        return "选取时读取，保存为 PNG"
    }

    private var iconDirection: some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.left").accessibilityHidden(true)
            Text("请点左侧图标")
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(Color.accentColor)
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func iconOutline(_ active: Bool) -> some View {
        RoundedRectangle(cornerRadius: 9, style: .continuous)
            .strokeBorder(Color.accentColor, lineWidth: 2)
            .opacity(active ? 1 : 0)
            .allowsHitTesting(false)
            .animation(.easeOut(duration: 0.12), value: active)
    }

    private var clipboard: some View {
        let guiding = app.iconHint == .clipboard
        return HStack(spacing: 7) {
            Button(action: app.chooseImage) {
                HStack(spacing: 12) {
                    Image(systemName: "photo.on.rectangle").font(.system(size: 20))
                        .foregroundStyle(Color.accentColor).frame(width: 36, height: 36)
                        .overlay(iconOutline(guiding))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("剪贴板图片").font(.body.weight(.medium))
                        if guiding {
                            iconDirection
                        } else {
                            Text(clipboardHint)
                                .foregroundColor(.secondary).font(.system(size: 11)).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }.frame(height: 54).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(app.busy)
            if !app.usesHandoff, let image = app.preparedImage {
                Image(systemName: "photo.fill").font(.system(size: 18)).foregroundColor(.accentColor)
                    .padding(6).overlay(NativeFileDragSurface(source: .file(image), enabled: !app.busy, app: app))
                    .help("拖出这张临时 PNG")
            }
        }
        .padding(.horizontal, 8)
        .background(hover.overImage ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.045))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            if app.usesHandoff {
                NativeFileDragSurface(source: .clipboard, enabled: !app.busy, app: app, click: app.chooseImage)
            }
        }
        .onHover { hover.overImage = $0 }
        .padding(.horizontal, 11)
    }

    private var sectionTitle: some View {
        HStack {
            Text(app.dialogImages.isEmpty ? "最近文件" : "最近使用").fontWeight(.semibold)
            Spacer()
            let count = app.files.count + app.dialogImages.count
            if count > 0 { Text("\(count) 项").monospacedDigit() }
        }.font(.subheadline).foregroundStyle(.secondary)
            .padding(.horizontal, 19).frame(height: 36)
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Image(systemName: "folder").font(.system(size: 23)).foregroundColor(.secondary)
            Text(app.scanning ? "正在读取…" : (app.folders.isEmpty ? "先选择要显示的文件夹" : "还没有可用的最近文件"))
                .font(.system(size: 13, weight: .medium))
            if !app.scanning {
                Button("管理来源文件夹") {
                    app.settingsPage = .files
                    app.showSettings()
                }
                    .controlSize(.small)
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func savedImage(_ item: HistoryEntry) -> some View {
        selectionRow(id: item.id, source: .pastImage(item.id), title: item.title, detail: "剪贴板历史",
                     age: Text(item.date, style: .time), action: { app.choosePastImage(item.id) }) {
            if let thumbnail = item.thumbnail { ImagePreview(image: thumbnail) }
        }
    }

    private func row(_ file: RecentFile) -> some View {
        selectionRow(id: file.id, source: .file(file.url), title: file.name, detail: file.source,
                     age: Text(verbatim: file.age), action: { app.chooseFile(file.url) }) {
            FileBadge(url: file.url)
        }.help(file.url.path)
    }

    private func selectionRow<Icon: View>(id: String, source: NativeFileSource,
                                          title: String, detail: String, age: Text,
                                          action: @escaping () -> Void, @ViewBuilder icon: () -> Icon) -> some View {
        let guiding = app.iconHint == source
        return Button(action: action) {
            HStack(spacing: 12) {
                // x = 19...55 on both image and file rows, inside iconPressWidth.
                icon().frame(width: 36, height: 36).overlay(iconOutline(guiding))
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title).font(.body).lineLimit(1).truncationMode(.middle)
                    if guiding {
                        iconDirection
                    } else {
                        HStack(spacing: 6) {
                            Text(verbatim: detail).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 0)
                            age.lineLimit(1).fixedSize()
                        }.font(.subheadline).foregroundStyle(.secondary)
                    }
                }
            }.padding(.horizontal, 10).frame(height: 48)
                .background(Color.accentColor.opacity(hover.hovered == id ? 0.12 : 0),
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(app.busy)
        .overlay(
            NativeFileDragSurface(source: source, enabled: !app.busy, app: app, click: action,
                                  hover: { inside in
                if inside { hover.hovered = id }
                else if hover.hovered == id { hover.hovered = nil }
            }))
    }
}
