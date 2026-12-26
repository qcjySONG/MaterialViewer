#!/bin/bash
# 安装到 /Applications，并向 LaunchServices 注册。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/build/MaterialViewer.app"
DEST="/Applications/MaterialViewer.app"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

if [ ! -d "$SRC" ]; then
    bash "$ROOT/Scripts/build_app.sh"
fi

pkill -x MaterialViewer 2>/dev/null || true
rm -rf "$DEST"
cp -R "$SRC" "$DEST"
"$LSREGISTER" -f "$DEST"

echo "installed: $DEST"
echo "打开一次，让系统认识到这个应用：open -a $DEST"
