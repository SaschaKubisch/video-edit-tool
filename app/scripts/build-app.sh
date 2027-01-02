#!/bin/sh
# Builds .build/VideoEdit.app, signed to run on this Mac only (ad hoc).
# APP and BUNDLE_ID give the smoke and check runs their own copy: what macOS remembers for an
# app (recent films, unsaved films to bring back) then never mixes with the owner's.
# CONFIG=release builds the optimised app; without it the build is a debug build.
set -eu
cd "$(dirname "$0")/.."
config=${CONFIG:-debug}
swift build -c "$config" --product EditorApp
app=${APP:-.build/VideoEdit.app}
mkdir -p "$app/Contents/MacOS"
cp "$(swift build -c "$config" --show-bin-path)/EditorApp" "$app/Contents/MacOS/VideoEdit"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>VideoEdit</string>
  <key>CFBundleIdentifier</key><string>local.video-edit</string>
  <key>CFBundleDocumentTypes</key>
  <array><dict>
    <key>CFBundleTypeName</key><string>Video Edit Film</string>
    <key>CFBundleTypeRole</key><string>Editor</string>
    <key>LSHandlerRank</key><string>Owner</string>
    <key>LSItemContentTypes</key><array><string>local.video-edit.film</string></array>
    <key>NSDocumentClass</key><string>FilmDocument</string>
  </dict></array>
  <key>UTExportedTypeDeclarations</key>
  <array><dict>
    <key>UTTypeIdentifier</key><string>local.video-edit.film</string>
    <key>UTTypeDescription</key><string>Video Edit Film</string>
    <key>UTTypeConformsTo</key><array><string>public.json</string></array>
    <key>UTTypeTagSpecification</key>
    <dict><key>public.filename-extension</key><array><string>videoedit</string></array></dict>
  </dict></array>
  <key>CFBundleName</key><string>Video Edit</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
if [ -n "${BUNDLE_ID:-}" ]; then
    plutil -replace CFBundleIdentifier -string "$BUNDLE_ID" "$app/Contents/Info.plist"
fi
codesign --force --sign - "$app"
echo "built app/$app"
