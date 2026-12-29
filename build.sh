#!/bin/bash
# Builds Screenshot Shelf and installs it in ~/Applications.
set -euo pipefail
cd "$(dirname "$0")"
APP="$HOME/Applications/Screenshot Shelf.app"
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
B="$TMP/app"; mkdir -p "$B/Contents/MacOS" "$B/Contents/Resources" "$TMP/i.iconset"
# Both kinds of Mac, built side by side.
swiftc -O -swift-version 5 -target arm64-apple-macosx14.0 main.swift search.swift markup.swift -o "$TMP/arm" & ARM=$!
swiftc -O -swift-version 5 -target x86_64-apple-macosx14.0 main.swift search.swift markup.swift -o "$TMP/intel" & INTEL=$!
wait $ARM; wait $INTEL
lipo -create "$TMP/arm" "$TMP/intel" -output "$B/Contents/MacOS/ScreenshotShelf"
swift icon.swift "$TMP/icon.png"
for s in 16 32 128 256 512; do
  sips -z $s $s "$TMP/icon.png" --out "$TMP/i.iconset/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$TMP/icon.png" --out "$TMP/i.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$TMP/i.iconset" -o "$B/Contents/Resources/icon.icns"
cat > "$B/Contents/Info.plist" <<'P'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>Screenshot Shelf</string>
<key>CFBundleIdentifier</key><string>local.screenshot-shelf</string>
<key>CFBundleExecutable</key><string>ScreenshotShelf</string>
<key>CFBundleIconFile</key><string>icon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.2</string>
<key>CFBundleVersion</key><string>3</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
<key>NSDesktopFolderUsageDescription</key><string>To show the screenshots saved on your Desktop.</string>
<key>NSDocumentsFolderUsageDescription</key><string>To show the screenshots saved in Documents.</string>
<key>NSFileProviderDomainUsageDescription</key><string>To show the screenshots saved in iCloud Drive.</string>
</dict></plist>
P
plutil -lint "$B/Contents/Info.plist" >/dev/null
codesign --force --sign - "$B"
mkdir -p "$HOME/Applications"; rm -rf "$APP"; mv "$B" "$APP"
echo "Installed: $APP"
