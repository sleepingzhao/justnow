import AppKit
import SwiftUI

final class CompanionPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// A nonactivating panel can appear or refresh under a stationary pointer.
    /// Resolve the visible row from the press itself, before SwiftUI's button
    /// and the surrounding scroll view start tracking it.
    func handoffRow(at windowPoint: NSPoint) -> NativeFileDragView? {
        guard let contentView, let parent = contentView.superview else { return nil }
        contentView.layoutSubtreeIfNeeded()
        guard let row = contentView.hitTest(parent.convert(windowPoint, from: nil)) as? NativeFileDragView,
              row.window === self, row.enabled, row.acceptsHandoff(at: windowPoint),
              !row.isHiddenOrHasHiddenAncestor,
              row.visibleRect.contains(row.convert(windowPoint, from: nil))
        else { return nil }
        return row
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, event.window === self,
            let row = handoffRow(at: event.locationInWindow), row.filePress == nil {
            row.mouseDown(with: event)
            return
        }
        super.sendEvent(event)
    }

    init(app: AppController) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 326, height: 318),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        worksWhenModal = true
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        let content = ClickThroughHost(rootView: PanelView(app: app, hover: PanelHover()))
        content.sizingOptions = []
        contentView = content
    }
}

private final class ClickThroughHost: NSHostingView<PanelView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

extension AppController {
    var activeDemo: NSOpenPanel? {
        guard let demo, NSApp.isActive, demo.isVisible, demo.isKeyWindow, demo.attachedSheet == nil,
              demo.canChooseFiles, !demo.canChooseDirectories else { return nil }
        return demo
    }

    @objc func frontChanged(_ notification: Notification) {
        cancelHistoryFocus()
        if historyWindow?.isVisible == true { historyWindow?.dismiss() }
        if !standalone && demo == nil { detach() }
        nextPermissionCheck = .distantPast
        nextProbe = .distantPast
        tick()
    }

    @objc func onTimer(_ timer: Timer) {
        history.poll()
        handoff?.checkProgress()
        tick()
    }

    func tick() {
        let now = Date()
        if now >= nextPermissionCheck { updatePermissions() }
        if demo != nil {
            guard activeDemo != nil else {
                if panel?.isVisible == true { panel?.orderOut(nil) }
                if busy { cancelSelection() }
                return
            }
            if !busy {
                if !folded && now >= nextScan { refresh() }
                positionPanel()
            }
            return
        }
        if (standalone || target != nil) && !folded && !busy && now >= nextScan { refresh() }
        guard !standalone, !paused, now >= nextProbe, !busy, probeID == nil else { return }
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
            pid != getpid()
        else {
            if target != nil { detach() }
            return
        }
        if target != nil && target?.pid != pid { detach() }
        // Scoped trust is checked before any AX requests, including a probe.
        // Do not present prompts merely because another app is foreground.
        guard AX.authorized(pid) else {
            if target != nil { detach() }
            nextProbe = now.addingTimeInterval(0.8)
            return
        }
        let id = UUID()
        probeID = id
        nextProbe = now.addingTimeInterval(target == nil ? 0.55 : 0.17)
        // Window movement should not require a complete control-tree walk on each tick.
        let tracked = (target?.action == nil || now < fullProbeAfter) ? target : nil
        if tracked == nil { fullProbeAfter = now.addingTimeInterval(1.2) }
        axWorker.async { [weak self] in
            AX.beginPass()
            let candidate = DialogProbe.find(pid: pid, tracking: tracked)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.probeID == id else { return }
                self.probeID = nil
                guard !self.standalone, !self.paused, !self.busy, AX.authorized(pid)
                else {
                    if self.target != nil { self.detach() }
                    return
                }
                if let candidate { self.attach(to: candidate) } else if self.target != nil { self.detach() }
            }
        }
    }

    private func attach(to candidate: DialogTarget) {
        let changed = !candidate.same(as: target)
        if changed {
            cancelSelection()
            files = []
            preparedImage = nil
            notice = ""
            folded = lastFolded.contains { candidate.same(as: $0) }
        }
        target = candidate
        positionPanel()
        if changed && !folded { refresh() }
    }

    func detach() {
        probeID = nil
        cancelSelection()
        target = nil
        if selectionArea != .outside { selectionArea = .outside }
        if !listChoices.isEmpty { listChoices = [] }
        fullProbeAfter = .distantPast
        panel?.orderOut(nil)
        if standalone { standalone = false }
        if folded { folded = false }
        if !notice.isEmpty { notice = "" }
        if preparedImage != nil { preparedImage = nil }
        if !files.isEmpty { files = [] }
    }

    @objc func showRecent() {
        dismissDemo()
        let dismiss = standalone
        detach()
        guard !dismiss else { return }
        standalone = true
        positionPanel()
        refresh()
    }

    func closeOrFold() {
        if standalone {
            detach()
            return
        }
        guard target != nil || activeDemo != nil else { return }
        cancelSelection()
        folded.toggle()
        if let target {
            lastFolded.removeAll { $0.pid == target.pid }
            if folded {
                lastFolded.append(target)
                lastFolded = Array(lastFolded.suffix(8))
            }
        }
        if !folded {
            notice = ""
            refresh()
        }
        positionPanel()
    }

    var dialogImages: [HistoryEntry] {
        guard history.enabled, !standalone, !folded else { return [] }
        return Array(history.images.prefix(5))
    }

    func positionPanel() {
        guard handoff == nil, let primary = NSScreen.screens.first else { return }
        var placement = PanelGeometry.SelectionArea.outside
        var choices: [PanelGeometry.SelectionArea] = []
        let frame: CGRect
        if standalone {
            let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? primary
            let area = screen.visibleFrame
            let height = min(area.height - 16, 174 + 48 * CGFloat(max(3, files.count)))
            frame = CGRect(x: area.maxX - 338, y: area.maxY - height - 8, width: 326, height: height)
        } else {
            let top = primary.frame.maxY
            guard let dialog = activeDemo?.frame ??
                target.map({ PanelGeometry.fromAccessibility($0.frame, primaryTop: top) })
            else { return }
            let screens = NSScreen.screens.map(\.frame)
            guard let destination = PanelGeometry.destination(for: dialog, screens: screens),
                let screen = NSScreen.screens.first(where: { $0.frame == destination })
            else {
                panel?.orderOut(nil)
                return
            }
            let button = target?.buttonFrame.map { PanelGeometry.fromAccessibility($0, primaryTop: top) }
            let chosen = PanelGeometry.layout(
                dialog: dialog, visible: screen.visibleFrame, folded: folded,
                button: button, fileCount: files.count + dialogImages.count, needsDrop: target?.action == nil,
                preferred: preferredArea)
            frame = chosen.frame
            placement = chosen.selection
            choices = chosen.choices
        }
        if selectionArea != placement {
            clearIconHint()
            selectionArea = placement
        }
        if listChoices != choices { listChoices = choices }
        if panel == nil { panel = CompanionPanel(app: self) }
        guard let panel else { return }
        if panel.frame != frame {
            panel.setFrame(frame, display: true)
            panel.invalidateShadow()
        }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func refresh() {
        guard scanningID == nil else { return }
        nextScan = Date().addingTimeInterval(5)
        guard !folders.isEmpty else {
            files = []
            scanning = false
            unavailable = []
            return
        }
        let id = UUID()
        scanningID = id
        scanning = true
        let sources = folders
        fileWorker.async { [weak self] in
            let result = FolderGrant.scan(sources)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.scanningID == id else { return }
                self.scanningID = nil
                self.scanning = false
                self.unavailable = result.unavailable
                if self.standalone || self.target != nil || self.activeDemo != nil {
                    if self.files != result.files { self.files = result.files }
                    self.positionPanel()
                }
            }
        }
    }

    func cancelSelection() {
        clearIconHint()
        operation?.cancel()
        operation = nil
        if handoff != nil {
            handoff = nil
            panel?.orderOut(nil)
            panel?.ignoresMouseEvents = false
            panel?.alphaValue = 1
        }
        if busy { busy = false }
    }

    func beginSelection() -> OperationToken {
        cancelSelection()
        let token = OperationToken()
        probeID = nil
        operation = token
        busy = true
        notice = ""
        return token
    }

    func chooseFile(_ url: URL) {
        guard !busy, !folded else { return }
        if selectionArea == .icons {
            showIconHint(for: .file(url))
            return
        }
        if standalone {
            NSWorkspace.shared.activateFileViewerSelecting([url])
            notice = "可拖动文件到其他应用"
            return
        }
        guard target != nil || activeDemo != nil else { return }
        guard let target, target.action != nil else {
            if usesHandoff { notice = "请用鼠标或触控板点选文件" }
            else { notice = "请移回或放大文件框" }
            return
        }
        submit(url, to: target, token: beginSelection())
    }

    func choosePastImage(_ id: String) {
        guard !busy, !folded, history.enabled else { return }
        if selectionArea == .icons { showIconHint(for: .pastImage(id)); return }
        guard let target, target.action != nil, let data = history.image(id) else { return }
        let token = beginSelection()
        clipboardImages.prepare(data).onReady { [weak self] result in
            guard let self, !token.cancelled else { return }
            guard target.same(as: self.target), self.history.image(id) != nil else {
                self.cancelSelection()
                return
            }
            switch result {
            case .success(let url): self.submit(url, to: target, token: token)
            case .failure:
                self.cancelSelection()
                self.notice = "无法生成图片"
            }
        }
    }

    func chooseImage() {
        guard !busy, !folded, selectionArea != .needsSpace else { return }
        if selectionArea == .icons {
            showIconHint(for: .clipboard)
            return
        }
        guard target != nil || standalone || activeDemo != nil else { return }
        // The inset surface handles the original press. A button action
        // without a press cannot start a native drag.
        guard !usesHandoff else {
            notice = "请点按剪贴板图片选中"
            return
        }
        preparedImage = nil
        let request: ClipboardImage.Request
        do { request = try ClipboardImage.Request() } catch {
            notice = (error as? ClipboardImage.Failure)?.rawValue ?? "无法读取图片"
            return
        }
        let token = beginSelection()
        let destination = target
        clipboardImages.prepare(request).onReady { [weak self] result in
            guard let self, !token.cancelled else { return }
            switch result {
            case .success(let url):
                self.preparedImage = url
                if let destination, destination.action != nil, destination.same(as: self.target) {
                    self.submit(url, to: destination, token: token)
                } else {
                    self.cancelSelection()
                    self.notice = self.usesHandoff ? "点剪贴板图标选中" : "图片已生成，可拖动图片到目标窗口"
                }
            case .failure(let error):
                self.cancelSelection()
                self.notice = (error as? ClipboardImage.Failure)?.rawValue ?? "无法生成图片"
            }
        }
    }

    private func submit(_ url: URL, to destination: DialogTarget, token: OperationToken) {
        let auto = automatic
        axWorker.async { [weak self] in
            AX.beginPass()
            let driver = LocationDriver(target: destination, cancelled: { token.cancelled })
            let outcome = Selection.run(driver, file: url, automatic: auto)
            DispatchQueue.main.async { [weak self] in
                guard let self, !token.cancelled else { return }
                self.cancelSelection()
                self.notice = outcome.message
                self.nextProbe = .distantPast
                self.tick()
            }
        }
    }
}
