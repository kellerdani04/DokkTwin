#!/bin/bash
# DokkTwin.app és DokkTwin.dmg készítése. macOS 14+ és Xcode Command Line Tools kell hozzá.
set -euo pipefail
cd "$(dirname "$0")"

if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "Hiányzik az Apple fordítója. A felugró ablakban telepítsd, majd futtasd újra ezt a szkriptet."
  xcode-select --install || true
  exit 1
fi

APP=build/DokkTwin.app
rm -rf build
mkdir -p "$APP/Contents/MacOS" build/dmg

swiftc -O -swift-version 5 -target arm64-apple-macos14.0 \
  -import-objc-header Sources/Bridge.h Sources/*.swift \
  -framework AppKit -framework IOKit -framework CoreGraphics -framework CoreMedia \
  -framework CoreVideo -framework QuartzCore -framework ScreenCaptureKit \
  -o "$APP/Contents/MacOS/DokkTwin"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>DokkTwin</string>
  <key>CFBundleIdentifier</key><string>local.dokktwin</string>
  <key>CFBundleExecutable</key><string>DokkTwin</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP"
cp -R "$APP" build/dmg/
cp LICENSES.txt build/dmg/
ln -s /Applications build/dmg/Applications
hdiutil create -volname DokkTwin -srcfolder build/dmg -format UDZO -ov build/DokkTwin.dmg
echo "Kész: $(pwd)/build/DokkTwin.dmg"
