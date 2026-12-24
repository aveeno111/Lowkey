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
# The icon: AppIcon.icon fills the whole tile, and actool also makes the version older systems use.
ICON=$(mktemp -d)
# Full paths: actool works in the background and reads relative ones from the wrong folder.
xcrun actool "$PWD/AppIcon.icon" --compile "$ICON" --app-icon AppIcon --platform macosx --minimum-deployment-target 14.0 --output-partial-info-plist "$ICON/partial.plist" >/dev/null
[ -f "$ICON/Assets.car" ] || { echo "The icon could not be built"; exit 1; }
cp "$ICON/Assets.car" "$ICON/AppIcon.icns" "$APP/Contents/Resources/"
rm -rf "$ICON"
if [ -d Voice ]; then mkdir -p "$APP/Contents/Resources/Voice"; rsync -a --delete Voice/ "$APP/Contents/Resources/Voice/"; fi
# Set LOWKEY_SIGN to one of your own certificates to stay signed in to Spotify when you update. A certificate can hold
# your name and email, so leave it unset for a copy you share.
codesign --force --sign "${LOWKEY_SIGN:--}" "$APP"
echo "Built $APP"
