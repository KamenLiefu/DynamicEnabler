#!/bin/bash
# 构建 DynamicEnabler.app（纯用户态，不修改系统文件，不需要关闭 SIP）
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD_DIR="$ROOT/build"
APP="$BUILD_DIR/DynamicEnabler.app"
CONTENTS="$APP/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"

echo "[1/4] 准备应用目录"
rm -rf "$APP"
mkdir -p "$MACOS" "$RESOURCES"

echo "[2/4] 编译 Swift 应用"
xcrun swiftc -swift-version 5 -O \
  -target arm64-apple-macos14.0 \
  -framework AppKit -framework SwiftUI -framework CoreAudio -framework CoreMediaIO -framework SystemConfiguration -framework IOKit -framework Foundation \
  -lsqlite3 \
  "$ROOT"/sources/*.swift \
  -o "$MACOS/DynamicEnabler"

echo "[3/4] 编译 MediaRemote 桥接动态库并复制资源"
clang -fobjc-arc -fblocks -dynamiclib -framework Foundation \
  "$ROOT/sources/MediaRemoteBridge.m" \
  -o "$RESOURCES/libDynamicIslandBridge.dylib"
cp "$ROOT/sources/mrbridge.pl" "$RESOURCES/mrbridge.pl"
cp "$ROOT/Info.plist" "$CONTENTS/Info.plist"
if [ -f "$ROOT/assets/AppIcon.icns" ]; then
  cp "$ROOT/assets/AppIcon.icns" "$RESOURCES/AppIcon.icns"
fi
plutil -lint "$CONTENTS/Info.plist" >/dev/null

echo "[4/4] 临时签名"
# 使用固定的 designated requirement，避免每次重新构建后完全磁盘访问权限失效
codesign --force --deep --sign - --timestamp=none \
  --identifier local.dynamic-island.enabler \
  --requirements '=designated => identifier "local.dynamic-island.enabler"' \
  "$APP" >/dev/null 2>&1 \
  || codesign --force --deep --sign - --timestamp=none "$APP" >/dev/null 2>&1 || true
echo "构建完成: $APP"
