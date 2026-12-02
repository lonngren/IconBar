#!/bin/bash
# IconBar DMG 打包脚本
# 生成带标准「拖拽到 Applications」安装窗口的 DMG，适合分发。
#
# 用法：
#   ./make-dmg.sh                       # 默认版本 1.1，经典实心箭头
#   VERSION=1.1.0 ./make-dmg.sh         # 指定版本号
#   STYLE=curve ./make-dmg.sh           # 指定箭头样式
#   VERSION=1.1.0 STYLE=dash ./make-dmg.sh
#
# 可用箭头样式（STYLE）：solid thin curve dash dot
#   solid 经典实心（默认） thin 细线  curve 弧形  dash 虚线  dot 圆点
#
# 注意：设置窗口布局需要挂载磁盘镜像，这一步必须在本机终端（非沙盒）运行。

set -e
cd "$(dirname "$0")"

VERSION="${VERSION:-1.1}"
STYLE="${STYLE:-solid}"
APP_PATH="build/IconBar.app"
BG_PATH="build/dmg-bg.png"
DMG_NAME="IconBar-${VERSION}"
STAGING="build/dmg-staging"
TMP_DMG="build/${DMG_NAME}-tmp.dmg"
FINAL_DMG="build/${DMG_NAME}.dmg"

# 1. 前置检查：确认 app 已构建、背景图存在
if [ ! -d "$APP_PATH" ]; then
    echo "❌ 未找到 $APP_PATH，请先运行 ./build.sh 构建应用"
    exit 1
fi

# 1.5 生成背景图（按版本号 + 箭头样式）
echo "==> 生成背景图（版本 $VERSION，箭头样式 $STYLE）"
python3 tools/make-bg.py "$VERSION" "$STYLE"

if [ ! -f "$BG_PATH" ]; then
    echo "❌ 背景图生成失败：$BG_PATH"
    exit 1
fi

# 2. 准备临时目录（app + Applications 快捷方式 + 背景图）
rm -rf "$STAGING"
mkdir -p "$STAGING"
cp -R "$APP_PATH" "$STAGING/"
ln -s /Applications "$STAGING/Applications"
mkdir -p "$STAGING/.background"
cp "$BG_PATH" "$STAGING/.background/background.png"

# 3. 生成读写格式 DMG（用于写窗口布局）
echo "==> 创建临时 DMG"
rm -f "$TMP_DMG"
hdiutil create -volname "IconBar" -srcfolder "$STAGING" -ov -format UDRW "$TMP_DMG" >/dev/null

# 4. 挂载并设置窗口布局（含背景图 + 箭头引导）
echo "==> 设置安装窗口布局"
MOUNT_POINT="/Volumes/IconBar"
hdiutil detach "$MOUNT_POINT" >/dev/null 2>&1 || true
hdiutil attach "$TMP_DMG" -nobrowse -readwrite -mountpoint "$MOUNT_POINT" >/dev/null

osascript <<'EOF'
tell application "Finder"
    tell disk "IconBar"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {400, 200, 940, 520}
        set viewOptions to the icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 96
        set background picture of viewOptions to file ".background:background.png"
        set position of item "IconBar.app" of container window to {140, 170}
        set position of item "Applications" of container window to {400, 170}
        close
        open
        update without registering applications
        delay 1
        close
    end tell
end tell
EOF

# 5. 卸载并压缩成最终 DMG
echo "==> 卸载并压缩"
hdiutil detach "$MOUNT_POINT" >/dev/null
rm -f "$FINAL_DMG"
hdiutil convert "$TMP_DMG" -format UDZO -o "$FINAL_DMG" >/dev/null
rm -f "$TMP_DMG"
rm -rf "$STAGING"

echo "✅ 打包完成：$FINAL_DMG"
echo "   分发时对方双击挂载后，把 IconBar 拖进 Applications 即可。"
