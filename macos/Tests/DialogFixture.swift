import AppKit
import SwiftUI

/// Separate bundle and process so the test really crosses the AX boundary.
@main
@MainActor
enum DialogFixture {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let delegate = FixtureDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
private final class FixtureDelegate: NSObject, NSApplicationDelegate {
    var window: NSWindow?
    func applicationDidFinishLaunching(_ notification: Notification) {
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 670, height: 390),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        w.title = "JustNow · 本地文件框测试"
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: FixtureView(model: FixtureModel()))
        w.center()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window = w
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@MainActor
private final class FixtureModel: ObservableObject {
    @Published var result = "等待选择文件。这里只显示系统返回的路径，不上传或写入文件。"
    @Published var lastFile: URL?
}

@MainActor
private struct FixtureView: View {
    @ObservedObject var model: FixtureModel

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            Text("测试原生文件框").font(.title2.bold())
            Text("先从菜单栏的 JustNow 设置中添加来源。允许辅助功能后，分别试试下面两种「打开」窗口。")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("打开文件 · 附加窗口") { present(kind: .sheet) }
                    .keyboardShortcut("o", modifiers: .command)
                Button("打开文件 · 独立窗口") { present(kind: .window) }
            }
            Text("下面两种窗口不应显示自动跟随面板。").foregroundColor(.secondary)
            HStack {
                Button("另存为…") { present(kind: .save) }
                Button("选择文件夹…") { present(kind: .directory) }
            }
            Divider()
            Text(model.result).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if let url = model.lastFile {
                Button("在访达中核对") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            }
            Spacer(minLength: 0)
        }.padding(28).frame(minWidth: 600, minHeight: 370, alignment: .topLeading)
    }

    private enum Kind { case sheet, window, save, directory }
    private func present(kind: Kind) {
        let chooser: NSSavePanel
        if kind == .save {
            chooser = NSSavePanel()
            chooser.title = "另存为"
            chooser.nameFieldStringValue = "仅测试路径.txt"
        } else {
            let open = NSOpenPanel()
            open.title = kind == .directory ? "选择文件夹" : "打开"
            open.prompt = open.title
            open.canChooseFiles = kind != .directory
            open.canChooseDirectories = kind == .directory
            open.allowsMultipleSelection = false
            chooser = open
        }
        model.lastFile = nil
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            if response == .OK, let url = chooser.url {
                model.result = url.path
                if kind != .save { model.lastFile = url }
            } else {
                model.result = "已取消。"
            }
        }
        if kind != .window, let parent = NSApp.keyWindow {
            chooser.beginSheetModal(for: parent, completionHandler: finish)
        } else {
            finish(chooser.runModal())
        }
    }
}
