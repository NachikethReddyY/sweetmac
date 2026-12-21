#!/bin/bash
set -eu
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
swift build -c release
app=.build/Sweetmac.app
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Artwork/Sweetmac.icns "$app/Contents/Resources/"
cp "$(swift build -c release --show-bin-path)/Sweetmac" "$app/Contents/MacOS/"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.nachikethreddyy.sweetmac</string>
    <key>CFBundleIconFile</key><string>Sweetmac.icns</string>
    <key>CFBundleName</key><string>Sweetmac</string>
    <key>CFBundleExecutable</key><string>Sweetmac</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.0</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSUIElement</key><true/>
    <key>NSPasteboardUsageDescription</key><string>Sweetmac reads new copies to show them in your local clipboard history.</string>
</dict>
</plist>
PLIST
codesign --force --sign - "$app"
echo "Built $app"
if [[ "${1:-}" == "--site" ]]; then
    ditto -c -k --keepParent "$app" site/Sweetmac.zip
fi
