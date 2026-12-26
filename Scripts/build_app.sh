#!/bin/bash
# 无 Xcode 构建：swiftc 直接编译所有源文件，再手工拼 .app 目录。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="MaterialViewer"
BUILD_DIR="$ROOT/build"
APP="$BUILD_DIR/$APP_NAME.app"
SDK="$(xcrun --show-sdk-path)"
TARGET="arm64-apple-macosx26.0"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$BUILD_DIR"

SOURCES=()
while IFS= read -r f; do SOURCES+=("$f"); done < <(find "$ROOT/Sources" -name '*.swift' | sort)

echo "==> compiling ${#SOURCES[@]} source files"
swiftc -O -parse-as-library \
    -target "$TARGET" \
    -sdk "$SDK" \
    -o "$APP/Contents/MacOS/$APP_NAME" \
    "${SOURCES[@]}"

cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
if [ -f "$ROOT/Resources/AppIcon.icns" ]; then
    cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

codesign --force --sign - "$APP" >/dev/null 2>&1 || echo "warn: codesign 失败，已跳过"

echo "==> built: $APP"
