#!/bin/bash
# 注册/卸载开机自启（LaunchAgent）。登录时自动运行，手动退出后不会自动重启。
# 用法: ./install.sh          注册
#       ./install.sh --remove 卸载
set -euo pipefail
cd "$(dirname "$0")"
LABEL="com.gupiao.menubar"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
BIN="$(pwd)/gupiao.app/Contents/MacOS/gupiao"

if [[ "${1:-}" == "--remove" ]]; then
  launchctl unload "$PLIST" 2>/dev/null || true
  rm -f "$PLIST"
  echo "已移除开机自启"
  exit 0
fi

[[ -x "$BIN" ]] || ./build.sh
mkdir -p "$(dirname "$PLIST")"
cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$BIN</string>
    </array>
    <key>RunAtLoad</key><true/>
    <key>StandardErrorPath</key><string>/tmp/gupiao.log</string>
</dict>
</plist>
EOF
launchctl unload "$PLIST" 2>/dev/null || true
launchctl load "$PLIST"
echo "已注册开机自启: $PLIST"
