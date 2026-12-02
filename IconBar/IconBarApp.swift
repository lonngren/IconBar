import SwiftUI
import AppKit
import ServiceManagement

// MARK: - 主入口
// IconBar —— 复刻 Hidden Bar 的「选择性隐藏」功能。
//
// 原理（macOS 超宽撑开法）：
// - 菜单栏有两个 item：箭头（靠右，可点击）和分隔符（箭头左侧）
// - 分隔符初始长度 20pt，几乎不可见
// - 点击箭头时，把分隔符长度撑大到 2×屏宽，把「分隔符左侧」的图标推出屏幕
// - 用户按住 ⌘ 拖拽图标，把想隐藏的图标拖到分隔符左侧、想显示的留在右侧
//
// 不需要辅助功能权限（不读取其他 App，纯粹靠 NSStatusItem.length 撑开）。

@main
struct IconBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
    }
}

// MARK: - AppDelegate
final class AppDelegate: NSObject, NSApplicationDelegate {

    // 箭头状态项（靠右，可点击切换）
    private var toggleItem: NSStatusItem!
    // 分隔符状态项（箭头左侧，撑开时把左边图标挤出屏幕）
    private var separatorItem: NSStatusItem!
    // 设置窗口
    private var settingsWindow: NSWindow?

    private var separatorLineView: StatusSeparatorView?

    // 展开（显示）时分隔符的窄长度
    // 最小取 2：0 会导致分隔符被排到错误位置（实测），2 能稳定驻留且空位最小
    private var expandedLength: CGFloat {
        SettingsModel.showSeparatorLine ? 12 : 2
    }

    // 当前是否处于「收起」（隐藏图标）状态
    private var isCollapsed: Bool {
        return separatorItem.length > expandedLength
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(separatorAppearanceDidChange),
            name: .iconBarSeparatorAppearanceDidChange,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(statusIconDidChange),
            name: .iconBarStatusIconDidChange,
            object: nil
        )
        setupStatusItems()
    }

    // MARK: - 创建状态栏 items
    private func setupStatusItems() {
        // 清掉旧版状态栏歌词可能留下的错误位置，避免被收起后挡在分隔符左侧
        let defaults = UserDefaults.standard
        for key in [
            "NSStatusItem Preferred Position Item-0",
            "NSStatusItem Preferred Position IconBarLyrics",
            "NSStatusItem Preferred Position IconBarSpacer"
        ] {
            defaults.removeObject(forKey: key)
        }

        // 1. 先创建箭头（后创建的靠左；这里先创建箭头让它靠右）
        toggleItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        toggleItem.autosaveName = "IconBarToggle"
        if let button = toggleItem.button {
            button.image = NSImage(
                systemSymbolName: "chevron.right.2",
                accessibilityDescription: "IconBar 显示/隐藏菜单栏图标"
            )
            button.imagePosition = .imageOnly
            button.target = self
            button.action = #selector(toggleCollapse(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }

        // 2. 再创建歌词项（夹在箭头和分隔符之间，收起图标时歌词仍可见）
        LyricsController.shared.installStatusItem()

        // 3. 最后创建分隔符（最左，撑开时把更左侧的图标挤出屏幕）
        separatorItem = NSStatusBar.system.statusItem(withLength: expandedLength)
        separatorItem.autosaveName = "IconBarSeparator"
        if let button = separatorItem.button {
            button.image = nil
            button.title = ""
            button.appearsDisabled = true
            let line = StatusSeparatorView(frame: button.bounds)
            line.autoresizingMask = [.width, .height]
            button.addSubview(line)
            separatorLineView = line
            button.target = self
            button.action = #selector(toggleClipboardHistory(_:))
            button.sendAction(on: [.leftMouseUp])
        }
        applySeparatorAppearance()

        // 默认展开状态（所有图标可见）
        updateIcon()

        ClipboardHistoryStore.shared.start()

        if let button = toggleItem.button {
            FlashTransferController.shared.start(
                anchorButton: button,
                restoreIcon: { [weak self] in self?.updateIcon() }
            )
        }

        LyricsController.shared.start()
    }

    // MARK: - 切换收起/展开
    @objc private func toggleCollapse(_ sender: AnyObject?) {
        // 右键 → 设置菜单
        if let event = NSApp.currentEvent,
           event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showSettingsMenu()
            return
        }

        // 左键 → 切换收起/展开
        if isCollapsed {
            expand()
        } else {
            collapse()
        }
    }

    private func collapse() {
        separatorItem.length = collapsedLength
        updateIcon()
    }

    private func expand() {
        separatorItem.length = expandedLength
        updateIcon()
    }

    // 收起时分隔符的宽度：覆盖最宽屏幕的 2 倍（封顶 10000，macOS 硬上限）
    private var collapsedLength: CGFloat {
        let screenWidth = NSScreen.screens.map { $0.frame.width }.max() ?? 1728
        return max(500, min(screenWidth * 2, 10_000))
    }

    // 根据状态更新箭头图标方向
    private func updateIcon() {
        toggleItem.button?.image = StatusIconStyle.current.image(collapsed: isCollapsed)
    }

    @objc private func statusIconDidChange(_ notification: Notification?) {
        updateIcon()
    }

    @objc private func separatorAppearanceDidChange(_ notification: Notification?) {
        applySeparatorAppearance()
    }

    private func applySeparatorAppearance() {
        let show = SettingsModel.showSeparatorLine
        separatorLineView?.showsLine = show
        separatorLineView?.needsDisplay = true
        if let button = separatorItem.button {
            button.appearsDisabled = !show
            button.isEnabled = show
            button.toolTip = show ? "剪贴板历史" : nil
        }
        if !isCollapsed {
            separatorItem.length = expandedLength
        }
    }

    // MARK: - 设置菜单
    private func showSettingsMenu() {
        let menu = NSMenu()

        let stateItem = NSMenuItem(
            title: isCollapsed ? "显示图标" : "隐藏图标",
            action: #selector(toggleCollapseFromMenu(_:)),
            keyEquivalent: "")
        stateItem.target = self
        menu.addItem(stateItem)

        menu.addItem(.separator())

        let settings = NSMenuItem(title: "设置…", action: #selector(showSettings(_:)), keyEquivalent: ",")
        settings.target = self
        menu.addItem(settings)

        let desktopLyrics = NSMenuItem(title: "桌面歌词", action: #selector(toggleDesktopLyrics(_:)), keyEquivalent: "")
        desktopLyrics.state = SettingsModel.showDesktopLyrics ? .on : .off
        desktopLyrics.target = self
        menu.addItem(desktopLyrics)

        let menuBarLyrics = NSMenuItem(title: "状态栏歌词", action: #selector(toggleMenuBarLyrics(_:)), keyEquivalent: "")
        menuBarLyrics.state = SettingsModel.showMenuBarLyrics ? .on : .off
        menuBarLyrics.target = self
        menu.addItem(menuBarLyrics)

        let help = NSMenuItem(title: "使用说明", action: #selector(showUsageGuide(_:)), keyEquivalent: "")
        help.target = self
        help.image = nil
        menu.addItem(help)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "退出", action: #selector(quit(_:)), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        toggleItem.menu = menu
        toggleItem.button?.performClick(nil)
        DispatchQueue.main.async { [weak self] in
            self?.toggleItem.menu = nil
        }
    }

    @objc private func toggleCollapseFromMenu(_ sender: AnyObject?) {
        if isCollapsed {
            expand()
        } else {
            collapse()
        }
    }

    @objc private func toggleDesktopLyrics(_ sender: AnyObject?) {
        SettingsModel.showDesktopLyrics.toggle()
    }

    @objc private func toggleMenuBarLyrics(_ sender: AnyObject?) {
        SettingsModel.showMenuBarLyrics.toggle()
    }

    @objc private func showUsageGuide(_ sender: AnyObject?) {
        let alert = NSAlert()
        alert.messageText = IconBarUsageGuide.title
        alert.informativeText = IconBarUsageGuide.alertText
        alert.alertStyle = .informational
        alert.addButton(withTitle: "好")
        alert.runModal()
    }

    @objc private func revealInFinder(_ sender: AnyObject?) {
        let path = Bundle.main.bundlePath
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    @objc private func quit(_ sender: AnyObject?) {
        NSApp.terminate(nil)
    }

    @objc private func toggleClipboardHistory(_ sender: AnyObject?) {
        guard SettingsModel.showSeparatorLine else { return }
        ClipboardHistoryController.shared.toggle(anchorItem: separatorItem)
    }

    // MARK: - 设置窗口
    @objc private func showSettings(_ sender: AnyObject?) {
        if settingsWindow == nil {
            let hosting = NSHostingController(rootView: SettingsView())
            let window = NSWindow(contentViewController: hosting)
            window.title = "设置"
            window.styleMask = [.titled, .closable]
            window.titleVisibility = .visible
            window.titlebarAppearsTransparent = false
            window.isMovableByWindowBackground = true
            window.backgroundColor = IBTheme.windowBackgroundNSColor
            window.setContentSize(NSSize(width: 700, height: 640))
            window.center()
            settingsWindow = window
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}


// MARK: - 状态栏图标样式

extension Notification.Name {
    static let iconBarStatusIconDidChange = Notification.Name("IconBarStatusIconDidChange")
}

enum StatusIconStyle: String, CaseIterable, Identifiable {
    case doubleChevron
    case singleChevron
    case boxed
    case capsule
    case barArrow

    var id: String { rawValue }

    var title: String {
        switch self {
        case .doubleChevron: return "双箭头"
        case .singleChevron: return "单箭头"
        case .boxed: return "方框"
        case .capsule: return "胶囊"
        case .barArrow: return "栏杆"
        }
    }

    static let defaultsKey = "statusIconStyle"

    static var current: StatusIconStyle {
        get {
            if let raw = UserDefaults.standard.string(forKey: defaultsKey),
               let style = StatusIconStyle(rawValue: raw) {
                return style
            }
            return .doubleChevron
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey)
            NotificationCenter.default.post(name: .iconBarStatusIconDidChange, object: nil)
        }
    }

    func image(collapsed: Bool, size: CGFloat = 18) -> NSImage {
        let desc = collapsed ? "展开图标" : "收起图标"
        switch self {
        case .doubleChevron:
            return Self.symbol(collapsed ? "chevron.left.2" : "chevron.right.2", size: size, description: desc)
        case .singleChevron:
            return Self.symbol(collapsed ? "chevron.left" : "chevron.right", size: size, description: desc)
        default:
            let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { [self] rect in
                self.draw(in: rect, collapsed: collapsed)
                return true
            }
            image.isTemplate = true
            image.accessibilityDescription = desc
            return image
        }
    }

    private static func symbol(_ name: String, size: CGFloat, description: String) -> NSImage {
        let base = NSImage(systemSymbolName: name, accessibilityDescription: description) ?? NSImage()
        let config = NSImage.SymbolConfiguration(pointSize: max(11, size * 0.72), weight: .semibold)
        let image = base.withSymbolConfiguration(config) ?? base
        image.isTemplate = true
        return image
    }

    private func draw(in rect: NSRect, collapsed: Bool) {
        let left = collapsed
        switch self {
        case .doubleChevron, .singleChevron:
            break
        case .boxed:
            let box = NSBezierPath(roundedRect: rect.insetBy(dx: 1.2, dy: 1.2), xRadius: 3.2, yRadius: 3.2)
            box.lineWidth = 1.5
            NSColor.black.setStroke()
            box.stroke()
            strokeChevron(in: rect.insetBy(dx: 4.4, dy: 4.4), pointingLeft: left, lineWidth: 1.7)
        case .capsule:
            let capsuleRect = rect.insetBy(dx: 0.2, dy: 0.8)
            let capsule = NSBezierPath(roundedRect: capsuleRect, xRadius: capsuleRect.height / 2, yRadius: capsuleRect.height / 2)
            NSColor.black.withAlphaComponent(0.22).setFill()
            capsule.fill()
            strokeChevron(in: rect.insetBy(dx: 3.0, dy: 2.4), pointingLeft: left, lineWidth: 2.0)
        case .barArrow:
            NSColor.black.setFill()
            let barWidth: CGFloat = max(1.8, rect.width * 0.11)
            let padding: CGFloat = 2.4
            let barX = left ? rect.maxX - padding - barWidth : rect.minX + padding
            let bar = NSRect(x: barX, y: rect.minY + 3.2, width: barWidth, height: rect.height - 6.4)
            NSBezierPath(roundedRect: bar, xRadius: barWidth / 2, yRadius: barWidth / 2).fill()
            var chevronRect = rect.insetBy(dx: 3.2, dy: 3.4)
            if left {
                chevronRect.size.width -= barWidth
            } else {
                chevronRect.origin.x += barWidth
                chevronRect.size.width -= barWidth
            }
            strokeChevron(in: chevronRect, pointingLeft: left, lineWidth: 1.8)
        }
    }

    private func strokeChevron(in rect: NSRect, pointingLeft: Bool, lineWidth: CGFloat) {
        let path = NSBezierPath()
        path.lineWidth = lineWidth
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        let insetX = max(0.8, rect.width * 0.18)
        let insetY = max(0.8, rect.height * 0.16)
        if pointingLeft {
            path.move(to: NSPoint(x: rect.maxX - insetX, y: rect.minY + insetY))
            path.line(to: NSPoint(x: rect.minX + insetX, y: rect.midY))
            path.line(to: NSPoint(x: rect.maxX - insetX, y: rect.maxY - insetY))
        } else {
            path.move(to: NSPoint(x: rect.minX + insetX, y: rect.minY + insetY))
            path.line(to: NSPoint(x: rect.maxX - insetX, y: rect.midY))
            path.line(to: NSPoint(x: rect.minX + insetX, y: rect.maxY - insetY))
        }
        NSColor.black.setStroke()
        path.stroke()
    }

}

// MARK: - 设置界面
extension Notification.Name {
    static let iconBarSeparatorAppearanceDidChange = Notification.Name("IconBarSeparatorAppearanceDidChange")
    static let iconBarLyricsSettingsDidChange = Notification.Name("IconBarLyricsSettingsDidChange")
}

final class SettingsModel: ObservableObject {
    static let showSeparatorLineKey = "showSeparatorLine"

    static var showSeparatorLine: Bool {
        get {
            if UserDefaults.standard.object(forKey: showSeparatorLineKey) == nil {
                return true
            }
            return UserDefaults.standard.bool(forKey: showSeparatorLineKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: showSeparatorLineKey)
            NotificationCenter.default.post(name: .iconBarSeparatorAppearanceDidChange, object: nil)
        }
    }

    static let clipboardHistoryEnabledKey = "clipboardHistoryEnabled"
    static let clipboardHistoryLimitKey = "clipboardHistoryLimit"
    static let clipboardHistoryLimitRange = 10...50
    static let clipboardHistoryImageLimit = 10
    static let defaultClipboardHistoryLimit = 50
    static let clipboardHistoryAutoClearEnabledKey = "clipboardHistoryAutoClearEnabled"
    static let clipboardHistoryRetentionSecondsKey = "clipboardHistoryRetentionSeconds"

    static var clipboardHistoryEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: clipboardHistoryEnabledKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: clipboardHistoryEnabledKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: clipboardHistoryEnabledKey)
            ClipboardHistoryStore.shared.applyEnabledChange()
        }
    }

    static var clipboardHistoryLimit: Int {
        get {
            guard UserDefaults.standard.object(forKey: clipboardHistoryLimitKey) != nil else {
                return defaultClipboardHistoryLimit
            }
            let value = UserDefaults.standard.integer(forKey: clipboardHistoryLimitKey)
            let clamped = min(clipboardHistoryLimitRange.upperBound, max(clipboardHistoryLimitRange.lowerBound, value))
            if clamped != value {
                UserDefaults.standard.set(clamped, forKey: clipboardHistoryLimitKey)
            }
            return clamped
        }
        set {
            let value = min(clipboardHistoryLimitRange.upperBound, max(clipboardHistoryLimitRange.lowerBound, newValue))
            UserDefaults.standard.set(value, forKey: clipboardHistoryLimitKey)
            ClipboardHistoryStore.shared.applyLimit()
        }
    }

    static var clipboardHistoryAutoClearEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: clipboardHistoryAutoClearEnabledKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: clipboardHistoryAutoClearEnabledKey)
            ClipboardHistoryStore.shared.applyAutoClearSettings()
        }
    }

    static var clipboardHistoryRetentionSeconds: Int {
        get {
            guard UserDefaults.standard.object(forKey: clipboardHistoryRetentionSecondsKey) != nil else {
                return ClipboardHistoryRetention.defaultCase.rawValue
            }
            let stored = UserDefaults.standard.integer(forKey: clipboardHistoryRetentionSecondsKey)
            let resolved = ClipboardHistoryRetention.resolved(stored).rawValue
            if resolved != stored {
                UserDefaults.standard.set(resolved, forKey: clipboardHistoryRetentionSecondsKey)
            }
            return resolved
        }
        set {
            UserDefaults.standard.set(ClipboardHistoryRetention.resolved(newValue).rawValue, forKey: clipboardHistoryRetentionSecondsKey)
            ClipboardHistoryStore.shared.applyAutoClearSettings()
        }
    }

    static let showMenuBarLyricsKey = "showMenuBarLyrics"
    static let showDesktopLyricsKey = "showDesktopLyrics"
    static let desktopLyricsLockedKey = "desktopLyricsLocked"
    static let lyricsOffsetKey = "lyricsOffset"
    static let desktopLyricsFontSizeKey = "desktopLyricsFontSize"
    static let menuBarLyricsWidthKey = "menuBarLyricsWidth"
    static let desktopLyricsColorKey = "desktopLyricsColor"
    static let desktopLyricsOriginXKey = "desktopLyricsOriginX"
    static let desktopLyricsOriginYKey = "desktopLyricsOriginY"
    static let desktopLyricsBackgroundEnabledKey = "desktopLyricsBackgroundEnabled"
    static let desktopLyricsBackgroundColorKey = "desktopLyricsBackgroundColor"
    static let desktopLyricsBackgroundOpacityKey = "desktopLyricsBackgroundOpacity"
    static let desktopLyricsShadowEnabledKey = "desktopLyricsShadowEnabled"
    static let desktopLyricsShadowColorKey = "desktopLyricsShadowColor"
    static let desktopLyricsShadowBlurKey = "desktopLyricsShadowBlur"
    static let desktopLyricsShadowOpacityKey = "desktopLyricsShadowOpacity"

    private static func postLyricsChange() {
        NotificationCenter.default.post(name: .iconBarLyricsSettingsDidChange, object: nil)
    }

    static var showMenuBarLyrics: Bool {
        get {
            if UserDefaults.standard.object(forKey: showMenuBarLyricsKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: showMenuBarLyricsKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: showMenuBarLyricsKey)
            postLyricsChange()
        }
    }

    static var showDesktopLyrics: Bool {
        get {
            if UserDefaults.standard.object(forKey: showDesktopLyricsKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: showDesktopLyricsKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: showDesktopLyricsKey)
            postLyricsChange()
        }
    }

    static var desktopLyricsLocked: Bool {
        get { UserDefaults.standard.bool(forKey: desktopLyricsLockedKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: desktopLyricsLockedKey)
            postLyricsChange()
        }
    }

    static var lyricsOffset: Double {
        get { UserDefaults.standard.double(forKey: lyricsOffsetKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: lyricsOffsetKey)
            postLyricsChange()
        }
    }

    static var desktopLyricsFontSize: CGFloat {
        get {
            let value = UserDefaults.standard.double(forKey: desktopLyricsFontSizeKey)
            return value > 0 ? CGFloat(value) : 28
        }
        set {
            UserDefaults.standard.set(Double(newValue), forKey: desktopLyricsFontSizeKey)
            postLyricsChange()
        }
    }

    static let menuBarLyricsWidthRange: ClosedRange<CGFloat> = 80...180
    /// 「你知道我在等你吗?」在状态栏 12pt 字号下约 102pt，加上左右留白后的固定默认宽度。
    static let defaultMenuBarLyricsWidth: CGFloat = 110

    static var menuBarLyricsWidth: CGFloat {
        get {
            guard UserDefaults.standard.object(forKey: menuBarLyricsWidthKey) != nil else {
                return defaultMenuBarLyricsWidth
            }
            let value = UserDefaults.standard.double(forKey: menuBarLyricsWidthKey)
            let clamped = min(
                Double(menuBarLyricsWidthRange.upperBound),
                max(Double(menuBarLyricsWidthRange.lowerBound), value > 0 ? value : Double(defaultMenuBarLyricsWidth))
            )
            if clamped != value {
                UserDefaults.standard.set(clamped, forKey: menuBarLyricsWidthKey)
            }
            return CGFloat(clamped)
        }
        set {
            let value = min(menuBarLyricsWidthRange.upperBound, max(menuBarLyricsWidthRange.lowerBound, newValue))
            UserDefaults.standard.set(Double(value), forKey: menuBarLyricsWidthKey)
            postLyricsChange()
        }
    }

    static var desktopLyricsColor: NSColor {
        get {
            guard let data = UserDefaults.standard.data(forKey: desktopLyricsColorKey),
                  let color = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: data) else {
                return .white
            }
            return color
        }
        set {
            if let data = try? NSKeyedArchiver.archivedData(withRootObject: newValue, requiringSecureCoding: false) {
                UserDefaults.standard.set(data, forKey: desktopLyricsColorKey)
            }
            postLyricsChange()
        }
    }

    static var desktopLyricsOrigin: NSPoint? {
        get {
            guard UserDefaults.standard.object(forKey: desktopLyricsOriginXKey) != nil else { return nil }
            return NSPoint(
                x: UserDefaults.standard.double(forKey: desktopLyricsOriginXKey),
                y: UserDefaults.standard.double(forKey: desktopLyricsOriginYKey)
            )
        }
        set {
            if let value = newValue {
                UserDefaults.standard.set(value.x, forKey: desktopLyricsOriginXKey)
                UserDefaults.standard.set(value.y, forKey: desktopLyricsOriginYKey)
            }
        }
    }

    private static func storedColor(forKey key: String, default defaultColor: NSColor) -> NSColor {
        guard let data = UserDefaults.standard.data(forKey: key),
              let color = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: data) else {
            return defaultColor
        }
        return color
    }

    private static func storeColor(_ color: NSColor, forKey key: String) {
        if let data = try? NSKeyedArchiver.archivedData(withRootObject: color, requiringSecureCoding: false) {
            UserDefaults.standard.set(data, forKey: key)
        }
        postLyricsChange()
    }

    private static func storedDouble(forKey key: String, default defaultValue: Double, clamped range: ClosedRange<Double>) -> Double {
        guard UserDefaults.standard.object(forKey: key) != nil else { return defaultValue }
        return min(range.upperBound, max(range.lowerBound, UserDefaults.standard.double(forKey: key)))
    }

    static var desktopLyricsBackgroundEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: desktopLyricsBackgroundEnabledKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: desktopLyricsBackgroundEnabledKey)
            postLyricsChange()
        }
    }

    static var desktopLyricsBackgroundColor: NSColor {
        get { storedColor(forKey: desktopLyricsBackgroundColorKey, default: .black) }
        set { storeColor(newValue, forKey: desktopLyricsBackgroundColorKey) }
    }

    static var desktopLyricsBackgroundOpacity: Double {
        get { storedDouble(forKey: desktopLyricsBackgroundOpacityKey, default: 0.45, clamped: 0.05...1) }
        set {
            UserDefaults.standard.set(min(1, max(0.05, newValue)), forKey: desktopLyricsBackgroundOpacityKey)
            postLyricsChange()
        }
    }

    static var desktopLyricsShadowEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: desktopLyricsShadowEnabledKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: desktopLyricsShadowEnabledKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: desktopLyricsShadowEnabledKey)
            postLyricsChange()
        }
    }

    static var desktopLyricsShadowColor: NSColor {
        get { storedColor(forKey: desktopLyricsShadowColorKey, default: .black) }
        set { storeColor(newValue, forKey: desktopLyricsShadowColorKey) }
    }

    static var desktopLyricsShadowBlur: CGFloat {
        get { CGFloat(storedDouble(forKey: desktopLyricsShadowBlurKey, default: 3, clamped: 0...16)) }
        set {
            UserDefaults.standard.set(Double(min(16, max(0, newValue))), forKey: desktopLyricsShadowBlurKey)
            postLyricsChange()
        }
    }

    static var desktopLyricsShadowOpacity: Double {
        get { storedDouble(forKey: desktopLyricsShadowOpacityKey, default: 0.75, clamped: 0.05...1) }
        set {
            UserDefaults.standard.set(min(1, max(0.05, newValue)), forKey: desktopLyricsShadowOpacityKey)
            postLyricsChange()
        }
    }

    @Published var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled
    @Published var showSeparatorLine: Bool = SettingsModel.showSeparatorLine
    @Published var clipboardHistoryEnabled: Bool = SettingsModel.clipboardHistoryEnabled
    @Published var clipboardHistoryLimit: Int = SettingsModel.clipboardHistoryLimit
    @Published var clipboardHistoryAutoClearEnabled: Bool = SettingsModel.clipboardHistoryAutoClearEnabled
    @Published var clipboardHistoryRetention: ClipboardHistoryRetention = ClipboardHistoryRetention.resolved(SettingsModel.clipboardHistoryRetentionSeconds)
    @Published var statusIconStyle: StatusIconStyle = .current
    @Published var showMenuBarLyrics: Bool = SettingsModel.showMenuBarLyrics
    @Published var showDesktopLyrics: Bool = SettingsModel.showDesktopLyrics
    @Published var desktopLyricsLocked: Bool = SettingsModel.desktopLyricsLocked
    @Published var lyricsOffset: Double = SettingsModel.lyricsOffset
    @Published var desktopLyricsFontSize: CGFloat = SettingsModel.desktopLyricsFontSize
    @Published var menuBarLyricsWidth: CGFloat = SettingsModel.menuBarLyricsWidth
    @Published var desktopLyricsColor: Color = Color(nsColor: SettingsModel.desktopLyricsColor)
    @Published var desktopLyricsBackgroundEnabled: Bool = SettingsModel.desktopLyricsBackgroundEnabled
    @Published var desktopLyricsBackgroundColor: Color = Color(nsColor: SettingsModel.desktopLyricsBackgroundColor)
    @Published var desktopLyricsBackgroundOpacity: Double = SettingsModel.desktopLyricsBackgroundOpacity
    @Published var desktopLyricsShadowEnabled: Bool = SettingsModel.desktopLyricsShadowEnabled
    @Published var desktopLyricsShadowColor: Color = Color(nsColor: SettingsModel.desktopLyricsShadowColor)
    @Published var desktopLyricsShadowBlur: CGFloat = SettingsModel.desktopLyricsShadowBlur
    @Published var desktopLyricsShadowOpacity: Double = SettingsModel.desktopLyricsShadowOpacity

    func setShowSeparatorLine(_ enabled: Bool) {
        SettingsModel.showSeparatorLine = enabled
        showSeparatorLine = SettingsModel.showSeparatorLine
    }

    func setClipboardHistoryEnabled(_ enabled: Bool) {
        SettingsModel.clipboardHistoryEnabled = enabled
        clipboardHistoryEnabled = SettingsModel.clipboardHistoryEnabled
    }

    func setClipboardHistoryLimit(_ value: Int) {
        SettingsModel.clipboardHistoryLimit = value
        clipboardHistoryLimit = SettingsModel.clipboardHistoryLimit
    }

    func setClipboardHistoryAutoClearEnabled(_ enabled: Bool) {
        SettingsModel.clipboardHistoryAutoClearEnabled = enabled
        clipboardHistoryAutoClearEnabled = SettingsModel.clipboardHistoryAutoClearEnabled
    }

    func setClipboardHistoryRetention(_ value: ClipboardHistoryRetention) {
        SettingsModel.clipboardHistoryRetentionSeconds = value.rawValue
        clipboardHistoryRetention = ClipboardHistoryRetention.resolved(SettingsModel.clipboardHistoryRetentionSeconds)
    }

    func setStatusIconStyle(_ style: StatusIconStyle) {
        StatusIconStyle.current = style
        statusIconStyle = StatusIconStyle.current
    }

    func setShowMenuBarLyrics(_ enabled: Bool) {
        SettingsModel.showMenuBarLyrics = enabled
        showMenuBarLyrics = SettingsModel.showMenuBarLyrics
    }

    func setShowDesktopLyrics(_ enabled: Bool) {
        SettingsModel.showDesktopLyrics = enabled
        showDesktopLyrics = SettingsModel.showDesktopLyrics
    }

    func setDesktopLyricsLocked(_ enabled: Bool) {
        SettingsModel.desktopLyricsLocked = enabled
        desktopLyricsLocked = SettingsModel.desktopLyricsLocked
    }

    func setLyricsOffset(_ value: Double) {
        SettingsModel.lyricsOffset = value
        lyricsOffset = SettingsModel.lyricsOffset
    }

    func setDesktopLyricsFontSize(_ value: CGFloat) {
        SettingsModel.desktopLyricsFontSize = value
        desktopLyricsFontSize = SettingsModel.desktopLyricsFontSize
    }

    func setMenuBarLyricsWidth(_ value: CGFloat) {
        SettingsModel.menuBarLyricsWidth = value
        menuBarLyricsWidth = SettingsModel.menuBarLyricsWidth
    }

    func setDesktopLyricsColor(_ color: Color) {
        SettingsModel.desktopLyricsColor = NSColor(color)
        desktopLyricsColor = color
    }

    func setDesktopLyricsBackgroundEnabled(_ enabled: Bool) {
        SettingsModel.desktopLyricsBackgroundEnabled = enabled
        desktopLyricsBackgroundEnabled = SettingsModel.desktopLyricsBackgroundEnabled
    }

    func setDesktopLyricsBackgroundColor(_ color: Color) {
        SettingsModel.desktopLyricsBackgroundColor = NSColor(color)
        desktopLyricsBackgroundColor = color
    }

    func setDesktopLyricsBackgroundOpacity(_ value: Double) {
        SettingsModel.desktopLyricsBackgroundOpacity = value
        desktopLyricsBackgroundOpacity = SettingsModel.desktopLyricsBackgroundOpacity
    }

    func setDesktopLyricsShadowEnabled(_ enabled: Bool) {
        SettingsModel.desktopLyricsShadowEnabled = enabled
        desktopLyricsShadowEnabled = SettingsModel.desktopLyricsShadowEnabled
    }

    func setDesktopLyricsShadowColor(_ color: Color) {
        SettingsModel.desktopLyricsShadowColor = NSColor(color)
        desktopLyricsShadowColor = color
    }

    func setDesktopLyricsShadowBlur(_ value: CGFloat) {
        SettingsModel.desktopLyricsShadowBlur = value
        desktopLyricsShadowBlur = SettingsModel.desktopLyricsShadowBlur
    }

    func setDesktopLyricsShadowOpacity(_ value: Double) {
        SettingsModel.desktopLyricsShadowOpacity = value
        desktopLyricsShadowOpacity = SettingsModel.desktopLyricsShadowOpacity
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        let service = SMAppService.mainApp
        do {
            if enabled, service.status != .enabled {
                try service.register()
            } else if !enabled, service.status == .enabled {
                try service.unregister()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "无法更改登录项"
            alert.informativeText = error.localizedDescription
            alert.alertStyle = .warning
            alert.addButton(withTitle: "好")
            alert.runModal()
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

enum IconBarUsageGuide {
    static let title = "如何使用 IconBar"

    static let sections: [(title: String, body: String)] = [
        ("收纳图标", """
        1. 按住 ⌘ 键，把要隐藏的菜单栏图标拖到箭头左侧。
        2. 左键点击箭头，左侧图标会被推出屏幕。
        3. 再点一次箭头，图标恢复显示。箭头右侧的图标始终可见。
        """),
        ("闪传文件", """
        1. 在访达中拖动文件或文件夹。
        2. 将其拖到菜单栏箭头附近的提示框里。
        3. 在闪传面板中发给微信 / QQ 好友，或隔空投送、复制文件。
        """),
        ("剪贴板历史", """
        点击箭头左侧的竖线，可查看最近复制的文本、图片和文件，再点一下即可重新拷贝。若看不到竖线，请在设置的「状态栏」页打开「显示分隔线」。
        """),
        ("歌词", """
        1. 用 Apple Music 播放歌曲，箭头左侧会显示当前歌词，桌面上也会出现浮动歌词。
        2. 首次使用时，请在系统弹窗里允许 IconBar 控制“音乐”。
        3. 点击歌词可调整偏移、重新搜词，或锁定桌面歌词以免挡住操作。
        """)
    ]

    static var alertText: String {
        sections.map { "\($0.title)：\n" + $0.body.trimmingCharacters(in: .whitespacesAndNewlines) }
            .joined(separator: "\n\n")
    }
}

struct SettingsView: View {
    @StateObject private var model = SettingsModel()

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.1.10"
    }

    @State private var ffmpegStatus = FFmpegLocator.statusText

    private enum SettingsTab: String, CaseIterable, Identifiable {
        case general = "通用"
        case statusBar = "状态栏"
        case lyrics = "歌词"
        case convert = "转换"
        case usage = "使用说明"
        var id: String { rawValue }

        var subtitle: String {
            switch self {
            case .general: return "登录后自动出现在菜单栏，也可从这里打开应用位置。"
            case .statusBar: return "选一个图标样式。打开分隔线后，点击这条竖线即可查看剪贴板历史。"
            case .lyrics: return "读取 Apple Music 正在播放的歌曲，自动搜索并显示逐行歌词。"
            case .convert: return "闪传面板里可以用本机 FFmpeg 转换视频、音频或图片。"
            case .usage: return "和右键菜单里的「使用说明」相同，可随时在这里查看。"
            }
        }

        var systemImage: String {
            switch self {
            case .general: return "slider.horizontal.3"
            case .statusBar: return "menubar.rectangle"
            case .lyrics: return "text.quote"
            case .convert: return "arrow.triangle.2.circlepath"
            case .usage: return "text.book.closed"
            }
        }
    }

    @State private var selectedTab: SettingsTab = .general

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: IBTheme.sidebarWidth)
                .frame(maxHeight: .infinity)
                .background(IBTheme.sidebar)

            ZStack(alignment: .topLeading) {
                IBTheme.page
                IBTheme.pageMint.opacity(0.55)
                    .allowsHitTesting(false)
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        pageHeader(title: selectedTab.rawValue, subtitle: selectedTab.subtitle)
                        tabContent
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 700, height: 640)
        .preferredColorScheme(.light)
        .background(SettingsWindowConfigurator())
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .frame(width: 26, height: 26)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .shadow(color: Color.black.opacity(0.12), radius: 4, y: 2)
                Text("IconBar")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(IBTheme.ink)
                    .tracking(0.2)
            }
            .padding(.top, 20)
            .padding(.horizontal, 16)
            .padding(.bottom, 22)

            VStack(spacing: 2) {
                ForEach(SettingsTab.allCases) { tab in
                    navItem(tab)
                }
            }
            .padding(.horizontal, 10)

            Spacer()

            Text("版本 \(version) · 龙少")
                .font(.system(size: 11))
                .foregroundStyle(IBTheme.inkTertiary)
                .padding(.horizontal, 18)
                .padding(.bottom, 16)
        }
    }

    private func navItem(_ tab: SettingsTab) -> some View {
        Button {
            selectedTab = tab
        } label: {
            HStack(spacing: 10) {
                Image(systemName: tab.systemImage)
                    .font(.system(size: 13, weight: .regular))
                    .frame(width: 18)
                Text(tab.rawValue)
                    .font(.system(size: 13.5, weight: .medium))
                Spacer()
            }
            .foregroundStyle(IBTheme.ink)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selectedTab == tab ? IBTheme.navSelected : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func pageHeader(title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(IBTheme.title)
                .tracking(-0.3)
                .foregroundStyle(IBTheme.ink)
            Text(subtitle)
                .font(.system(size: 14))
                .foregroundStyle(IBTheme.inkSecondary)
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch selectedTab {
        case .general:
            generalTab
        case .statusBar:
            statusBarTab
        case .lyrics:
            lyricsTab
        case .convert:
            convertTab
        case .usage:
            usageTab
        }
    }

    private var usageTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(IconBarUsageGuide.sections, id: \.title) { section in
                VStack(alignment: .leading, spacing: 8) {
                    Text(section.title)
                        .font(IBTheme.cardTitle)
                        .foregroundStyle(IBTheme.ink)
                    Text(section.body.trimmingCharacters(in: .whitespacesAndNewlines))
                        .font(.system(size: 13.5))
                        .foregroundStyle(IBTheme.inkSecondary)
                        .lineSpacing(5)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .softCard()
            }
        }
    }

    private var generalTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            Toggle(isOn: Binding(
                get: { model.launchAtLogin },
                set: { model.setLaunchAtLogin($0) }
            )) {
                settingLabel("登录时打开", "开机后自动出现在菜单栏")
            }
            .toggleStyle(MonoToggleStyle())
            .softCard()

            HStack {
                settingLabel("应用位置", "在访达中显示 IconBar")
                Spacer()
                SecondaryButton(title: "在访达中显示", systemImage: "folder") {
                    let path = Bundle.main.bundlePath
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                }
            }
            .softCard()
        }
    }

    private var statusBarTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 12) {
                SectionLabel(text: "图标样式")
                iconStylePicker
            }
            .softCard()

            VStack(alignment: .leading, spacing: 14) {
                SectionLabel(text: "分隔线")
                Toggle(isOn: Binding(
                    get: { model.showSeparatorLine },
                    set: { model.setShowSeparatorLine($0) }
                )) {
                    settingLabel("显示分隔线", "在箭头左侧用竖线标出隐藏分界。打开后，点击这条线即可查看剪贴板历史。")
                }
                .toggleStyle(MonoToggleStyle())
                if !model.showSeparatorLine {
                    Text("分隔线关闭时，无法从菜单栏打开剪贴板历史。打开上方开关即可使用。")
                        .font(IBTheme.caption)
                        .foregroundStyle(IBTheme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                SectionLabel(text: "剪贴板历史")
                    .padding(.top, 4)
                Toggle(isOn: Binding(
                    get: { model.clipboardHistoryEnabled },
                    set: { model.setClipboardHistoryEnabled($0) }
                )) {
                    settingLabel("记录剪贴板历史", "复制的文本、图片和文件会保存在本机，不会上传，也不需要辅助功能权限。")
                }
                .toggleStyle(MonoToggleStyle())

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("保存条数")
                            .font(.system(size: 13.5))
                            .foregroundStyle(IBTheme.ink)
                        Spacer()
                        Text("\(model.clipboardHistoryLimit)")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(IBTheme.inkSecondary)
                    }
                    Slider(value: Binding(
                        get: { Double(model.clipboardHistoryLimit) },
                        set: { model.setClipboardHistoryLimit(Int($0)) }
                    ), in: Double(SettingsModel.clipboardHistoryLimitRange.lowerBound)...Double(SettingsModel.clipboardHistoryLimitRange.upperBound), step: 10)
                    Text("超出后会丢掉最早的记录。图片最多保留 \(SettingsModel.clipboardHistoryImageLimit) 张，超出只删最早的图片，不会因此删掉文本或文件。")
                        .font(IBTheme.caption)
                        .foregroundStyle(IBTheme.inkTertiary)
                }
                .disabled(!model.clipboardHistoryEnabled)
                .opacity(model.clipboardHistoryEnabled ? 1 : 0.45)

                Toggle(isOn: Binding(
                    get: { model.clipboardHistoryAutoClearEnabled },
                    set: { model.setClipboardHistoryAutoClearEnabled($0) }
                )) {
                    settingLabel("自动清除过期记录", "超过保留时间的记录会自动从本机删掉。")
                }
                .toggleStyle(MonoToggleStyle())
                .disabled(!model.clipboardHistoryEnabled)
                .opacity(model.clipboardHistoryEnabled ? 1 : 0.45)

                VStack(alignment: .leading, spacing: 8) {
                    Text("保留时间")
                        .font(.system(size: 13.5))
                        .foregroundStyle(IBTheme.ink)
                    ChipFlowLayout(spacing: 8, lineSpacing: 8) {
                        ForEach(ClipboardHistoryRetention.allCases) { option in
                            Button {
                                model.setClipboardHistoryRetention(option)
                            } label: {
                                Text(option.title)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(model.clipboardHistoryRetention == option ? Color.white : IBTheme.ink)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(model.clipboardHistoryRetention == option ? IBTheme.ink : Color.white)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .stroke(IBTheme.border, lineWidth: model.clipboardHistoryRetention == option ? 0 : 1)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Text("约每 30 秒检查一次，只删除早于保留时间的记录。")
                        .font(IBTheme.caption)
                        .foregroundStyle(IBTheme.inkTertiary)
                }
                .disabled(!model.clipboardHistoryEnabled || !model.clipboardHistoryAutoClearEnabled)
                .opacity(model.clipboardHistoryEnabled && model.clipboardHistoryAutoClearEnabled ? 1 : 0.45)
            }
            .softCard()
        }
    }

    private var convertTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionLabel(text: "FFmpeg")
            HStack(alignment: .top, spacing: 8) {
                StatusDot(color: FFmpegLocator.resolved() == nil ? IBTheme.warning : IBTheme.ok)
                    .padding(.top, 6)
                Text(ffmpegStatus)
                    .font(IBTheme.body)
                    .foregroundStyle(IBTheme.ink)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if FFmpegLocator.resolved() == nil {
                Text("未检测到时，可在终端执行 brew install ffmpeg，或手动选择本机可执行文件。")
                    .font(IBTheme.caption)
                    .foregroundStyle(IBTheme.inkSecondary)
                    .lineSpacing(4)
            }
            HStack(spacing: 10) {
                SecondaryButton(title: "选择程序…", systemImage: "gearshape") {
                    pickFFmpeg()
                }
                SecondaryButton(title: "重新检测") {
                    FFmpegLocator.customPath = nil
                    ffmpegStatus = FFmpegLocator.statusText
                }
            }
        }
        .softCard()
    }

    private var lyricsTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 10) {
                SectionLabel(text: "同步")
                HStack {
                    Text("歌词偏移")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(IBTheme.ink)
                    Spacer()
                    Text(String(format: "%+.1f 秒", model.lyricsOffset))
                        .font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(IBTheme.inkSecondary)
                    Stepper("", value: Binding(
                        get: { model.lyricsOffset },
                        set: { model.setLyricsOffset($0) }
                    ), in: -8...8, step: 0.5)
                    .labelsHidden()
                }
            }
            .softCard()

            VStack(alignment: .leading, spacing: 14) {
                SectionLabel(text: "状态栏歌词")
                Toggle(isOn: Binding(
                    get: { model.showMenuBarLyrics },
                    set: { model.setShowMenuBarLyrics($0) }
                )) {
                    settingLabel("显示状态栏歌词", "显示在箭头左侧，收起图标时仍可见")
                }
                .toggleStyle(MonoToggleStyle())

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("宽度")
                            .font(.system(size: 13.5))
                            .foregroundStyle(IBTheme.ink)
                        Spacer()
                        Text("\(Int(model.menuBarLyricsWidth))")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(IBTheme.inkSecondary)
                    }
                    Slider(value: Binding(
                        get: { Double(model.menuBarLyricsWidth) },
                        set: { model.setMenuBarLyricsWidth(CGFloat($0)) }
                    ), in: Double(SettingsModel.menuBarLyricsWidthRange.lowerBound)...Double(SettingsModel.menuBarLyricsWidthRange.upperBound), step: 10)
                    Text("这是状态栏歌词的固定宽度，短句也不会收窄，避免旁边图标跟着跳。稍微超出时向右滚动，特别长的一句才会分成两行。")
                        .font(IBTheme.caption)
                        .foregroundStyle(IBTheme.inkTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .disabled(!model.showMenuBarLyrics)
            }
            .softCard()

            VStack(alignment: .leading, spacing: 14) {
                SectionLabel(text: "桌面歌词")
                Toggle(isOn: Binding(
                    get: { model.showDesktopLyrics },
                    set: { model.setShowDesktopLyrics($0) }
                )) {
                    Text("显示桌面歌词")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(IBTheme.ink)
                }
                .toggleStyle(MonoToggleStyle())

                Toggle(isOn: Binding(
                    get: { model.desktopLyricsLocked },
                    set: { model.setDesktopLyricsLocked($0) }
                )) {
                    settingLabel("锁定桌面歌词", "锁定后点击会穿透，不会挡住操作")
                }
                .toggleStyle(MonoToggleStyle())

                VStack(alignment: .leading, spacing: 6) {
                    Text("字号")
                        .font(.system(size: 13.5))
                        .foregroundStyle(IBTheme.ink)
                    Slider(value: Binding(
                        get: { Double(model.desktopLyricsFontSize) },
                        set: { model.setDesktopLyricsFontSize(CGFloat($0)) }
                    ), in: 18...48, step: 1)
                }

                ColorPicker(selection: Binding(
                    get: { model.desktopLyricsColor },
                    set: { model.setDesktopLyricsColor($0) }
                ), label: {
                    Text("文字颜色")
                        .font(.system(size: 13.5))
                        .foregroundStyle(IBTheme.ink)
                })
            }
            .softCard()

            VStack(alignment: .leading, spacing: 14) {
                SectionLabel(text: "背景")
                Toggle(isOn: Binding(
                    get: { model.desktopLyricsBackgroundEnabled },
                    set: { model.setDesktopLyricsBackgroundEnabled($0) }
                )) {
                    settingLabel("显示背景", "默认透明，开启后在歌词后方显示圆角底")
                }
                .toggleStyle(MonoToggleStyle())

                ColorPicker(selection: Binding(
                    get: { model.desktopLyricsBackgroundColor },
                    set: { model.setDesktopLyricsBackgroundColor($0) }
                ), label: {
                    Text("背景颜色")
                        .font(.system(size: 13.5))
                        .foregroundStyle(IBTheme.ink)
                })
                .disabled(!model.desktopLyricsBackgroundEnabled)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("不透明度")
                            .font(.system(size: 13.5))
                            .foregroundStyle(IBTheme.ink)
                        Spacer()
                        Text("\(Int(model.desktopLyricsBackgroundOpacity * 100))%")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(IBTheme.inkSecondary)
                    }
                    Slider(value: Binding(
                        get: { model.desktopLyricsBackgroundOpacity },
                        set: { model.setDesktopLyricsBackgroundOpacity($0) }
                    ), in: 0.05...1, step: 0.05)
                }
                .disabled(!model.desktopLyricsBackgroundEnabled)
            }
            .softCard()

            VStack(alignment: .leading, spacing: 14) {
                SectionLabel(text: "阴影")
                Toggle(isOn: Binding(
                    get: { model.desktopLyricsShadowEnabled },
                    set: { model.setDesktopLyricsShadowEnabled($0) }
                )) {
                    settingLabel("显示文字阴影", "默认开启黑色阴影，在桌面上更易读")
                }
                .toggleStyle(MonoToggleStyle())

                ColorPicker(selection: Binding(
                    get: { model.desktopLyricsShadowColor },
                    set: { model.setDesktopLyricsShadowColor($0) }
                ), label: {
                    Text("阴影颜色")
                        .font(.system(size: 13.5))
                        .foregroundStyle(IBTheme.ink)
                })
                .disabled(!model.desktopLyricsShadowEnabled)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("模糊")
                            .font(.system(size: 13.5))
                            .foregroundStyle(IBTheme.ink)
                        Spacer()
                        Text(String(format: "%.0f", model.desktopLyricsShadowBlur))
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(IBTheme.inkSecondary)
                    }
                    Slider(value: Binding(
                        get: { Double(model.desktopLyricsShadowBlur) },
                        set: { model.setDesktopLyricsShadowBlur(CGFloat($0)) }
                    ), in: 0...16, step: 1)
                }
                .disabled(!model.desktopLyricsShadowEnabled)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("强度")
                            .font(.system(size: 13.5))
                            .foregroundStyle(IBTheme.ink)
                        Spacer()
                        Text("\(Int(model.desktopLyricsShadowOpacity * 100))%")
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(IBTheme.inkSecondary)
                    }
                    Slider(value: Binding(
                        get: { model.desktopLyricsShadowOpacity },
                        set: { model.setDesktopLyricsShadowOpacity($0) }
                    ), in: 0.05...1, step: 0.05)
                }
                .disabled(!model.desktopLyricsShadowEnabled)
            }
            .softCard()
        }
    }

    private var iconStylePicker: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
            ForEach(StatusIconStyle.allCases) { style in
                let selected = model.statusIconStyle == style
                Button {
                    model.setStatusIconStyle(style)
                } label: {
                    VStack(spacing: 6) {
                        Image(nsImage: style.image(collapsed: false, size: 22))
                            .renderingMode(.template)
                            .foregroundStyle(IBTheme.ink)
                            .frame(height: 24)
                        Text(style.title)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(IBTheme.ink)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(selected ? IBTheme.navSelected : IBTheme.page)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(selected ? IBTheme.ink.opacity(0.22) : IBTheme.border, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func settingLabel(_ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 13.5, weight: .medium))
                .foregroundStyle(IBTheme.ink)
            Text(subtitle)
                .font(IBTheme.caption)
                .foregroundStyle(IBTheme.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func pickFFmpeg() {
        let open = NSOpenPanel()
        open.canChooseFiles = true
        open.canChooseDirectories = false
        open.allowsMultipleSelection = false
        open.message = "选择 ffmpeg 可执行文件"
        open.prompt = "选择"
        open.directoryURL = URL(fileURLWithPath: "/opt/homebrew/bin")
        open.begin { result in
            guard result == .OK, let url = open.url else { return }
            FFmpegLocator.customPath = url.path
            ffmpegStatus = FFmpegLocator.statusText
        }
    }
}

// MARK: - 菜单栏分隔竖线

final class StatusSeparatorView: NSView {
    var showsLine = false {
        didSet { needsDisplay = true }
    }

    override var isOpaque: Bool { false }
    override var allowsVibrancy: Bool { true }

    // 把点击交给状态栏按钮，用于打开剪贴板历史
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard showsLine else { return }
        let appearance = window?.effectiveAppearance ?? effectiveAppearance
        appearance.performAsCurrentDrawingAppearance {
            let lineWidth: CGFloat = 1
            let padding: CGFloat = 5
            // 收起时分隔符会变得很宽，竖线始终画在靠右、紧挨箭头的一侧
            let x = bounds.maxX - 6 - lineWidth / 2
            let rect = NSRect(
                x: floor(x),
                y: padding,
                width: lineWidth,
                height: max(0, bounds.height - padding * 2)
            )
            NSColor.labelColor.withAlphaComponent(0.32).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 0.5, yRadius: 0.5).fill()
        }
    }
}
