import AppKit
import SwiftUI

// MARK: - 歌词控制器

final class LyricsController: NSObject {
    static let shared = LyricsController()

    private var statusItem: NSStatusItem?
    private var menuBarView: MenuBarLyricsView?
    private var menuBarMarquee: NSView?
    private var desktopPanel: NSPanel?
    private var desktopHost: NSHostingView<DesktopLyricsView>?
    private var desktopKaraoke: DesktopKaraokeView?

    private var lyrics: SongLyrics?
    private var lastTrackId: String?
    private var searchToken = UUID()
    private var displayTimer: Timer?
    private var currentIndex: Int?
    private var statusText = ""

    private override init() {
        super.init()
    }

    func installStatusItem() {
        // 必须在箭头之后、分隔符之前创建，这样歌词会夹在两者中间，收起图标时仍可见
        let item = NSStatusBar.system.statusItem(withLength: SettingsModel.menuBarLyricsWidth)
        // 新名字，避免旧的 Item-0 位置把歌词挤到分隔符左侧（收起后就看不见）
        item.autosaveName = "IconBarLyrics2"
        if let button = item.button {
            button.title = ""
            button.image = nil
            button.imagePosition = .noImage
            // macOS 26+ 菜单栏显示的是状态栏条目截图，必须用 LyricsX 的
            // MenuBarMarqueeLabel（NSControl + NSTextFieldCell）才会跟着刷新。
            if #available(macOS 26, *) {
                let label = MenuBarMarqueeLabel(frame: button.bounds)
                label.autoresizingMask = [.width, .height]
                button.addSubview(label)
                menuBarMarquee = label
            } else {
                let view = MenuBarLyricsView(frame: button.bounds)
                view.autoresizingMask = [.width, .height]
                button.addSubview(view)
                menuBarView = view
            }
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
        applyVisibility()
        DispatchQueue.main.async { [weak self] in
            self?.applyVisibility()
        }
    }

    func start() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(settingsChanged),
            name: .iconBarLyricsSettingsDidChange,
            object: nil
        )
        AppleMusicMonitor.shared.onChange = { [weak self] playback in
            self?.handle(playback)
        }
        AppleMusicMonitor.shared.start()
        startDisplayTimer()
        applyVisibility()
        handle(AppleMusicMonitor.shared.playback)
    }

    @objc private func settingsChanged() {
        applyVisibility()
        updateDesktopAppearance()
        refreshDesktop()
        refreshMenuBar()
    }

    private func applyVisibility() {
        statusItem?.isVisible = SettingsModel.showMenuBarLyrics
        if SettingsModel.showDesktopLyrics {
            showDesktopPanelIfNeeded()
        } else {
            desktopPanel?.orderOut(nil)
        }
    }

    private func startDisplayTimer() {
        displayTimer?.invalidate()
        let timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(timer, forMode: .common)
        displayTimer = timer
    }

    private func handle(_ playback: MusicPlayback) {
        if AppleMusicMonitor.shared.permissionDenied {
            lyrics = nil
            lastTrackId = nil
            statusText = AppleMusicMonitor.shared.statusHint ?? "点击以允许访问 Apple Music"
            currentIndex = nil
            refreshMenuBar()
            refreshDesktop()
            return
        }

        guard let track = playback.track else {
            lyrics = nil
            lastTrackId = nil
            statusText = AppleMusicMonitor.shared.statusHint ?? ""
            currentIndex = nil
            refreshMenuBar()
            refreshDesktop()
            return
        }

        if track.id != lastTrackId {
            lastTrackId = track.id
            lyrics = nil
            currentIndex = nil
            statusText = Self.trackDisplayName(track)
            refreshMenuBar()
            refreshDesktop()
            let token = UUID()
            searchToken = token
            LyricsService.search(for: track) { [weak self] result in
                guard let self, self.searchToken == token, self.lastTrackId == track.id else { return }
                self.lyrics = result
                if result == nil {
                    self.statusText = Self.trackDisplayName(track)
                }
                self.tick()
            }
        } else {
            tick()
        }
    }

    private func tick() {
        let playback = AppleMusicMonitor.shared.playback
        guard let track = playback.track else { return }
        let position = playback.estimatedPosition() + SettingsModel.lyricsOffset
        if let lyrics, let index = Self.sungLineIndex(in: lyrics, at: position) {
            let line = lyrics.lines[index].text
            if currentIndex != index || statusText != line {
                currentIndex = index
                statusText = line
                refreshMenuBar()
                refreshDesktop()
            } else {
                desktopKaraoke?.updateProgress(
                    position: position,
                    isPlaying: playback.isPlaying
                )
            }
        } else {
            let fallback = Self.trackDisplayName(track)
            if currentIndex != nil || statusText != fallback {
                currentIndex = nil
                statusText = fallback
                refreshMenuBar()
                refreshDesktop()
            }
        }
    }

    /// 还没到第一句开始时间时返回 nil，状态栏改显示歌名；不改动 lineIndex，以免影响其他判断。
    private static func sungLineIndex(in lyrics: SongLyrics, at position: TimeInterval) -> Int? {
        guard let first = lyrics.lines.first else { return nil }
        if position < first.time { return nil }
        return lyrics.lineIndex(at: position)
    }

    private static func trackDisplayName(_ track: MusicTrackInfo) -> String {
        let title = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty { return artist }
        if artist.isEmpty { return title }
        return "\(title) - \(artist)"
    }

    /// 当前这句歌词还要唱多久，给菜单栏跑马灯和桌面逐字高亮用。
    private func currentLineDuration(from position: TimeInterval? = nil) -> TimeInterval {
        guard let lyrics, let index = currentIndex, lyrics.lines.indices.contains(index) else {
            return 5
        }
        let start = lyrics.lines[index].time
        let end: TimeInterval
        if index + 1 < lyrics.lines.count {
            end = lyrics.lines[index + 1].time
        } else if lyrics.lines[index].time > 0, let duration = AppleMusicMonitor.shared.playback.track?.duration, duration > start {
            end = duration
        } else {
            end = start + 5
        }
        let pos = position ?? start
        return max(0.4, end - max(start, pos))
    }

    private func refreshMenuBar() {
        let text = displayLine()
        let layout = MenuBarLyricLayout.fit(text, maxWidth: SettingsModel.menuBarLyricsWidth)
        if SettingsModel.showMenuBarLyrics, let item = statusItem {
            item.length = SettingsModel.menuBarLyricsWidth
        }
        if let button = statusItem?.button {
            menuBarView?.frame = button.bounds
            menuBarMarquee?.frame = button.bounds
            button.toolTip = text.isEmpty ? "状态栏歌词" : text
        }
        menuBarView?.setText(layout.string, font: layout.font, wrapped: layout.isWrapped)
        if #available(macOS 26, *), let label = menuBarMarquee as? MenuBarMarqueeLabel {
            if !layout.string.isEmpty {
                label.setLyricString(
                    layout.string,
                    font: layout.font,
                    wrapped: layout.isWrapped,
                    lineDisplayTime: currentLineDuration()
                )
            }
            label.setPlaybackPaused(!AppleMusicMonitor.shared.playback.isPlaying)
        }
    }

    private func displayLine() -> String {
        if !SettingsModel.showMenuBarLyrics { return "" }
        return statusText
    }

    private func refreshDesktop() {
        guard SettingsModel.showDesktopLyrics else { return }
        let playback = AppleMusicMonitor.shared.playback
        var previous = ""
        var current = statusText
        var next = ""
        var translation: String?
        if let lyrics, let index = currentIndex, lyrics.lines.indices.contains(index) {
            current = lyrics.lines[index].text
            translation = lyrics.lines[index].translation
            if index > 0 { previous = lyrics.lines[index - 1].text }
            if index + 1 < lyrics.lines.count { next = lyrics.lines[index + 1].text }
        } else if playback.track == nil {
            current = ""
        }
        showDesktopPanelIfNeeded()
        let playbackPosition = playback.estimatedPosition() + SettingsModel.lyricsOffset
        let lineStart = (lyrics != nil && currentIndex != nil && lyrics!.lines.indices.contains(currentIndex!)) ? lyrics!.lines[currentIndex!].time : 0
        var lineEnd = lineStart + currentLineDuration(from: lineStart)
        if let lyrics, let index = currentIndex, index + 1 < lyrics.lines.count {
            lineEnd = lyrics.lines[index + 1].time
        }
        desktopKaraoke?.apply(
            previous: previous,
            current: current,
            translation: translation ?? "",
            next: next,
            fontSize: SettingsModel.desktopLyricsFontSize,
            color: SettingsModel.desktopLyricsColor,
            lineStart: lineStart,
            lineEnd: lineEnd,
            position: playbackPosition,
            isPlaying: playback.isPlaying,
            hidden: current.isEmpty
        )
        desktopHost?.rootView = DesktopLyricsView(
            previous: previous,
            current: current,
            translation: translation ?? "",
            next: next,
            fontSize: SettingsModel.desktopLyricsFontSize,
            color: Color(nsColor: SettingsModel.desktopLyricsColor),
            hidden: current.isEmpty,
            backgroundEnabled: SettingsModel.desktopLyricsBackgroundEnabled,
            backgroundColor: Color(nsColor: SettingsModel.desktopLyricsBackgroundColor),
            backgroundOpacity: SettingsModel.desktopLyricsBackgroundOpacity,
            shadowEnabled: SettingsModel.desktopLyricsShadowEnabled,
            shadowColor: Color(nsColor: SettingsModel.desktopLyricsShadowColor),
            shadowBlur: SettingsModel.desktopLyricsShadowBlur,
            shadowOpacity: SettingsModel.desktopLyricsShadowOpacity
        )
        desktopPanel?.ignoresMouseEvents = SettingsModel.desktopLyricsLocked
        desktopPanel?.isMovableByWindowBackground = !SettingsModel.desktopLyricsLocked
    }

    private func showDesktopPanelIfNeeded() {
        if desktopPanel == nil {
            desktopPanel = makeDesktopPanel()
        }
        if desktopPanel?.isVisible != true {
            desktopPanel?.orderFrontRegardless()
        }
        syncDesktopPanelSize()
        clampDesktopPanelToScreen()
    }

    private func clampDesktopPanelToScreen() {
        guard let panel = desktopPanel else { return }
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }
        let frame = panel.frame
        let intersects = screens.contains { $0.visibleFrame.intersects(frame) }
        if intersects, screens.contains(where: { $0.visibleFrame.contains(NSPoint(x: frame.midX, y: frame.midY)) }) {
            return
        }
        let screen = panel.screen ?? NSScreen.main ?? screens[0]
        var next = frame
        let visible = screen.visibleFrame
        if next.width > visible.width {
            next.size.width = visible.width
        }
        next.origin.x = min(max(next.origin.x, visible.minX), visible.maxX - next.width)
        next.origin.y = min(max(next.origin.y, visible.minY), visible.maxY - next.height)
        // 若完全跑出屏幕，回到主屏底部居中
        if !visible.intersects(next) {
            next.origin.x = visible.midX - next.width / 2
            next.origin.y = visible.minY + 80
        }
        panel.setFrame(next, display: true)
    }

    private func makeDesktopPanel() -> NSPanel {
        let size = NSSize(width: 720, height: 140)
        let panel = LyricsDesktopPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.statusWindow)))
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isMovableByWindowBackground = !SettingsModel.desktopLyricsLocked
        panel.ignoresMouseEvents = SettingsModel.desktopLyricsLocked
        panel.isReleasedWhenClosed = false

        let karaoke = DesktopKaraokeView(frame: NSRect(origin: .zero, size: size))
        karaoke.autoresizingMask = [.width, .height]
        panel.contentView = karaoke
        desktopKaraoke = karaoke

        if let saved = SettingsModel.desktopLyricsOrigin {
            panel.setFrameOrigin(saved)
        } else if let screen = NSScreen.main {
            let visible = screen.visibleFrame
            let x = visible.midX - size.width / 2
            let y = visible.minY + 80
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }
        panel.delegate = self
        DispatchQueue.main.async { [weak self] in
            self?.clampDesktopPanelToScreen()
        }
        return panel
    }

    private func updateDesktopAppearance() {
        desktopPanel?.ignoresMouseEvents = SettingsModel.desktopLyricsLocked
        desktopPanel?.isMovableByWindowBackground = !SettingsModel.desktopLyricsLocked
        syncDesktopPanelSize()
    }

    private func syncDesktopPanelSize() {
        guard let panel = desktopPanel else { return }
        let bleed: CGFloat = SettingsModel.desktopLyricsShadowEnabled
            ? ceil(SettingsModel.desktopLyricsShadowBlur * 2) + 2
            : 0
        let height = max(140, 120 + max(16, bleed) * 2)
        var frame = panel.frame
        guard abs(frame.height - height) > 0.5 else { return }
        let midY = frame.midY
        frame.size.height = height
        frame.origin.y = midY - height / 2
        panel.setFrame(frame, display: true)
        clampDesktopPanelToScreen()
    }

    @objc private func statusItemClicked(_ sender: AnyObject?) {
        if AppleMusicMonitor.shared.permissionDenied {
            AppleMusicMonitor.shared.refresh()
        }
        showLyricsMenu()
    }

    private func showLyricsMenu() {
        let menu = NSMenu()
        if let track = AppleMusicMonitor.shared.playback.track {
            let info = NSMenuItem(title: "\(track.title) — \(track.artist)", action: nil, keyEquivalent: "")
            info.isEnabled = false
            menu.addItem(info)
            if let source = lyrics?.source {
                let src = NSMenuItem(title: "歌词来源：\(source)", action: nil, keyEquivalent: "")
                src.isEnabled = false
                menu.addItem(src)
            }
            menu.addItem(.separator())
        } else if AppleMusicMonitor.shared.permissionDenied {
            let item = NSMenuItem(title: "未获得 Apple Music 访问权限", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
            let grant = NSMenuItem(title: "打开系统设置以授权", action: #selector(openAutomationSettings), keyEquivalent: "")
            grant.target = self
            menu.addItem(grant)
            menu.addItem(.separator())
        } else {
            let item = NSMenuItem(title: "当前没有在 Apple Music 中播放", action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
            menu.addItem(.separator())
        }

        let earlier = NSMenuItem(title: "歌词提前 0.5 秒", action: #selector(nudgeOffsetEarlier), keyEquivalent: "")
        earlier.target = self
        menu.addItem(earlier)
        let later = NSMenuItem(title: "歌词推迟 0.5 秒", action: #selector(nudgeOffsetLater), keyEquivalent: "")
        later.target = self
        menu.addItem(later)
        let reset = NSMenuItem(title: "重置歌词偏移", action: #selector(resetOffset), keyEquivalent: "")
        reset.target = self
        menu.addItem(reset)

        menu.addItem(.separator())
        let research = NSMenuItem(title: "重新搜索歌词", action: #selector(researchLyrics), keyEquivalent: "")
        research.target = self
        menu.addItem(research)

        let menuBar = NSMenuItem(title: "状态栏歌词", action: #selector(toggleMenuBar), keyEquivalent: "")
        menuBar.state = SettingsModel.showMenuBarLyrics ? .on : .off
        menuBar.target = self
        menu.addItem(menuBar)

        let desktop = NSMenuItem(title: "桌面歌词", action: #selector(toggleDesktop), keyEquivalent: "")
        desktop.state = SettingsModel.showDesktopLyrics ? .on : .off
        desktop.target = self
        menu.addItem(desktop)

        let lock = NSMenuItem(title: "锁定桌面歌词", action: #selector(toggleLock), keyEquivalent: "")
        lock.state = SettingsModel.desktopLyricsLocked ? .on : .off
        lock.target = self
        menu.addItem(lock)

        statusItem?.menu = menu
        statusItem?.button?.performClick(nil)
        DispatchQueue.main.async { [weak self] in
            self?.statusItem?.menu = nil
        }
    }

    @objc private func nudgeOffsetEarlier() {
        SettingsModel.lyricsOffset -= 0.5
    }

    @objc private func nudgeOffsetLater() {
        SettingsModel.lyricsOffset += 0.5
    }

    @objc private func resetOffset() {
        SettingsModel.lyricsOffset = 0
    }

    @objc private func researchLyrics() {
        lastTrackId = nil
        handle(AppleMusicMonitor.shared.playback)
    }

    @objc private func openAutomationSettings() {
        let urls = [
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Automation",
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
        ]
        for raw in urls {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    @objc func toggleMenuBar() {
        SettingsModel.showMenuBarLyrics.toggle()
    }

    @objc func toggleDesktop() {
        SettingsModel.showDesktopLyrics.toggle()
    }

    @objc func toggleLock() {
        SettingsModel.desktopLyricsLocked.toggle()
    }
}

extension LyricsController: NSWindowDelegate {
    func windowDidMove(_ notification: Notification) {
        if let origin = desktopPanel?.frame.origin {
            SettingsModel.desktopLyricsOrigin = origin
        }
    }
}

// MARK: - 状态栏歌词视图

/// 状态栏歌词排版：按内容收窄宽度；特别长的一句拆成两行，短句不硬拆。
enum MenuBarLyricLayout {
    static let singleLineFont = NSFont.systemFont(ofSize: 12, weight: .medium)
    static let wrappedFont = NSFont.systemFont(ofSize: 10, weight: .medium)
    static let padding: CGFloat = 8
    static let minWidth: CGFloat = 36
    static let wrappedLineHeight: CGFloat = 11

    struct Result {
        let string: String
        let font: NSFont
        let width: CGFloat
        let isWrapped: Bool
    }

    static func fit(_ text: String, maxWidth: CGFloat) -> Result {
        let trimmed = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
        let cap = max(SettingsModel.menuBarLyricsWidthRange.lowerBound, maxWidth)
        let inner = max(20, cap - padding)

        guard !trimmed.isEmpty else {
            return Result(string: "", font: singleLineFont, width: cap, isWrapped: false)
        }

        let singleWidth = measure(trimmed, font: singleLineFont, wrapped: false).width
        // 占位固定为设置宽度。单行放得下或只是稍微超出时不收缩、不换行，超出部分向右滚动。
        // 大约超过两行容量才拆成两行，两行时宽度仍保持固定。
        if singleWidth <= inner * 2 {
            return Result(string: trimmed, font: singleLineFont, width: cap, isWrapped: false)
        }

        if let (first, second) = bestSplit(trimmed, maxLineWidth: inner) {
            let display = "\(first)\n\(second)"
            return Result(string: display, font: wrappedFont, width: cap, isWrapped: true)
        }

        return Result(string: trimmed, font: singleLineFont, width: cap, isWrapped: false)
    }

    static func attributes(font: NSFont, wrapped: Bool) -> [NSAttributedString.Key: Any] {
        [
            .font: font,
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: paragraphStyle(wrapped: wrapped)
        ]
    }

    static func paragraphStyle(wrapped: Bool) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.alignment = .left
        style.lineBreakMode = .byClipping
        if wrapped {
            style.minimumLineHeight = wrappedLineHeight
            style.maximumLineHeight = wrappedLineHeight
            style.lineSpacing = 0
        }
        return style
    }

    static func measure(_ text: String, font: NSFont, wrapped: Bool) -> CGSize {
        let attributed = NSAttributedString(string: text, attributes: attributes(font: font, wrapped: wrapped))
        let bounds = attributed.boundingRect(
            with: NSSize(width: 10_000, height: 64),
            options: [.usesLineFragmentOrigin, .usesFontLeading]
        )
        return CGSize(width: ceil(bounds.width), height: ceil(bounds.height))
    }

    private static func bestSplit(_ text: String, maxLineWidth: CGFloat) -> (String, String)? {
        let chars = Array(text)
        guard chars.count > 3 else { return nil }
        var best: (score: CGFloat, first: String, second: String)?
        for index in 0..<(chars.count - 1) {
            let first = String(chars[0...index]).trimmingCharacters(in: .whitespacesAndNewlines)
            let second = String(chars[(index + 1)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard first.count >= 2, second.count >= 2 else { continue }
            let width = max(
                measure(first, font: wrappedFont, wrapped: true).width,
                measure(second, font: wrappedFont, wrapped: true).width
            )
            var score = width
            if isPreferredBreak(chars[index]) { score -= 12 }
            if width <= maxLineWidth { score -= 1000 }
            if best == nil || score < best!.score {
                best = (score, first, second)
            }
        }
        return best.map { ($0.first, $0.second) }
    }

    private static func isPreferredBreak(_ character: Character) -> Bool {
        character.unicodeScalars.contains {
            CharacterSet.whitespacesAndNewlines.contains($0)
                || CharacterSet.punctuationCharacters.contains($0)
        }
    }
}

final class MenuBarLyricsView: NSView {
    private var text = ""
    private var font = MenuBarLyricLayout.singleLineFont
    private var wrapped = false
    private var offset: CGFloat = 0
    private var marqueeTimer: Timer?
    private var holdUntil: Date = .distantPast

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
    }

    func setText(_ newText: String, font newFont: NSFont = MenuBarLyricLayout.singleLineFont, wrapped newWrapped: Bool = false) {
        if text != newText || font != newFont || wrapped != newWrapped {
            text = newText
            font = newFont
            wrapped = newWrapped
            offset = 0
            holdUntil = Date().addingTimeInterval(1.0)
            needsDisplay = true
            startMarqueeIfNeeded()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let appearance = window?.effectiveAppearance ?? effectiveAppearance
        appearance.performAsCurrentDrawingAppearance {
            let attrs = MenuBarLyricLayout.attributes(font: font, wrapped: wrapped)
            let attributed = NSAttributedString(string: text, attributes: attrs)
            let size = MenuBarLyricLayout.measure(text, font: font, wrapped: wrapped)
            let y = ((bounds.height - size.height) / 2).rounded()
            let x: CGFloat = size.width <= bounds.width - 4 ? 2 : (2 - offset)
            attributed.draw(
                with: NSRect(x: x, y: y, width: max(size.width, 1), height: max(size.height, 1) + 1),
                options: [.usesLineFragmentOrigin, .usesFontLeading]
            )
        }
    }

    private func startMarqueeIfNeeded() {
        marqueeTimer?.invalidate()
        let timer = Timer(timeInterval: 0.03, repeats: true) { [weak self] _ in
            self?.tickMarquee()
        }
        RunLoop.main.add(timer, forMode: .common)
        marqueeTimer = timer
    }

    private func tickMarquee() {
        let width = MenuBarLyricLayout.measure(text, font: font, wrapped: wrapped).width
        let limit = bounds.width - 4
        guard width > limit else {
            if offset != 0 {
                offset = 0
                needsDisplay = true
            }
            return
        }
        if Date() < holdUntil { return }
        offset += 0.6
        if offset > width + 24 {
            offset = -4
            holdUntil = Date().addingTimeInterval(0.8)
        }
        needsDisplay = true
    }
}

// MARK: - 桌面歌词窗口

final class LyricsDesktopPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}



// MARK: - 桌面卡拉 OK 歌词（逐字高亮，跟随播放进度）

final class DesktopKaraokeView: NSView {
    private let previousField = DesktopKaraokeView.makeLabel(weight: .regular)
    private let currentField = DesktopKaraokeView.makeLabel(weight: .semibold)
    private let translationField = DesktopKaraokeView.makeLabel(weight: .regular)
    private let nextField = DesktopKaraokeView.makeLabel(weight: .regular)
    private let progressLayer = CALayer()
    private let backgroundLayer = CALayer()
    private var lineStart: TimeInterval = 0
    private var lineEnd: TimeInterval = 0
    private var lastCurrent = ""

    override var isOpaque: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.backgroundColor = NSColor.clear.cgColor
        if #available(macOS 14.0, *) {
            clipsToBounds = false
        }
        backgroundLayer.masksToBounds = true
        backgroundLayer.cornerRadius = 14
        if #available(macOS 10.15, *) {
            backgroundLayer.cornerCurve = .continuous
        }
        backgroundLayer.isHidden = true
        layer?.insertSublayer(backgroundLayer, at: 0)
        for field in [previousField, currentField, translationField, nextField] {
            field.wantsLayer = true
            field.layer?.masksToBounds = false
            field.layer?.backgroundColor = NSColor.clear.cgColor
            if #available(macOS 14.0, *) {
                field.clipsToBounds = false
            }
            addSubview(field)
        }
        progressLayer.masksToBounds = true
        currentField.wantsLayer = true
        currentField.layer?.masksToBounds = false
        currentField.layer?.addSublayer(progressLayer)
        applyAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private static func makeLabel(weight: NSFont.Weight) -> NSTextField {
        let field = NSTextField(labelWithString: "")
        field.alignment = .center
        field.lineBreakMode = .byTruncatingTail
        field.maximumNumberOfLines = 2
        field.backgroundColor = .clear
        field.isBezeled = false
        field.drawsBackground = false
        field.font = .systemFont(ofSize: 28, weight: weight)
        return field
    }

    private var appearancePadding: CGFloat {
        let shadowBleed: CGFloat = SettingsModel.desktopLyricsShadowEnabled
            ? ceil(SettingsModel.desktopLyricsShadowBlur * 2) + 2
            : 0
        return max(12, shadowBleed)
    }

    override func layout() {
        super.layout()
        applyBackgroundFrame()
        let padding = appearancePadding
        let insetX = max(16, padding + 8)
        let insetY = padding
        let width = max(0, bounds.width - insetX * 2)
        let midY = bounds.midY
        currentField.frame = NSRect(x: insetX, y: midY - 16, width: width, height: 36)
        previousField.frame = NSRect(x: insetX, y: currentField.frame.maxY + 4, width: width, height: 24)
        translationField.frame = NSRect(x: insetX, y: currentField.frame.minY - 24, width: width, height: 22)
        nextField.frame = NSRect(x: insetX, y: translationField.isHidden ? currentField.frame.minY - 24 : translationField.frame.minY - 22, width: width, height: 24)
        if previousField.frame.maxY > bounds.height - insetY {
            let delta = previousField.frame.maxY - (bounds.height - insetY)
            previousField.frame.origin.y -= delta
        }
        if nextField.frame.minY < insetY {
            nextField.frame.origin.y = insetY
        }
        updateProgressLayerFrame()
    }

    func apply(
        previous: String,
        current: String,
        translation: String,
        next: String,
        fontSize: CGFloat,
        color: NSColor,
        lineStart: TimeInterval,
        lineEnd: TimeInterval,
        position: TimeInterval,
        isPlaying: Bool,
        hidden: Bool
    ) {
        alphaValue = hidden ? 0 : 1
        previousField.stringValue = previous
        currentField.stringValue = current
        translationField.stringValue = translation
        translationField.isHidden = translation.isEmpty
        nextField.stringValue = next

        previousField.font = .systemFont(ofSize: fontSize * 0.62, weight: .regular)
        currentField.font = .systemFont(ofSize: fontSize, weight: .semibold)
        translationField.font = .systemFont(ofSize: fontSize * 0.58, weight: .regular)
        nextField.font = .systemFont(ofSize: fontSize * 0.62, weight: .regular)

        previousField.textColor = color.withAlphaComponent(0.45)
        currentField.textColor = color
        translationField.textColor = color.withAlphaComponent(0.8)
        nextField.textColor = color.withAlphaComponent(0.45)

        applyAppearance()

        self.lineStart = lineStart
        self.lineEnd = max(lineEnd, lineStart + 0.4)
        needsLayout = true
        layoutSubtreeIfNeeded()

        let lineChanged = current != lastCurrent
        lastCurrent = current
        startProgress(from: position, isPlaying: isPlaying, restart: lineChanged)
    }

    private func applyAppearance() {
        applyBackground()
        for field in [previousField, currentField, translationField, nextField] {
            applyTextShadow(to: field)
        }
    }

    private func applyBackground() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if SettingsModel.desktopLyricsBackgroundEnabled {
            let color = SettingsModel.desktopLyricsBackgroundColor.usingColorSpace(.sRGB)
                ?? SettingsModel.desktopLyricsBackgroundColor
            backgroundLayer.isHidden = false
            backgroundLayer.backgroundColor = color.withAlphaComponent(CGFloat(SettingsModel.desktopLyricsBackgroundOpacity)).cgColor
            backgroundLayer.cornerRadius = 14
            applyBackgroundFrame()
        } else {
            backgroundLayer.isHidden = true
            backgroundLayer.backgroundColor = nil
            backgroundLayer.frame = .zero
        }
        CATransaction.commit()
    }

    private func applyBackgroundFrame() {
        guard !backgroundLayer.isHidden else { return }
        let inset = min(12, appearancePadding)
        backgroundLayer.frame = bounds.insetBy(dx: inset, dy: inset)
        backgroundLayer.contentsScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    }

    private func applyTextShadow(to field: NSTextField) {
        field.wantsLayer = true
        field.layer?.masksToBounds = false
        field.layer?.backgroundColor = NSColor.clear.cgColor
        if SettingsModel.desktopLyricsShadowEnabled {
            let color = SettingsModel.desktopLyricsShadowColor.usingColorSpace(.sRGB)
                ?? SettingsModel.desktopLyricsShadowColor
            field.layer?.shadowColor = color.cgColor
            field.layer?.shadowOpacity = Float(SettingsModel.desktopLyricsShadowOpacity)
            field.layer?.shadowRadius = SettingsModel.desktopLyricsShadowBlur
            field.layer?.shadowOffset = CGSize(width: 0, height: -1)
            field.layer?.shadowPath = nil
        } else {
            field.layer?.shadowOpacity = 0
            field.layer?.shadowRadius = 0
            field.layer?.shadowOffset = .zero
            field.layer?.shadowColor = nil
            field.layer?.shadowPath = nil
        }
    }

    func updateProgress(position: TimeInterval, isPlaying: Bool) {
        if !isPlaying {
            progressLayer.removeAnimation(forKey: "karaoke")
            setProgress(progressValue(at: position), animated: false)
        }
    }

    private func startProgress(from position: TimeInterval, isPlaying: Bool, restart: Bool) {
        let start = progressValue(at: position)
        progressLayer.removeAnimation(forKey: "karaoke")
        setProgress(start, animated: false)
        guard isPlaying, start < 0.999 else { return }
        let remaining = max(0.05, lineEnd - max(position, lineStart))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        updateProgressLayerFrame()
        CATransaction.commit()
        let animation = CABasicAnimation(keyPath: "bounds.size.width")
        animation.fromValue = progressLayer.bounds.width
        animation.toValue = max(progressLayer.bounds.height, currentField.bounds.width)
        animation.duration = remaining
        animation.timingFunction = CAMediaTimingFunction(name: .linear)
        animation.fillMode = .forwards
        animation.isRemovedOnCompletion = false
        progressLayer.add(animation, forKey: "karaoke")
        _ = restart
    }

    private func progressValue(at position: TimeInterval) -> CGFloat {
        let span = max(0.4, lineEnd - lineStart)
        return CGFloat(min(1, max(0, (position - lineStart) / span)))
    }

    private func setProgress(_ value: CGFloat, animated: Bool) {
        CATransaction.begin()
        if !animated { CATransaction.setDisableActions(true) }
        updateProgressLayerFrame(progress: value)
        CATransaction.commit()
    }

    private func updateProgressLayerFrame(progress: CGFloat? = nil) {
        currentField.layoutSubtreeIfNeeded()
        let bounds = currentField.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        // 用文字做遮罩，颜色从左向右扫过当前句，类似 LyricsX 的 KaraokeLabel。
        let mask = CALayer()
        let image = NSImage(size: bounds.size, flipped: false) { [weak self] _ in
            guard let self else { return false }
            self.currentField.cell?.drawInterior(withFrame: bounds, in: self.currentField)
            return true
        }
        mask.contents = image
        mask.frame = bounds
        mask.contentsScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        progressLayer.mask = mask
        progressLayer.backgroundColor = (currentField.textColor ?? .white).withAlphaComponent(0.95).cgColor
        progressLayer.anchorPoint = CGPoint(x: 0, y: 0.5)
        let width: CGFloat
        if let progress {
            width = max(1, bounds.width * progress)
        } else if progressLayer.animation(forKey: "karaoke") == nil {
            width = max(1, bounds.width * progressValue(at: lineStart))
        } else {
            width = progressLayer.bounds.width
        }
        progressLayer.bounds = CGRect(x: 0, y: 0, width: width, height: bounds.height)
        progressLayer.position = CGPoint(x: 0, y: bounds.midY)
    }
}


struct DesktopLyricsView: View {
    let previous: String
    let current: String
    let translation: String
    let next: String
    let fontSize: CGFloat
    let color: Color
    let hidden: Bool
    var backgroundEnabled: Bool = false
    var backgroundColor: Color = .black
    var backgroundOpacity: Double = 0.45
    var shadowEnabled: Bool = true
    var shadowColor: Color = .black
    var shadowBlur: CGFloat = 3
    var shadowOpacity: Double = 0.75

    private var lyricShadowColor: Color {
        shadowEnabled ? shadowColor.opacity(shadowOpacity) : .clear
    }

    private var lyricShadowRadius: CGFloat {
        shadowEnabled ? shadowBlur : 0
    }

    var body: some View {
        VStack(spacing: 4) {
            Text(previous)
                .font(.system(size: fontSize * 0.62, weight: .regular))
                .foregroundColor(color.opacity(0.45))
                .shadow(color: lyricShadowColor, radius: lyricShadowRadius, x: 0, y: shadowEnabled ? 1 : 0)
                .lineLimit(1)
            Text(current)
                .font(.system(size: fontSize, weight: .semibold))
                .foregroundColor(color)
                .shadow(color: lyricShadowColor, radius: lyricShadowRadius, x: 0, y: shadowEnabled ? 1 : 0)
                .lineLimit(2)
                .multilineTextAlignment(.center)
            if !translation.isEmpty {
                Text(translation)
                    .font(.system(size: fontSize * 0.58, weight: .regular))
                    .foregroundColor(color.opacity(0.8))
                    .shadow(color: lyricShadowColor, radius: lyricShadowRadius, x: 0, y: shadowEnabled ? 1 : 0)
                    .lineLimit(1)
            }
            Text(next)
                .font(.system(size: fontSize * 0.62, weight: .regular))
                .foregroundColor(color.opacity(0.45))
                .shadow(color: lyricShadowColor, radius: lyricShadowRadius, x: 0, y: shadowEnabled ? 1 : 0)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(backgroundEnabled ? backgroundColor.opacity(backgroundOpacity) : Color.clear)
                .padding(8)
        )
        .opacity(hidden ? 0 : 1)
        .animation(.easeInOut(duration: 0.15), value: current)
    }
}
