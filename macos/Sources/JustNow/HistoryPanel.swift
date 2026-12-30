import AppKit
import Carbon.HIToolbox
import SwiftUI

/// Register one chord with the OS. Do not install a global keyboard monitor.
@MainActor
final class HistoryShortcut {
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var action: (() -> Void)?
    static let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ").map(String.init)
    private static let codes: [UInt32] = [0,11,8,2,14,3,5,4,34,38,40,37,46,45,31,35,12,15,1,17,32,9,13,7,16,6]

    func set(_ letter: String, action: @escaping () -> Void) -> Bool {
        guard let index = Self.letters.firstIndex(of: letter) else { return false }
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
                guard let context, let event else { return OSStatus(eventNotHandledErr) }
                var hot = EventHotKeyID()
                guard GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                        nil, MemoryLayout<EventHotKeyID>.size, nil, &hot) == noErr,
                      hot.signature == 0x4A4E484B, hot.id == 1 else { return OSStatus(eventNotHandledErr) }
                MainActor.assumeIsolated {
                    Unmanaged<HistoryShortcut>.fromOpaque(context).takeUnretainedValue().action?()
                }
                return noErr
            }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
            guard result == noErr else { return false }
        }
        var next: EventHotKeyRef?
        let id = EventHotKeyID(signature: 0x4A4E484B, id: 1)
        guard RegisterEventHotKey(Self.codes[index], UInt32(controlKey | optionKey), id,
                                  GetApplicationEventTarget(), 0, &next) == noErr else { return false }
        if let key { UnregisterEventHotKey(key) }
        key = next
        self.action = action
        return true
    }

    func stop() {
        if let key { UnregisterEventHotKey(key) }
        if let handler { RemoveEventHandler(handler) }
        key = nil
        handler = nil
        action = nil
    }
}

@MainActor
final class HistoryPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    var keyAction: ((UInt16) -> Void)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, let keyAction, [53, 125, 126, 36, 76].contains(event.keyCode),
           event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
           (firstResponder as? NSTextView)?.hasMarkedText() != true {
            keyAction(event.keyCode)
            return
        }
        super.sendEvent(event)
    }

    override func resignKey() {
        super.resignKey()
        dismiss()
    }

    func dismiss() {
        keyAction = nil
        if isVisible { orderOut(nil) }
        contentView = nil
    }

    // Never take focus from the editor or show any clipboard contents.
    func showCopyNotice(changed: Bool, reason: String) {
        let size = NSSize(width: min(frame.width, 288), height: 38)
        let rect = NSRect(x: frame.midX - size.width / 2, y: frame.minY + 10,
                          width: size.width, height: size.height)
        let notice = NSPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        notice.ignoresMouseEvents = true
        notice.isOpaque = false
        notice.backgroundColor = .clear
        notice.level = .popUpMenu
        notice.hasShadow = true
        notice.hidesOnDeactivate = false
        notice.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        notice.contentView = NSHostingView(rootView:
            Text(changed ? "剪贴板已变化，未粘贴" : "\(reason) · 已复制，按 ⌘V 粘贴").font(.callout)
                .frame(width: size.width, height: size.height).floatingSurface(radius: 12))
        notice.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { notice.orderOut(nil) }
    }
}

extension AppController {
    func configureHistoryKey(_ letter: String) {
        guard history.enabled else { return }
        if historyShortcut.set(letter, action: { [weak self] in self?.showHistory() }) {
            history.setLetter(letter)
            history.hotKeyError = ""
        } else {
            history.hotKeyError = "⌃⌥\(letter) 不可用，请换一个字母。仍可从菜单栏打开。"
        }
    }

    func enableHistory(_ enabled: Bool) {
        history.setEnabled(enabled)
        if enabled {
            configureHistoryKey(history.letter)
            history.poll()
        } else {
            cancelHistoryFocus()
            historyShortcut.stop()
            historyWindow?.dismiss()
        }
        positionPanel()
    }

    @objc func pauseHistory() { history.togglePause(); history.poll() }
    @objc func clearHistory() { history.clear(); history.poll() }

    func cancelHistoryFocus() {
        historyFocus?.cancel()
        historyFocus = nil
    }

    @objc func showHistory() {
        guard history.enabled else { settingsPage = .history; showSettings(); return }
        if let panel = historyWindow, panel.isVisible { panel.dismiss(); return }
        guard !busy, settings?.attachedSheet == nil else { return }
        if historyFocus != nil { cancelHistoryFocus(); return }
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier, pid != getpid() else {
            presentHistory(.changed)
            return
        }
        historyFocus = Task { [weak self] in
            let probe = await PasteTarget.capture(pid: pid)
            guard !Task.isCancelled, let self else { return }
            self.historyFocus = nil
            guard self.history.enabled, !self.busy, self.settings?.attachedSheet == nil,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
            self.presentHistory(probe)
        }
    }

    private func presentHistory(_ probe: PasteTarget.Probe) {
        let origin = probe.target
        let panel = historyWindow ?? HistoryPanel(contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        historyWindow = panel
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        let area = screen.visibleFrame.insetBy(dx: 10, dy: 10)
        let w = min(448, area.width), h = min(502, area.height)
        panel.setFrame(NSRect(x: min(area.maxX - w, max(area.minX, mouse.x - 72)),
                              y: min(area.maxY - h, max(area.minY, mouse.y + 38 - h)),
                              width: w, height: h), display: false)
        let state = HistoryViewState()
        let view = HistoryView(history: history, window: panel, state: state, probe: probe) {
            [weak self, weak panel] item in
            guard let self, let panel, panel.isKeyWindow,
                  let count = self.history.copy(item) else { return false }
            panel.dismiss()
            guard let origin else {
                panel.showCopyNotice(changed: NSPasteboard.general.changeCount != count, reason: probe.copyReason)
                return true
            }
            self.historyFocus = Task { [weak self, weak panel] in
                let check = await PasteTarget.capture(pid: origin.pid, restoring: origin)
                guard !Task.isCancelled, let self else { return }
                self.historyFocus = nil
                guard self.history.enabled, let panel, !panel.isVisible, !self.busy else { return }
                if !origin.matches(check.target) || !origin.sendPaste(version: count) {
                    let reason = check.target == nil ? check.copyReason : "无法直接粘贴"
                    panel.showCopyNotice(changed: NSPasteboard.general.changeCount != count, reason: reason)
                }
            }
            return true
        }
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        panel.contentView = host
        panel.makeKeyAndOrderFront(nil)
        let grants = folders
        fileWorker.async { [weak state] in
            let files = FolderGrant.scan(grants).files
            DispatchQueue.main.async { [weak state] in state?.files = files }
        }
    }
}

@MainActor
final class HistoryViewState: ObservableObject {
    @Published var files: [RecentFile] = []
    @Published var tab = 0
    @Published var query = ""
    @Published var index = 0
    @Published var error = false
    @Published var hovered: String?
    @Published var confirmingClear = false
}

@MainActor
struct HistoryView: View {
    @ObservedObject var history: History
    weak var window: HistoryPanel?
    @ObservedObject var state: HistoryViewState
    let probe: PasteTarget.Probe
    var choose: (HistoryEntry) -> Bool
    @FocusState private var focused: Bool

    private var searchPrompt: String {
        switch state.tab {
        case 1: return "搜索最近文件"
        case 2: return "搜索收藏"
        default: return "搜索剪贴板历史"
        }
    }

    private var results: [HistoryEntry] {
        let items = state.tab == 1 ? state.files.compactMap { HistoryEntry(.file($0.url)) }
            : history.entries.filter { state.tab != 2 || $0.favorite }
        return items.filter { $0.matches(state.query) }
    }

    private func use(_ item: HistoryEntry) {
        state.error = !choose(item)
    }

    private func key(_ code: UInt16) {
        if state.confirmingClear {
            if code == 53 { state.confirmingClear = false }
            return
        }
        let items = results
        switch code {
        case 53: window?.dismiss()
        case 125: state.index = max(0, min(items.count - 1, state.index + 1))
        case 126: state.index = max(0, state.index - 1)
        default: if items.indices.contains(state.index) { use(items[state.index]) }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(searchPrompt, text: $state.query)
                    .textFieldStyle(.plain).disableAutocorrection(true).focused($focused)
                if !state.query.isEmpty {
                    action("xmark.circle.fill", "清除搜索") { state.query = ""; focused = true }
                }
                action("xmark", "关闭") { window?.dismiss() }
            }
            .font(.system(size: 17))
            .padding(.leading, 20).padding(.trailing, 12).frame(height: 56)

            toolbar
                .padding(.leading, 16).padding(.trailing, 12).padding(.bottom, 12)
            Divider().padding(.horizontal, 16)
            resultsList
            Divider().padding(.horizontal, 16)
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .floatingSurface()
        .onAppear { focused = true; window?.keyAction = key }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            if state.confirmingClear {
                Text("清空历史和收藏？")
                Spacer()
                Button("清空", role: .destructive) {
                    state.confirmingClear = false
                    history.clear()
                }
                Button("取消") { state.confirmingClear = false }
            } else {
                Picker("类型", selection: $state.tab) {
                    Text("剪贴板").tag(0)
                    Text("最近文件").tag(1)
                    Text("收藏").tag(2)
                }.labelsHidden().pickerStyle(.segmented)
                Spacer(minLength: 4)
                Group {
                    Button(history.paused ? "继续" : "暂停", action: history.togglePause)
                        .help(history.paused ? "继续记录剪贴板" : "暂停记录剪贴板")
                    Button("清空") { state.confirmingClear = true }.disabled(history.entries.isEmpty)
                        .help("清空历史和收藏")
                }
                .buttonStyle(.plain).foregroundStyle(.secondary).font(.callout).fixedSize()
            }
        }.frame(height: 26).padding(.trailing, 6)
    }

    private var resultsList: some View {
        let items = results
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { n, item in
                        entry(item, selected: n == state.index).id(item.id)
                    }
                }.padding(.horizontal, 10).padding(.vertical, 8)
            }
            .overlay {
                if items.isEmpty { empty }
            }
            .onChange(of: state.index) { n in
                if items.indices.contains(n) { proxy.scrollTo(items[n].id) }
            }
            .onChange(of: items.map(\.id)) { _ in
                state.index = 0
                state.error = false
                state.hovered = nil
            }
        }
        .disabled(state.confirmingClear)
    }

    private var empty: some View {
        VStack(spacing: 10) {
            Image(systemName: !state.query.isEmpty ? "magnifyingglass" :
                    state.tab == 1 ? "folder" : state.tab == 2 ? "star" : "doc.on.clipboard")
                .font(.system(size: 28, weight: .light))
            Text(!state.query.isEmpty ? "没有匹配的内容" : state.tab == 1 ? "暂无最近文件"
                : state.tab == 2 ? "点星号收藏常用内容" : history.paused ? "记录已暂停" : "新复制的内容会显示在这里")
        }.foregroundStyle(.secondary)
    }

    private var footer: some View {
        HStack(spacing: 14) {
            if state.error || !history.status.isEmpty {
                Text(state.error ? "复制失败，请检查原文件是否可用" : history.status).lineLimit(2)
            } else {
                Group {
                    if let target = probe.target {
                        if target.field == nil {
                            Text("单击粘贴到原窗口")
                                .help("应用未提供独立的输入框，请确认原窗口中的光标位置。")
                        } else {
                            Text("单击粘贴")
                        }
                    } else {
                        Text("\(probe.copyReason) · 单击复制")
                    }
                }.lineLimit(1)
                Spacer()
                shortcut("↑ ↓", "选择")
                shortcut("↩", probe.target == nil ? "复制" : "粘贴")
                shortcut("esc", "关闭")
            }
        }
        .font(.subheadline).foregroundStyle(.secondary)
        .padding(.horizontal, 18).frame(maxWidth: .infinity).frame(height: 44)
    }

    private func shortcut(_ keys: String, _ title: String) -> some View {
        HStack(spacing: 5) {
            Text(keys).padding(.horizontal, 5).frame(height: 18)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
            Text(title)
        }
    }

    private func action(_ icon: String, _ label: String, _ perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: icon).font(.system(size: 14)).frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(.secondary).help(label).accessibilityLabel(label)
    }

    @ViewBuilder private func artwork(_ item: HistoryEntry) -> some View {
        if let thumb = item.thumbnail {
            ImagePreview(image: thumb)
        } else if case .file(let url) = item.value {
            FileBadge(url: url)
        } else {
            Image(systemName: item.kind == "链接" ? "link" : "text.alignleft")
                .font(.system(size: 17)).foregroundStyle(.secondary)
        }
    }

    private func entry(_ item: HistoryEntry, selected: Bool) -> some View {
        let hovered = state.hovered == item.id
        let actions = state.tab != 1 && (selected || hovered)
        return HStack(spacing: 0) {
            Button { use(item) } label: {
                HStack(spacing: 12) {
                    artwork(item).frame(width: 40, height: 34)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: item.title).font(.body).lineLimit(1).truncationMode(.middle)
                        HStack(spacing: 6) {
                            if case .file(let url) = item.value {
                                Text(verbatim: url.deletingLastPathComponent().lastPathComponent)
                                    .lineLimit(1).truncationMode(.middle)
                            } else if item.thumbnail == nil {
                                Text(item.kind)
                            }
                            if state.tab != 1 { Text(item.date, format: .relative(presentation: .named)) }
                        }.font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }.frame(height: 56).contentShape(Rectangle())
            }.buttonStyle(.plain)
            .accessibilityActions {
                if state.tab != 1 && !actions {
                    if !item.favorite { Button("收藏") { history.toggle(item.id) } }
                    Button("删除此项") { history.delete(item.id) }
                }
            }
            // Keep a favorite's star in the same rightmost slot while
            // hovering, so the delete action never takes its place.
            if actions {
                action("trash", "删除此项") { history.delete(item.id) }
            }
            if actions || item.favorite {
                action(item.favorite ? "star.fill" : "star", item.favorite ? "取消收藏" : "收藏") {
                    history.toggle(item.id)
                }
            }
        }
        .padding(.horizontal, 10)
        .background(selected ? Color.accentColor.opacity(0.13) : Color.primary.opacity(hovered ? 0.055 : 0),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { inside in
            if inside { state.hovered = item.id }
            else if state.hovered == item.id { state.hovered = nil }
        }
    }
}
