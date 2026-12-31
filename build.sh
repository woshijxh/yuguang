#!/bin/bash
# 编译出 gupiao.app（余光 · Glimpse）菜单栏应用
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p gupiao.app/Contents/MacOS gupiao.app/Contents/Resources
# -target 显式降到 macOS 26，否则 swiftc 默认按编译机系统（28.0）设置 minos，
# LaunchServices 会因系统版本过低拒绝启动（open 报 -10825）
swiftc -O -swift-version 5 -target arm64-apple-macos26.0 Sources/*.swift -o gupiao.app/Contents/MacOS/gupiao
cp Info.plist gupiao.app/Contents/Info.plist
if [[ -f Assets/AppIcon.icns ]]; then
  cp Assets/AppIcon.icns gupiao.app/Contents/Resources/AppIcon.icns
fi
printf 'APPL????' > gupiao.app/Contents/PkgInfo
# 默认 ad-hoc（本机运行）；发布时设置 CODESIGN_IDENTITY 使用 Developer ID + Hardened Runtime
SIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
if [[ "$SIGN_IDENTITY" == "-" ]]; then
  codesign --force -s - gupiao.app
else
  codesign --force --options runtime --timestamp -s "$SIGN_IDENTITY" gupiao.app
fi
codesign --verify --strict gupiao.app
echo "构建完成: $(pwd)/gupiao.app（余光 · Glimpse）"
