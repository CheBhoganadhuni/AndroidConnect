#!/bin/bash
# Builds the Mac app and a zip ready to attach to a GitHub release. Both land in dist/.
# The version comes from MacApp/Resources/Info.plist.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
APP="$ROOT/dist/AndroidConnect.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$ROOT/MacApp/Resources/Info.plist")"

echo "Building Android Connect $VERSION for Mac…"
cd "$ROOT/MacApp"
swift build -c release --product AndroidConnect
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/AndroidConnect" "$APP/Contents/MacOS/"
cp Resources/AppIcon.icns Resources/MenuIcon.svg "$APP/Contents/Resources/"
cp Resources/Info.plist "$APP/Contents/"
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"

ZIP="$ROOT/dist/AndroidConnect-v$VERSION-mac.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
echo "Done:"
echo "  $APP"
echo "  $ZIP"
