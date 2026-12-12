#!/bin/sh
# Buduje i uruchamia aplikację na świeżych folderach przykładowych.
cd "$(dirname "$0")/.."
D="${1:-/tmp/komandor-demo}"; shift
pkill -f "build/Build/Products/Debug/Komandor.app" || true
xcodebuild -project Komandor.xcodeproj -scheme Komandor -destination 'platform=macOS,arch=arm64' -derivedDataPath build build 2>&1 | grep -E "error:|warning: [^M]|\*\* "
rm -rf "$D"; tools/demo.sh "$D"
open -n build/Build/Products/Debug/Komandor.app --args -leftPath "$D/Galeria" -rightPath "$D/Dysk" "$@"
