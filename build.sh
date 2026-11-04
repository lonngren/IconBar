#!/bin/bash
# IconBar 构建脚本（使用 Xcode 工具链）
# 通过 xcodebuild 构建规范签名、带 Info.plist 的 IconBar.app

set -e
cd "$(dirname "$0")"

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

echo "==> 使用 Xcode 构建 Release 版本"
xcodebuild -project IconBar.xcodeproj \
  -scheme IconBar \
  -configuration Release \
  -derivedDataPath build/xcode \
  build

echo "==> 复制产物到 build/IconBar.app"
rm -rf build/IconBar.app
cp -R build/xcode/Build/Products/Release/IconBar.app build/IconBar.app

echo "✅ 构建完成：build/IconBar.app"
echo "   运行：open build/IconBar.app"
