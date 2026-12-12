#!/bin/zsh
set -e
cd "$(dirname "$0")"
APP=build/ShotSort.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp Info.plist "$APP/Contents/Info.plist"
[ -f Resources/AppIcon.icns ] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
swiftc -O -swift-version 5 -framework AppKit -framework MetalKit -framework CoreImage Sources/*.swift -o "$APP/Contents/MacOS/ShotSort"
KC="$HOME/Library/Keychains/dev-signing.keychain-db"
PWFILE="$HOME/.config/dev-signing/keychain-password"
if [ -f "$PWFILE" ] && security unlock-keychain -p "$(cat "$PWFILE")" "$KC" 2>/dev/null; then
  codesign --force --sign "Local Code Signing" --keychain "$KC" "$APP" >/dev/null
else
  codesign --force --sign - "$APP" >/dev/null
fi
echo "built $APP"
