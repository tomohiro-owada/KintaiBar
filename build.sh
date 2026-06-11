#!/bin/bash
# KintaiBar をビルドして .app バンドルに組み立てる
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release

APP=build/KintaiBar.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/KintaiBar "$APP/Contents/MacOS/KintaiBar"
cp Info.plist "$APP/Contents/Info.plist"

# UNUserNotificationCenter はバンドル + 署名が必要なので ad-hoc 署名する
codesign --force --deep -s - "$APP"

echo "✅ Built: $APP"
echo "起動:        open $APP"
echo "常用するなら: cp -r $APP /Applications/ して /Applications から起動"
