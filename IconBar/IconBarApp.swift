import SwiftUI
import AppKit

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
    // 关于窗口
    private var aboutWindow: NSWindow?

    // 展开（显示）时分隔符的窄长度
    // 最小取 2：0 会导致分隔符被排到错误位置（实测），2 能稳定驻留且空位最小
    private let expandedLength: CGFloat = 2

    // 当前是否处于「收起」（隐藏图标）状态
    private var isCollapsed: Bool {
        return separatorItem.length > expandedLength
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        setupStatusItems()
    }

    // MARK: - 创建状态栏 items
    private func setupStatusItems() {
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

        // 2. 再创建分隔符（后创建，排在箭头左侧）
        separatorItem = NSStatusBar.system.statusItem(withLength: expandedLength)
        separatorItem.autosaveName = "IconBarSeparator"
        if let button = separatorItem.button {
            // 分隔符完全透明，仅作为「隐藏区/显示区」的隐形边界
            button.image = nil
            button.title = ""
            button.appearsDisabled = true
        }

        // 默认展开状态（所有图标可见）
        updateIcon()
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
        let symbol = isCollapsed ? "chevron.left.2" : "chevron.right.2"
        toggleItem.button?.image = NSImage(
            systemSymbolName: symbol,
            accessibilityDescription: isCollapsed ? "展开图标" : "收起图标"
        )
    }

    // MARK: - 设置菜单
    private func showSettingsMenu() {
        let menu = NSMenu()

        let title = NSMenuItem(title: "IconBar", action: nil, keyEquivalent: "")
        title.isEnabled = false
        menu.addItem(title)
        menu.addItem(.separator())

        let stateItem = NSMenuItem(
            title: isCollapsed ? "显示全部图标" : "隐藏分隔符左侧的图标",
            action: #selector(toggleCollapse(_:)),
            keyEquivalent: "")
        stateItem.target = self
        menu.addItem(stateItem)

        menu.addItem(.separator())

        let about = NSMenuItem(title: "关于 IconBar", action: #selector(showAbout(_:)), keyEquivalent: "")
        about.target = self
        menu.addItem(about)

        let help = NSMenuItem(title: "使用说明", action: #selector(showHelp(_:)), keyEquivalent: "")
        help.target = self
        menu.addItem(help)

        let reveal = NSMenuItem(title: "在访达中显示", action: #selector(revealInFinder(_:)), keyEquivalent: "")
        reveal.target = self
        menu.addItem(reveal)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "退出 IconBar", action: #selector(quit(_:)), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        toggleItem.menu = menu
        toggleItem.button?.performClick(nil)
        DispatchQueue.main.async { [weak self] in
            self?.toggleItem.menu = nil
        }
    }

    @objc private func showHelp(_ sender: AnyObject?) {
        let alert = NSAlert()
        alert.messageText = "如何使用 IconBar"
        alert.informativeText = """
        菜单栏上有一个 » 箭头，点击它切换隐藏/显示。

        操作步骤：
        1. 按住 ⌘ 键，拖拽你想隐藏的图标到箭头的左侧。
        2. 点击箭头，箭头左侧的图标会被「推出」屏幕（隐藏）。
        3. 再点一次箭头，图标恢复显示。

        提示：
        - 箭头右侧的图标始终可见。
        - 想调整哪些图标被藏，按住 ⌘ 拖拽到箭头左右即可。

        如何重新启动：
        - 退出后，在「访达」的应用程序文件夹里双击 IconBar 即可重新启动。
        - 右键菜单里的「在访达中显示」能快速定位到它。
        """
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

    // MARK: - 关于窗口
    @objc private func showAbout(_ sender: AnyObject?) {
        if aboutWindow == nil {
            let hosting = NSHostingController(rootView: AboutView())
            let window = NSWindow(contentViewController: hosting)
            window.title = "关于 IconBar"
            window.styleMask = [.titled, .closable]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.isMovableByWindowBackground = true
            window.center()
            aboutWindow = window
        }
        aboutWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

// MARK: - 关于界面
struct AboutView: View {
    private var version: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        return v
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer().frame(height: 36)

            // 应用图标（直接读取真实 app 图标，自动同步）
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)
                .shadow(color: Color.black.opacity(0.15), radius: 12, y: 6)

            Spacer().frame(height: 20)

            // 应用名
            Text("IconBar")
                .font(.system(size: 24, weight: .bold))
                .foregroundColor(.primary)

            Spacer().frame(height: 6)

            // 版本
            Text("版本 \(version)")
                .font(.system(size: 13))
                .foregroundColor(.secondary)

            Spacer().frame(height: 4)

            // 描述
            Text("收纳你的菜单栏，让状态栏保持清爽")
                .font(.system(size: 12))
                .foregroundColor(.secondary)

            Spacer().frame(height: 24)

            Divider()
                .padding(.horizontal, 40)

            Spacer().frame(height: 16)

            // 作者
            HStack(spacing: 6) {
                Text("作者")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                Text("龙少")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.primary)
            }

            Spacer().frame(height: 28)
        }
        .frame(width: 320)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}
