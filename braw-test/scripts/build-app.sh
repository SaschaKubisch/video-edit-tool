#!/bin/sh
# Builds build/BrawTest.app, signed to run locally (ad hoc).
set -eu
cd "$(dirname "$0")/.."
swift build -c release --product BrawApp
app=build/BrawTest.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$(swift build -c release --show-bin-path)/BrawApp" "$app/Contents/MacOS/BrawApp"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>BrawApp</string>
  <key>CFBundleIdentifier</key><string>local.braw-test</string>
  <key>CFBundleName</key><string>BrawTest</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
codesign --force --sign - "$app"
codesign --verify --strict "$app"
echo "built $app"
