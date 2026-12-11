#!/bin/bash
# Builds Sheaf for Mac as one app that runs on both Intel and Apple Silicon (macOS 13 or newer).
#   ./build.sh            → dist/Sheaf.app and dist/Sheaf-<version>-macos-universal.dmg
#                           (attach the .dmg to the GitHub release vX.Y.Z; the website links to it there)
#   ./build.sh --install  → also installs it to /Applications and opens it
# Needs Apple's Command Line Tools (xcode-select --install).
set -euo pipefail
cd "$(dirname "$0")"

VERSION="1.3.1"   # keep in step with the Sheaf release this build is attached to
BUNDLE_ID="io.github.webhookstudios.Sheaf"
# Signing with the same certificate every time keeps Sheaf's identity stable, so macOS keeps its
# Accessibility permission across rebuilds and updates. Without it each build counts as a new app.
SIGN_ID="webhookstudios Sheaf Signing"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
APP="$WORK/Sheaf.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" dist

for arch in x86_64 arm64; do
  swiftc -O -target "$arch-apple-macos13.0" \
    -framework Cocoa -framework Carbon -framework ServiceManagement \
    -o "$WORK/Sheaf-$arch" Sources/*.swift
done
lipo -create -output "$APP/Contents/MacOS/Sheaf" "$WORK/Sheaf-x86_64" "$WORK/Sheaf-arm64"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Sheaf</string>
  <key>CFBundleDisplayName</key><string>Sheaf</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>Sheaf</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>webhookstudios · GPL-2.0</string>
</dict>
</plist>
PLIST

SET="$WORK/AppIcon.iconset"
mkdir -p "$SET"
for s in 16 32 128 256 512; do
  sips -z $s $s Resources/AppIcon.png --out "$SET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) Resources/AppIcon.png --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$SET" -o "$APP/Contents/Resources/AppIcon.icns"

xattr -cr "$APP"
if security find-certificate -c "$SIGN_ID" >/dev/null 2>&1; then
  codesign --force --sign "$SIGN_ID" --identifier "$BUNDLE_ID" "$APP"
else
  echo "warning: signing certificate \"$SIGN_ID\" not found in the keychain; signing ad hoc."
  echo "         Accessibility permission will be asked for again after every build."
  codesign --force --sign - --identifier "$BUNDLE_ID" "$APP"
fi
codesign -dr - "$APP" 2>&1 | grep designated

DMG="dist/Sheaf-$VERSION-macos-universal.dmg"
rm -rf dist/Sheaf.app dist/*.dmg dist/*.zip
ditto "$APP" dist/Sheaf.app

# Disk image with the app and an Applications shortcut to drag it onto.
STAGE="$WORK/dmg"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/Sheaf.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "Sheaf" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG"
echo "Built $(pwd)/$DMG ($(du -h "$DMG" | cut -f1))"

if [ "${1:-}" = "--install" ]; then
  pkill -x Sheaf 2>/dev/null || true
  rm -rf /Applications/Sheaf.app
  ditto "$APP" /Applications/Sheaf.app
  open /Applications/Sheaf.app
  echo "Installed /Applications/Sheaf.app"
fi
