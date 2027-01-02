#!/bin/bash
# 构建 DynamicEnabler.app 并打包为可拖拽安装的 DMG
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
APP="$ROOT/build/DynamicEnabler.app"
DIST="$ROOT/dist"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT/Info.plist" 2>/dev/null || echo 0.0.7)"
DMG="$DIST/DynamicEnabler-${VERSION}.dmg"

bash "$ROOT/build.sh"

STAGE="$(mktemp -d /tmp/DynamicEnabler_dmg.XXXXXX)"
trap 'rm -rf "$STAGE"' EXIT

echo "[打包] 准备 DMG 内容"
ditto "$APP" "$STAGE/DynamicEnabler.app"
ln -s /Applications "$STAGE/Applications"
cat > "$STAGE/使用说明.txt" <<'EOF'
将 DynamicEnabler.app 拖入右侧 Applications（应用程序）文件夹即可使用。

本软件完全无病毒，不含任何恶意代码；纯用户态实现，不需要修改 SIP，SIP 保持开启即可正常使用。
本软件不会修改系统文件、不会关闭系统保护、不会附加或改写任何系统进程。

首次打开时如果提示缺少权限，请按弹窗指引授予：
1. 辅助功能：用于实时读取系统通知横幅；
2. 完全磁盘访问权限：用于读取通知中心数据库进行去重与回退校验。
授权后无需重启应用，几秒内自动生效；SIP 始终保持开启。

鼠标移到屏幕顶部刘海区域即可显示灵动岛，移开自动收起。

应用支持从 GitHub 自动检查并同步下载新版本；可在灵动岛概览面板或菜单栏“检查 GitHub 更新”中查看更新状态。
EOF

mkdir -p "$DIST"
rm -f "$DMG"
echo "[打包] 生成 $DMG"
hdiutil create -volname "DynamicEnabler" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
echo "打包完成: $DMG"
