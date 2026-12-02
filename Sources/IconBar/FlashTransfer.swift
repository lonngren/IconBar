import SwiftUI
import AppKit
import QuickLookThumbnailing
import UniformTypeIdentifiers

// MARK: - 闪传
// 拖动文件时，菜单栏箭头下方出现提示；靠近后展开投放区；松开后弹出分享面板。
// 通过系统分享扩展把文件发给微信 / QQ 好友，无需辅助功能权限。
// 拖动过程中按下 ⌘，或一开始就按着 ⌘ 再拖，会收起本次的提示和投放区，避免挡住访达文件夹。

final class FlashTransferController: NSObject {

    static let shared = FlashTransferController()

    private weak var anchorButton: NSStatusBarButton?
    private var restoreIcon: (() -> Void)?

    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var trackingTimer: Timer?

    private var isDraggingFiles = false
    private var lastDragChangeCount = 0
    private var acceptedDrop = false
    private var hintVisible = false
    private var isNearby = false
    private var isTargeted = false
    /// 本次拖动已用 ⌘ 取消闪传提示，松手后下次拖动再恢复。
    private var suppressHintForCurrentDrag = false

    private var hintPanel: NonActivatingPanel?
    private var hintHost: NSHostingView<HintBubbleView>?
    private var dropView: DropReceivingView?

    private var statusDropView: DropReceivingView?

    private var transferPanel: NSPanel?
    private var session = TransferSession()

    private let pillSize = NSSize(width: 316, height: 72)
    private let zoneSize = NSSize(width: 500, height: 236)

    private override init() {
        super.init()
    }

    func start(anchorButton: NSStatusBarButton, restoreIcon: @escaping () -> Void) {
        self.anchorButton = anchorButton
        self.restoreIcon = restoreIcon
        installStatusItemDropCatcher(on: anchorButton)
        startMonitors()
        prepareHintPanel()
    }

    // MARK: - 状态栏图标上的投放

    private func installStatusItemDropCatcher(on button: NSStatusBarButton) {
        statusDropView?.removeFromSuperview()
        let catcher = DropReceivingView(frame: button.bounds)
        catcher.autoresizingMask = [.width, .height]
        catcher.onEnter = { [weak self] in
            self?.isTargeted = true
            self?.refreshHint()
        }
        catcher.onExit = { [weak self] in
            self?.isTargeted = false
            self?.refreshHint()
        }
        catcher.onDrop = { [weak self] urls in
            self?.handleDropped(urls)
            return !urls.isEmpty
        }
        // 把点击转给按钮，避免挡住原有左键切换 / 右键菜单
        catcher.forwardsClicks = true
        button.addSubview(catcher)
        statusDropView = catcher
    }

    // MARK: - 监听系统拖拽

    private func startMonitors() {
        // 记下当前拖放剪贴板代数，避免上一次拖文件留下的内容在普通按住左键时误触发提示
        lastDragChangeCount = NSPasteboard(name: .drag).changeCount
        let handler: (NSEvent) -> Void = { [weak self] event in
            self?.handleMouse(event)
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDragged, .leftMouseUp],
            handler: handler
        )
        localMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDragged, .leftMouseUp]
        ) { event in
            handler(event)
            return event
        }
    }

    private func handleMouse(_ event: NSEvent) {
        if event.type == .leftMouseUp {
            finishDragIfNeeded()
            return
        }
        guard event.type == .leftMouseDragged else { return }
        guard Self.isFreshFileDrag(after: lastDragChangeCount) else { return }
        beginDragIfNeeded()
        // 拖动过程中按下 ⌘：立刻收起提示，且不吞掉事件，访达拖放可继续
        if !suppressHintForCurrentDrag, event.modifierFlags.contains(.command) {
            dismissHintForCurrentDrag()
        }
    }

    private func beginDragIfNeeded() {
        guard !isDraggingFiles else { return }
        isDraggingFiles = true
        acceptedDrop = false
        suppressHintForCurrentDrag = false

        startTrackingTimer()

        // 一开始就按着 ⌘（例如访达里按 ⌘ 复制到文件夹）时，本次拖动不弹出闪传提示
        if Self.isCommandHeld {
            dismissHintForCurrentDrag()
            return
        }

        hintVisible = true
        updateDragIcon(true)
        refreshHint()
        positionHintPanel()
        hintPanel?.orderFrontRegardless()
    }

    private func startTrackingTimer() {
        trackingTimer?.invalidate()
        trackingTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            self?.tickDrag()
        }
        if let timer = trackingTimer {
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func tickDrag() {
        if NSEvent.pressedMouseButtons & 1 == 0 {
            finishDragIfNeeded()
            return
        }
        // 不移动鼠标、只按 ⌘ 时，靠定时器轮询修饰键，无需辅助功能权限
        if !suppressHintForCurrentDrag, Self.isCommandHeld {
            dismissHintForCurrentDrag()
            return
        }
        if suppressHintForCurrentDrag { return }
        if Self.fileURLsFromDragPasteboard().isEmpty, !isTargeted {
            // 拖拽仍在进行但剪贴板暂时读不到时，不要立刻关掉提示
        }
        let mouse = NSEvent.mouseLocation
        let nearby = hotArea().contains(mouse)
        if nearby != isNearby {
            isNearby = nearby
            refreshHint()
            positionHintPanel()
        }
    }

    /// 收起本次拖动的闪传提示和投放区。不关闭投放后已经打开的分享面板。
    private func dismissHintForCurrentDrag() {
        suppressHintForCurrentDrag = true
        updateDragIcon(false)
        hideHint()
    }

    private func finishDragIfNeeded() {
        lastDragChangeCount = NSPasteboard(name: .drag).changeCount
        guard isDraggingFiles else { return }
        trackingTimer?.invalidate()
        trackingTimer = nil
        isDraggingFiles = false
        isNearby = false
        isTargeted = false
        suppressHintForCurrentDrag = false
        updateDragIcon(false)
        hideHint()
    }

    private static var isCommandHeld: Bool {
        NSEvent.modifierFlags.contains(.command)
    }

    private func updateDragIcon(_ dragging: Bool) {
        guard let button = anchorButton else { return }
        if dragging {
            button.image = NSImage(
                systemSymbolName: "square.and.arrow.down",
                accessibilityDescription: "拖放到这里即可闪传"
            )
        } else {
            restoreIcon?()
        }
    }

    // MARK: - 提示窗

    private func prepareHintPanel() {
        let panel = NonActivatingPanel(
            contentRect: NSRect(origin: .zero, size: pillSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = NSWindow.Level.statusBar + 2
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .utilityWindow
        panel.ignoresMouseEvents = false

        let drop = DropReceivingView(frame: NSRect(origin: .zero, size: pillSize))
        drop.autoresizingMask = [.width, .height]
        drop.onEnter = { [weak self] in
            self?.isTargeted = true
            self?.isNearby = true
            self?.refreshHint()
            self?.positionHintPanel()
        }
        drop.onExit = { [weak self] in
            self?.isTargeted = false
            self?.refreshHint()
        }
        drop.onDrop = { [weak self] urls in
            self?.handleDropped(urls)
            return !urls.isEmpty
        }

        let host = NSHostingView(rootView: HintBubbleView(
            isNearby: false,
            isTargeted: false,
            caretOffset: 0
        ))
        host.frame = drop.bounds
        host.autoresizingMask = [.width, .height]
        drop.addSubview(host)

        panel.contentView = drop
        self.hintPanel = panel
        self.hintHost = host
        self.dropView = drop
    }

    private func refreshHint() {
        guard hintVisible else { return }
        let caret = caretOffset()
        hintHost?.rootView = HintBubbleView(
            isNearby: isNearby || isTargeted,
            isTargeted: isTargeted,
            caretOffset: caret
        )
    }

    private func hideHint() {
        hintVisible = false
        isNearby = false
        isTargeted = false
        hintPanel?.orderOut(nil)
    }

    private func positionHintPanel() {
        guard let panel = hintPanel, hintVisible, let item = anchorFrame() else { return }
        let size: NSSize = (isNearby || isTargeted) ? zoneSize : pillSize
        guard let screen = screenForAnchor() else { return }

        let gap: CGFloat = 2
        var x = item.midX - size.width / 2
        var y = item.minY - gap - size.height
        let visible = screen.visibleFrame
        let minX = visible.minX + 8
        let maxX = visible.maxX - size.width - 8
        if maxX >= minX {
            x = min(max(x, minX), maxX)
        }
        if y < visible.minY + 4 {
            y = visible.minY + 4
        }
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        dropView?.frame = NSRect(origin: .zero, size: size)
        hintHost?.frame = dropView?.bounds ?? NSRect(origin: .zero, size: size)
    }

    /// 三角指示相对气泡中心的水平偏移，始终指向菜单栏箭头
    private func caretOffset() -> CGFloat {
        guard let item = anchorFrame(), let panel = hintPanel else { return 0 }
        let size: NSSize = (isNearby || isTargeted) ? zoneSize : pillSize
        let mid = panel.frame.midX
        // 在尚未完成 setFrame 时用目标位置估算
        let estimatedX = {
            guard let screen = self.screenForAnchor() else { return mid }
            var x = item.midX - size.width / 2
            let visible = screen.visibleFrame
            let minX = visible.minX + 8
            let maxX = visible.maxX - size.width - 8
            if maxX >= minX { x = min(max(x, minX), maxX) }
            return x + size.width / 2
        }()
        let offset = item.midX - estimatedX
        let limit = size.width / 2 - 24
        return max(-limit, min(limit, offset))
    }

    private func anchorFrame() -> NSRect? {
        anchorButton?.window?.frame
    }

    private func screenForAnchor() -> NSScreen? {
        if let frame = anchorFrame() {
            return NSScreen.screens.first { NSMouseInRect(NSPoint(x: frame.midX, y: frame.midY), $0.frame, false) }
                ?? NSScreen.main
        }
        return NSScreen.main
    }

    private func hotArea() -> NSRect {
        guard let item = anchorFrame() else { return .zero }
        var area = item.insetBy(dx: -36, dy: -8)
        // 向下扩大，让鼠标靠近菜单栏时就能展开投放区
        area.origin.y -= 240
        area.size.height += 240
        area.size.width += 80
        area.origin.x -= 40
        if let panel = hintPanel, hintVisible {
            area = area.union(panel.frame.insetBy(dx: -48, dy: -36))
        }
        return area
    }

    // MARK: - 投放完成

    private func handleDropped(_ urls: [URL]) {
        let unique = Self.uniqueExisting(urls)
        guard !unique.isEmpty else { return }
        acceptedDrop = true
        hideHint()
        finishDragIfNeeded()
        if transferPanel?.isVisible == true {
            session.add(unique)
            session.generateThumbnails { [weak self] in
                self?.updateTransferRoot()
            }
            updateTransferRoot()
            promoteApp()
            transferPanel?.makeKeyAndOrderFront(nil)
        } else {
            session.replace(unique)
            showTransferPanel()
        }
    }

    // MARK: - 分享面板

    private func showTransferPanel() {
        if transferPanel == nil {
            transferPanel = makeTransferPanel()
        }
        updateTransferRoot()
        positionTransferPanel()
        promoteApp()
        transferPanel?.makeKeyAndOrderFront(nil)
        session.generateThumbnails { [weak self] in
            self?.updateTransferRoot()
        }
    }

    private func makeTransferPanel() -> NSPanel {
        let size = NSSize(width: 400, height: 640)
        let panel = TransferPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = "IconBar 闪传"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.delegate = self

        let host = TransferHostingView(rootView: TransferPanelView(
            session: session,
            actions: makeActions()
        ))
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host
        applyPanelChrome(host)
        return panel
    }

    private func updateTransferRoot() {
        guard let panel = transferPanel else { return }
        let host = TransferHostingView(rootView: TransferPanelView(
            session: session,
            actions: makeActions()
        ))
        host.frame = panel.contentView?.bounds ?? NSRect(origin: .zero, size: NSSize(width: 400, height: 640))
        host.autoresizingMask = [.width, .height]
        panel.contentView = host
        applyPanelChrome(host)
    }

    private func applyPanelChrome(_ view: NSView) {
        view.wantsLayer = true
        view.layer?.cornerRadius = 20
        view.layer?.cornerCurve = .continuous
        view.layer?.masksToBounds = true
    }

    private func positionTransferPanel() {
        guard let panel = transferPanel, let item = anchorFrame(), let screen = screenForAnchor() else {
            transferPanel?.center()
            return
        }
        let size = panel.frame.size
        let visible = screen.visibleFrame
        var x = item.midX - size.width / 2
        var y = item.minY - 10 - size.height
        x = min(max(x, visible.minX + 16), visible.maxX - size.width - 16)
        if y < visible.minY + 16 {
            y = visible.minY + 16
        }
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    private func makeActions() -> TransferActions {
        TransferActions(
            onAdd: { [weak self] in self?.pickMoreFiles() },
            onClear: { [weak self] in
                self?.session.clear()
                self?.transferPanel?.close()
            },
            onClose: { [weak self] in self?.transferPanel?.close() },
            onHelp: { [weak self] in self?.showHelp() },
            onShareWeChat: { [weak self] in self?.share(to: .wechat) },
            onShareQQ: { [weak self] in self?.share(to: .qq) },
            onAirDrop: { [weak self] in self?.share(to: .airdrop) },
            onCopy: { [weak self] in self?.share(to: .copy) },
            onMore: { [weak self] in self?.share(to: .more) },
            onConvert: { [weak self] in self?.showConvert() }
        )
    }

    private func showConvert() {
        let urls = session.urls
        guard !urls.isEmpty else { return }
        promoteApp()
        ConvertPanelController.shared.present(urls: urls, nearby: transferPanel) { [weak self] outputs in
            guard let self, !outputs.isEmpty else { return }
            self.session.replace(outputs)
            self.session.generateThumbnails {
                self.updateTransferRoot()
            }
            self.updateTransferRoot()
            self.promoteApp()
            self.transferPanel?.makeKeyAndOrderFront(nil)
        }
    }

    private func pickMoreFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "添加"
        panel.message = "选择要一起闪传的文件"
        panel.begin { [weak self] result in
            guard result == .OK, let self else { return }
            self.session.add(panel.urls)
            self.session.generateThumbnails {
                self.updateTransferRoot()
            }
            self.updateTransferRoot()
        }
    }

    private func showHelp() {
        let alert = NSAlert()
        alert.messageText = "如何使用闪传"
        alert.informativeText = """
        1. 在访达里按住文件开始拖动，菜单栏箭头下方会出现「文件拖到这」的提示。
        2. 把鼠标移近提示，投放区域会展开。若提示挡住了要拖进的文件夹，按 ⌘ 即可收起，这次拖动不会再出现。
        3. 松开鼠标，即可选择发送给微信好友、QQ 好友，或隔空投送、复制文件。
        4. 也可以点「格式转换」，用 FFmpeg 把视频、音频或图片转成常用格式，不用开终端。

        发送到微信或 QQ 时，会打开它们自带的分享窗口，在里面选择好友即可。
        """
        alert.alertStyle = .informational
        alert.addButton(withTitle: "好")
        if let window = transferPanel {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    // MARK: - 分享

    private enum ShareKind {
        case wechat, qq, airdrop, copy, more
    }

    private func share(to kind: ShareKind) {
        let urls = session.urls
        guard !urls.isEmpty else { return }

        switch kind {
        case .wechat:
            performNamedShare(
                titles: ["发送到微信", "微信", "WeChat", "Send to Chat"],
                serviceIDs: ["com.tencent.xinWeChat.WeChatMacShare"],
                items: Array(urls.prefix(9))
            )
        case .qq:
            let items = urls.count > 1 ? Array(urls.prefix(1)) : urls
            if urls.count > 1 {
                let alert = NSAlert()
                alert.messageText = "QQ 一次只能发送 1 个文件"
                alert.informativeText = "将先发送「\(items[0].lastPathComponent)」。其余文件仍留在闪传面板里。"
                alert.addButton(withTitle: "继续")
                alert.addButton(withTitle: "取消")
                if alert.runModal() != .alertFirstButtonReturn { return }
            }
            performNamedShare(
                titles: ["发送到QQ", "发送到 QQ", "QQ"],
                serviceIDs: ["com.tencent.qq.share"],
                items: items
            )
        case .airdrop:
            if let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: urls) {
                beginSharingPresentation()
                activeSharingService = service
                service.delegate = self
                service.perform(withItems: urls)
            } else {
                showShareError("当前无法使用隔空投送。")
            }
        case .copy:
            let pb = NSPasteboard.general
            pb.clearContents()
            let files = urls.filter { $0.isFileURL }
            let links = urls.filter { !$0.isFileURL }
            if !files.isEmpty {
                pb.writeObjects(files as [NSURL])
            }
            if !links.isEmpty {
                pb.setString(links.map(\.absoluteString).joined(separator: "\n"), forType: .string)
            }
            if files.isEmpty && links.isEmpty {
                pb.writeObjects(urls as [NSURL])
            }
        case .more:
            guard let view = transferPanel?.contentView else { return }
            beginSharingPresentation()
            let picker = NSSharingServicePicker(items: urls)
            picker.delegate = self
            let rect = NSRect(x: view.bounds.midX - 20, y: 80, width: 40, height: 20)
            picker.show(relativeTo: rect, of: view, preferredEdge: .minY)
        }
    }

    private var activeSharingService: NSSharingService?
    private var restoredActivationPolicy: NSApplication.ActivationPolicy?

    private func performNamedShare(titles: [String], serviceIDs: [String], items: [Any]) {
        guard let service = findSharingService(titles: titles, serviceIDs: serviceIDs, items: items) else {
            showShareError("没有找到可用的分享方式。请在「系统设置 › 通用 › 登录项与扩展 › 分享」中启用对应扩展。")
            return
        }
        beginSharingPresentation()
        activeSharingService = service
        service.delegate = self
        service.perform(withItems: items)
    }

    private func findSharingService(titles: [String], serviceIDs: [String], items: [Any]) -> NSSharingService? {
        let titleNeedles = titles.map { $0.lowercased() }
        let idNeedles = serviceIDs.map { $0.lowercased() }

        func matches(_ service: NSSharingService) -> Bool {
            let title = service.title.lowercased()
            if titleNeedles.contains(where: { title.contains($0) }) {
                return true
            }
            if let name = service.value(forKey: "name") as? String {
                let lower = name.lowercased()
                if idNeedles.contains(where: { lower == $0 || lower.contains($0) }) {
                    return true
                }
            }
            return false
        }

        if let found = NSSharingService.sharingServices(forItems: items).first(where: matches) {
            return found
        }
        for id in serviceIDs {
            if let service = NSSharingService(named: NSSharingService.Name(rawValue: id)),
               service.canPerform(withItems: items) {
                return service
            }
        }
        return nil
    }

    private func beginSharingPresentation() {
        promoteApp()
        transferPanel?.makeKeyAndOrderFront(nil)
    }

    private func endSharingPresentation() {
        activeSharingService?.delegate = nil
        activeSharingService = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            self?.restoreAppIfNeeded()
        }
    }

    private func promoteApp() {
        if restoredActivationPolicy == nil {
            restoredActivationPolicy = NSApp.activationPolicy()
        }
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    private func restoreAppIfNeeded() {
        guard activeSharingService == nil, transferPanel?.isVisible != true else { return }
        if let policy = restoredActivationPolicy {
            NSApp.setActivationPolicy(policy)
            restoredActivationPolicy = nil
        }
    }

    private func hideTrafficLights(in panel: NSWindow) {
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            if let button = panel.standardWindowButton(type) {
                button.isHidden = true
                button.removeFromSuperview()
            }
        }
    }

    private func showShareError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "无法分享"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "好")
        if let window = transferPanel {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    // MARK: - Pasteboard

    static func fileURLsFromDragPasteboard() -> [URL] {
        fileURLs(from: NSPasteboard(name: .drag))
    }

    /// 是否是一次新的文件/文件夹拖拽（忽略上一次拖放残留，也不把普通按住左键当成拖文件）。
    static func isFreshFileDrag(after changeCount: Int) -> Bool {
        let pb = NSPasteboard(name: .drag)
        guard pb.changeCount != changeCount else { return false }
        return !fileURLs(from: pb).isEmpty
    }

    /// 只认文件和文件夹，用于判断要不要弹出闪传提示。
    static func fileURLs(from pb: NSPasteboard) -> [URL] {
        var urls: [URL] = []
        if let objects = pb.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] {
            urls.append(contentsOf: objects)
        }
        if urls.isEmpty,
           let filenames = pb.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String] {
            urls.append(contentsOf: filenames.map { URL(fileURLWithPath: $0) })
        }
        return uniqueExisting(urls).filter(\.isFileURL)
    }

    static func extractURLs(from pb: NSPasteboard) -> [URL] {
        let files = fileURLs(from: pb)
        if !files.isEmpty { return files }
        var urls: [URL] = []
        if let objects = pb.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] {
            urls.append(contentsOf: objects)
        }
        if urls.isEmpty, let objects = pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] {
            urls.append(contentsOf: objects)
        }
        if urls.isEmpty,
           let filenames = pb.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String] {
            urls.append(contentsOf: filenames.map { URL(fileURLWithPath: $0) })
        }
        if urls.isEmpty, let image = NSImage(pasteboard: pb) {
            let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            let file = dir.appendingPathComponent("IconBar-\(UUID().uuidString.prefix(8)).png")
            if let tiff = image.tiffRepresentation,
               let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                do {
                    try png.write(to: file)
                    urls.append(file)
                } catch { }
            }
        }
        return uniqueExisting(urls)
    }

    static func uniqueExisting(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        for url in urls {
            let key = url.isFileURL ? url.standardizedFileURL.path : url.absoluteString
            if seen.insert(key).inserted {
                if url.isFileURL {
                    if FileManager.default.fileExists(atPath: url.path) {
                        result.append(url.standardizedFileURL)
                    }
                } else {
                    result.append(url)
                }
            }
        }
        return result
    }
}

extension FlashTransferController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === transferPanel {
            session.clear()
            DispatchQueue.main.async { [weak self] in
                self?.restoreAppIfNeeded()
            }
        }
    }
}

// MARK: - 不抢焦点的提示窗

final class NonActivatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// 闪传面板：保证能成为 key window，并在左上角红叉被 SwiftUI 挡住时仍能关闭。
final class TransferPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        super.sendEvent(event)
    }
}

/// 把标题栏红叉区域的点击交给系统按钮，避免 SwiftUI 全尺寸内容把关闭点吃掉。
final class TransferHostingView<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? {
        if let window, let close = window.standardWindowButton(.closeButton) {
            let rect = close.convert(close.bounds, to: self).insetBy(dx: -8, dy: -8)
            if rect.contains(point) {
                return nil
            }
        }
        return super.hitTest(point)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

// MARK: - 投放接收视图

final class DropReceivingView: NSView {

    var onEnter: (() -> Void)?
    var onExit: (() -> Void)?
    var onDrop: (([URL]) -> Bool)?
    var forwardsClicks = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        registerForDraggedTypes([
            .fileURL,
            .URL,
            .png,
            .tiff,
            .string,
            NSPasteboard.PasteboardType("NSFilenamesPboardType"),
            NSPasteboard.PasteboardType("public.file-url")
        ])
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = FlashTransferController.extractURLs(from: sender.draggingPasteboard)
        if urls.isEmpty { return [] }
        onEnter?()
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let urls = FlashTransferController.extractURLs(from: sender.draggingPasteboard)
        return urls.isEmpty ? [] : .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onExit?()
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        !FlashTransferController.extractURLs(from: sender.draggingPasteboard).isEmpty
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = FlashTransferController.extractURLs(from: sender.draggingPasteboard)
        return onDrop?(urls) ?? false
    }

    override func mouseDown(with event: NSEvent) {
        if forwardsClicks { superview?.mouseDown(with: event) }
        else { super.mouseDown(with: event) }
    }

    override func mouseUp(with event: NSEvent) {
        if forwardsClicks { superview?.mouseUp(with: event) }
        else { super.mouseUp(with: event) }
    }

    override func rightMouseDown(with event: NSEvent) {
        if forwardsClicks { superview?.rightMouseDown(with: event) }
        else { super.rightMouseDown(with: event) }
    }

    override func rightMouseUp(with event: NSEvent) {
        if forwardsClicks { superview?.rightMouseUp(with: event) }
        else { super.rightMouseUp(with: event) }
    }
}

// MARK: - 提示气泡

struct HintBubbleView: View {
    let isNearby: Bool
    let isTargeted: Bool
    let caretOffset: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            CaretShape()
                .fill(IBTheme.card)
                .frame(width: 16, height: 8)
                .offset(x: caretOffset)
                .shadow(color: Color.black.opacity(0.06), radius: 1, y: 0)

            Group {
                if isNearby {
                    dropZone
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                } else {
                    pill
                        .transition(.opacity)
                }
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: isNearby)
        .animation(.easeInOut(duration: 0.12), value: isTargeted)
        .preferredColorScheme(.light)
    }

    private var pill: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .frame(width: 22, height: 22)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .shadow(color: Color.black.opacity(0.10), radius: 2, y: 1)
            VStack(alignment: .leading, spacing: 1) {
                Text("拖到这里，发给微信或 QQ 好友")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(IBTheme.ink)
                    .lineLimit(1)
                Text("按 ⌘ 取消")
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(IBTheme.inkSecondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(IBTheme.card)
        .clipShape(Capsule())
        .overlay(
            Capsule().stroke(IBTheme.border, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.10), radius: 10, y: 3)
    }

    private var dropZone: some View {
        VStack(spacing: 8) {
            Image(systemName: isTargeted ? "square.and.arrow.down" : "plus")
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(isTargeted ? IBTheme.primary : IBTheme.inkSecondary)
            Text(isTargeted ? "松开即可开始闪传" : "把文件拖进这里")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(IBTheme.ink)
            Text("发送给微信或 QQ 好友")
                .font(IBTheme.caption)
                .foregroundStyle(IBTheme.inkSecondary)
            Text("按 ⌘ 取消")
                .font(IBTheme.caption)
                .foregroundStyle(IBTheme.inkTertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(20)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(IBTheme.card)
                .shadow(color: Color.black.opacity(isTargeted ? 0.08 : 0.05), radius: 12, y: 3)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(
                    isTargeted ? IBTheme.primary.opacity(0.45) : IBTheme.border,
                    style: StrokeStyle(lineWidth: 1, dash: isTargeted ? [] : [5, 5])
                )
        )
        .padding(.horizontal, 10)
        .padding(.bottom, 8)
    }
}

struct CaretShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

final class TransferItem: ObservableObject, Identifiable {
    let id = UUID()
    let url: URL
    @Published var thumbnail: NSImage?

    init(url: URL) {
        self.url = url
    }

    var name: String { url.isFileURL ? url.lastPathComponent : url.absoluteString }

    var isDirectory: Bool {
        guard url.isFileURL else { return false }
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        return isDir.boolValue
    }

    var byteCount: Int64 {
        guard url.isFileURL, !isDirectory else { return 0 }
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.size] as? Int64) ?? 0
    }
}


extension FlashTransferController: NSSharingServiceDelegate {
    func sharingService(_ sharingService: NSSharingService, sourceWindowForShareItems items: [Any], sharingContentScope: UnsafeMutablePointer<NSSharingService.SharingContentScope>) -> NSWindow? {
        transferPanel
    }

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        endSharingPresentation()
    }

    func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error) {
        endSharingPresentation()
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError {
            return
        }
        showShareError(error.localizedDescription)
    }
}

extension FlashTransferController: NSSharingServicePickerDelegate {
    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        if let service {
            activeSharingService = service
            service.delegate = self
        } else {
            endSharingPresentation()
        }
    }
}

final class TransferSession: ObservableObject {
    @Published var items: [TransferItem] = []

    var urls: [URL] { items.map(\.url) }
    var isEmpty: Bool { items.isEmpty }

    var totalBytes: Int64 { items.reduce(0) { $0 + $1.byteCount } }

    var subtitle: String {
        let count = "\(items.count) 项"
        if items.contains(where: { $0.isDirectory }) && items.count == 1 {
            return "文件夹 · \(count)"
        }
        let size = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
        return "\(size) · \(count)"
    }

    var titleName: String {
        if items.isEmpty { return "未选择文件" }
        if items.count == 1 { return items[0].name }
        return items[0].name
    }

    func replace(_ urls: [URL]) {
        items = urls.map { TransferItem(url: $0) }
    }

    func add(_ urls: [URL]) {
        let existing = Set(items.map { $0.url.standardizedFileURL.path + $0.url.absoluteString })
        for url in FlashTransferController.uniqueExisting(urls) {
            let key = url.standardizedFileURL.path + url.absoluteString
            if !existing.contains(key) {
                items.append(TransferItem(url: url))
            }
        }
    }

    func clear() {
        items = []
    }

    func generateThumbnails(completion: @escaping () -> Void) {
        let group = DispatchGroup()
        for item in items where item.thumbnail == nil {
            group.enter()
            Self.thumbnail(for: item.url) { image in
                item.thumbnail = image
                group.leave()
            }
        }
        group.notify(queue: .main, execute: completion)
    }

    static func thumbnail(for url: URL, completion: @escaping (NSImage) -> Void) {
        let fallback = NSWorkspace.shared.icon(forFile: url.isFileURL ? url.path : "/")
        fallback.size = NSSize(width: 128, height: 128)

        guard url.isFileURL else {
            completion(fallback)
            return
        }

        if let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image),
           let image = NSImage(contentsOf: url) {
            completion(image)
            return
        }

        let size = CGSize(width: 220, height: 220)
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: size,
            scale: scale,
            representationTypes: .all
        )
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { rep, _ in
            DispatchQueue.main.async {
                completion(rep?.nsImage ?? fallback)
            }
        }
    }
}

struct TransferActions {
    var onAdd: () -> Void
    var onClear: () -> Void
    var onClose: () -> Void
    var onHelp: () -> Void
    var onShareWeChat: () -> Void
    var onShareQQ: () -> Void
    var onAirDrop: () -> Void
    var onCopy: () -> Void
    var onMore: () -> Void
    var onConvert: () -> Void

    var wechatInstalled: Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.tencent.xinWeChat") != nil
    }

    var qqInstalled: Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.tencent.qq") != nil
    }
}

// MARK: - 闪传面板

struct TransferPanelView: View {
    @ObservedObject var session: TransferSession
    let actions: TransferActions

    var body: some View {
        VStack(spacing: 0) {
            header
            fileCard
                .padding(.horizontal, 20)
                .padding(.top, 4)
            shareSection
                .padding(.horizontal, 20)
                .padding(.top, 16)
            convertSection
                .padding(.horizontal, 20)
                .padding(.top, 14)
            helpRow
                .padding(.bottom, 16)
        }
        .frame(width: 400, height: 640)
        .background(panelBackground)
        .clipShape(RoundedRectangle(cornerRadius: IBTheme.panelRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: IBTheme.panelRadius, style: .continuous)
                .stroke(IBTheme.border, lineWidth: 1)
        )
        .preferredColorScheme(.light)
        .onExitCommand(perform: actions.onClose)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .frame(width: 26, height: 26)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .shadow(color: Color.black.opacity(0.12), radius: 3, y: 1)
            VStack(alignment: .leading, spacing: 1) {
                Text("闪传")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(IBTheme.ink)
                if session.isEmpty {
                    Text("把文件发给微信或 QQ 好友")
                        .font(.system(size: 11))
                        .foregroundStyle(IBTheme.inkTertiary)
                } else {
                    Text("已选 \(session.items.count) 项")
                        .font(.system(size: 11))
                        .foregroundStyle(IBTheme.inkSecondary)
                }
            }
            Spacer()
            Button(action: actions.onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(IBTheme.inkTertiary)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(IBTheme.navSelected))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("关闭")
        }
        .padding(.leading, 20)
        .padding(.trailing, 16)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }

    private var fileCard: some View {
        ZStack(alignment: .top) {
            VStack(spacing: 0) {
                Spacer().frame(height: 28)
                thumbnailStack
                    .frame(height: 188)
                Text(session.titleName)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(IBTheme.ink)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                    .padding(.top, 14)
                Text(session.isEmpty ? "拖入文件，或点左上角添加" : session.subtitle)
                    .font(IBTheme.caption)
                    .foregroundStyle(IBTheme.inkSecondary)
                    .padding(.top, 6)
                Spacer()
            }

            HStack {
                cardIconButton(systemName: "plus", action: actions.onAdd)
                Spacer()
                cardIconButton(systemName: "trash", action: actions.onClear)
            }
            .padding(12)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 320)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(IBTheme.card)
                .shadow(color: Color.black.opacity(0.04), radius: 10, y: 3)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(
                    IBTheme.border,
                    style: StrokeStyle(lineWidth: 1, dash: session.isEmpty ? [5, 5] : [])
                )
        )
        .onDrop(of: [UTType.fileURL, UTType.url], isTargeted: nil) { providers in
            loadDroppedProviders(providers)
            return true
        }
    }

    private var thumbnailStack: some View {
        let shown = Array(session.items.prefix(3))
        return ZStack {
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, item in
                ThumbnailCard(item: item)
                    .frame(width: 168, height: 188)
                    .rotationEffect(.degrees(shown.count == 1 ? 0 : Double(index - 1) * 6))
                    .offset(x: shown.count == 1 ? 0 : CGFloat(index - 1) * 16, y: 0)
                    .zIndex(Double(index))
                    .shadow(color: Color.black.opacity(0.14), radius: 10, y: 5)
            }
            if session.items.isEmpty {
                Image(systemName: "plus")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(IBTheme.inkTertiary)
            }
        }
    }

    private var shareSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(text: "分享至")

            HStack(spacing: 10) {
                if actions.wechatInstalled {
                    ShareDestButton(
                        title: "微信好友",
                        icon: appIcon(bundleId: "com.tencent.xinWeChat"),
                        systemFallback: "message.fill",
                        tint: Color(red: 0.15, green: 0.76, blue: 0.34),
                        action: actions.onShareWeChat
                    )
                }
                if actions.qqInstalled {
                    ShareDestButton(
                        title: "QQ好友",
                        icon: appIcon(bundleId: "com.tencent.qq"),
                        systemFallback: "person.crop.circle.fill",
                        tint: Color(red: 0.15, green: 0.55, blue: 1.0),
                        action: actions.onShareQQ
                    )
                }
                ShareDestButton(
                    title: "隔空投送",
                    icon: nil,
                    systemFallback: "antenna.radiowaves.left.and.right",
                    tint: IBTheme.ink,
                    action: actions.onAirDrop
                )
                ShareDestButton(
                    title: "复制文件",
                    icon: nil,
                    systemFallback: "link",
                    tint: IBTheme.ink,
                    action: actions.onCopy
                )
                ShareDestButton(
                    title: "更多",
                    icon: nil,
                    systemFallback: "ellipsis",
                    tint: IBTheme.ink,
                    action: actions.onMore
                )
            }
        }
    }

    private var convertSection: some View {
        Button(action: actions.onConvert) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(IBTheme.ink)
                    .frame(width: 28, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(IBTheme.navSelected)
                    )
                VStack(alignment: .leading, spacing: 1) {
                    Text(session.isEmpty ? "格式转换" : "转换这 \(session.items.count) 项")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(IBTheme.ink)
                    Text("用本机 FFmpeg 转换视频、音频或图片")
                        .font(.system(size: 11))
                        .foregroundStyle(IBTheme.inkSecondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(IBTheme.inkTertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(IBTheme.card)
                    .shadow(color: Color.black.opacity(0.04), radius: 8, y: 2)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(IBTheme.border, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private var helpRow: some View {
        Button(action: actions.onHelp) {
            HStack(spacing: 4) {
                Image(systemName: "info.circle")
                Text("使用说明")
            }
            .font(.system(size: 11))
            .foregroundStyle(IBTheme.inkTertiary)
        }
        .buttonStyle(.plain)
        .padding(.top, 10)
        .frame(maxWidth: .infinity)
    }

    private var panelBackground: some View {
        ZStack {
            IBTheme.page
            IBTheme.pageMint.opacity(0.45)
        }
    }

    private func cardIconButton(systemName: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(IBTheme.inkSecondary)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(IBTheme.card)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(IBTheme.border, lineWidth: 1)
                        )
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func appIcon(bundleId: String) -> NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) else {
            return nil
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    private func loadDroppedProviders(_ providers: [NSItemProvider]) {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let url: URL? = {
                        if let url = item as? URL { return url }
                        if let data = item as? Data, let s = String(data: data, encoding: .utf8) {
                            return URL(string: s)
                        }
                        return nil
                    }()
                    guard let url else { return }
                    DispatchQueue.main.async {
                        session.add([url])
                        session.generateThumbnails { }
                    }
                }
            }
        }
    }
}

struct ThumbnailCard: View {
    @ObservedObject var item: TransferItem

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(IBTheme.card)
            if let thumb = item.thumbnail {
                Image(nsImage: thumb)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(8)
            } else {
                Image(nsImage: NSWorkspace.shared.icon(forFile: item.url.isFileURL ? item.url.path : "/"))
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .padding(24)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(IBTheme.border, lineWidth: 1)
        )
    }
}

struct ShareDestButton: View {
    let title: String
    let icon: NSImage?
    let systemFallback: String
    var symbolOverride: String? = nil
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(IBTheme.card)
                        .shadow(color: Color.black.opacity(0.06), radius: 4, y: 2)
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(IBTheme.border, lineWidth: 1)
                    if let icon {
                        Image(nsImage: icon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 32, height: 32)
                    } else {
                        Image(systemName: symbolOverride ?? systemFallback)
                            .font(.system(size: 18, weight: .regular))
                            .foregroundStyle(tint)
                    }
                }
                .frame(width: 56, height: 56)
                Text(title)
                    .font(.system(size: 10.5))
                    .foregroundStyle(IBTheme.inkSecondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
    }
}
