#!/bin/sh
# Builds Lowkey.app next to this script.
set -e
cd "$(dirname "$0")"
[ -d /Applications/Xcode.app ] && export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
APP=Lowkey.app
mkdir -p "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/Info.plist"
xcrun swiftc -swift-version 5 -O -wmo -target "$(uname -m)-apple-macos14.0" Sources/*.swift -o "$APP/Contents/MacOS/Lowkey"
mkdir -p "$APP/Contents/Resources"
cp AppIcon.icns "$APP/Contents/Resources/"
if [ -d Voice ]; then mkdir -p "$APP/Contents/Resources/Voice"; rsync -a --delete Voice/ "$APP/Contents/Resources/Voice/"; fi
codesign --force --sign - "$APP"
echo "Built $APP"
