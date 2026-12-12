#!/bin/sh
# Buduje aplikację i uruchamia testy.
cd "$(dirname "$0")/.." && xcodebuild -project Komandor.xcodeproj -scheme Komandor -destination 'platform=macOS,arch=arm64' -derivedDataPath build build test 2>&1 | grep -E "error:|warning: [^M]|✘|✔ Test run|\*\* |recorded an issue|failed" | grep -v CacheDelete | sort -u | head -${1:-60}
