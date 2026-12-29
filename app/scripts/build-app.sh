#!/bin/sh
# Builds .build/VideoEdit.app, signed to run on this Mac only (ad hoc).
set -eu
cd "$(dirname "$0")/.."
swift build --product EditorApp
app=.build/VideoEdit.app
mkdir -p "$app/Contents/MacOS"
cp "$(swift build --show-bin-path)/EditorApp" "$app/Contents/MacOS/VideoEdit"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>VideoEdit</string>
  <key>CFBundleIdentifier</key><string>local.video-edit</string>
  <key>CFBundleName</key><string>Video Edit</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
codesign --force --sign - "$app"
echo "built app/$app"
