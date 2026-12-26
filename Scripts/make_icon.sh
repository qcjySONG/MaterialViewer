#!/bin/bash
# 从 Resources/icon-src/icon-art.png 重新生成 Resources/AppIcon.icns
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/Resources/icon-src/icon-art.png"
MASTER="$ROOT/Resources/icon-src/AppIcon-1024.png"
ICONSET="/tmp/AppIcon.iconset"

swiftc -O "$ROOT/Scripts/make_icon.swift" -o /tmp/make_icon
/tmp/make_icon "$SRC" "$MASTER"

rm -rf "$ICONSET" && mkdir -p "$ICONSET"
gen() { sips -z "$1" "$1" "$MASTER" --out "$ICONSET/$2.png" >/dev/null; }
gen 16   icon_16x16
gen 32   icon_16x16@2x
gen 32   icon_32x32
gen 64   icon_32x32@2x
gen 128  icon_128x128
gen 256  icon_128x128@2x
gen 256  icon_256x256
gen 512  icon_256x256@2x
gen 512  icon_512x512
gen 1024 icon_512x512@2x

iconutil -c icns "$ICONSET" -o "$ROOT/Resources/AppIcon.icns"
echo "==> icon built: $ROOT/Resources/AppIcon.icns"
