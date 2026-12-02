<div align="center">

# IconBar

**收纳你的 macOS 菜单栏，让状态栏保持清爽**

一个极简的 macOS 菜单栏图标收纳工具，复刻了 Hidden Bar 的核心「选择性隐藏」能力，零权限、零依赖、纯 Swift。

</div>

---

## ✨ 功能特性

- 🎯 **选择性隐藏** —— 按住 `⌘` 拖拽图标到箭头左侧，一键隐藏/显示
- 👻 **隐形分隔符** —— 没有可见的竖线，收起时不占用任何「格子」
- 🎨 **极简界面** —— 双箭头状态图标 + 简约「关于」窗口
- 🔒 **零权限** —— 不读取其他 App，无需辅助功能权限
- ⚡ **轻量** —— 无第三方依赖
- ⚡ **闪传** —— 拖动文件到菜单栏箭头，即可分享给微信 / QQ 好友

## 📖 工作原理

IconBar 使用 macOS 的 **「超宽撑开法」（Over-wide Spacer）** 来隐藏图标：

1. 菜单栏上创建两个 `NSStatusItem`：
   - **箭头**（靠右，可点击切换）
   - **透明占位符**（箭头左侧，初始长度仅 `2pt`，几乎不可见）
2. 点击箭头时，把占位符的长度撑大到 **2 倍屏幕宽度**（封顶 `10000pt`），
   位于占位符**左侧**的图标被「推出」屏幕外，实现隐藏。
3. 再次点击箭头，占位符恢复 `2pt`，图标重新回到可见区域。

> **关键点**：`NSStatusItem.length` 的排列规则是「后创建的靠左、先创建的靠右」。
> 因此箭头必须先创建（靠右），占位符后创建（位于箭头左侧）。

## 🖥 使用说明

1. **选择要隐藏的图标**：按住 `⌘` 键，拖拽你想隐藏的菜单栏图标到**箭头的左侧**。
2. **隐藏**：点击箭头，箭头左侧的图标即被推出屏幕。
3. **显示**：再次点击箭头，图标恢复显示。
4. 箭头**右侧**的图标始终可见。

右键点击箭头可打开菜单：隐藏/显示图标、设置、使用说明、退出。

### 闪传（拖拽分享）

1. 在访达中按住文件开始拖动，菜单栏箭头下方会出现「文件拖到这」的提示。
2. 把鼠标移近提示，投放区域会展开。
3. 松开鼠标后，可选择发送给微信好友、QQ 好友，或隔空投送、复制文件。

发送到微信或 QQ 时，会打开它们自带的分享窗口，在里面选择好友即可。

## 🛠 构建

需要 macOS + Xcode（或仅命令行工具）。

```bash
# 使用 Xcode 工程构建
xcodebuild -project IconBar.xcodeproj \
           -scheme IconBar \
           -configuration Release \
           -derivedDataPath build \
           build

# 产物位于
# build/Build/Products/Release/IconBar.app
```

## 📦 安装

1. 将构建出的 `IconBar.app` 拖入「应用程序」文件夹。
2. 双击启动，菜单栏即出现 `»` 箭头图标。
3. 如需开机自启，可使用随附的 LaunchAgent（见下）。

### 开机自启

将 `com.iconbar.app.plist` 放入 `~/Library/LaunchAgents/`，内容如下：

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>com.iconbar.app</string>
    <key>ProgramArguments</key>
    <array>
        <string>/usr/bin/open</string>
        <string>-a</string>
        <string>IconBar</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
</dict>
</plist>
```

> 注意：IconBar 以 `LSUIElement` 方式运行（纯菜单栏应用），不会出现在 Dock 与 Spotlight 中。
> 退出后可在「应用程序」文件夹中双击重新启动，或在「设置」里点击「在访达中显示」定位。

## 📁 项目结构

```
iconbar/
├── IconBar/
│   ├── IconBarApp.swift          # 主程序（AppDelegate + AboutView）
│   ├── FlashTransfer.swift       # 拖放提示与闪传分享面板
│   └── Assets.xcassets/          # 应用图标（10 个尺寸的 PNG）
├── IconBar.xcodeproj/            # Xcode 工程
├── build.sh                      # 一键构建脚本
└── README.md
```

## 🎨 关于

作者：**龙少**

本项目为个人项目，复刻了 [Hidden Bar](https://github.com/dwarvesf/hidden) 的选择性隐藏思路，
但完全独立实现，代码更精简、无第三方依赖。

## 📄 许可证

MIT License
