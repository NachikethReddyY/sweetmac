#!/bin/bash
set -eu
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
app=.build/Sweetmac.app
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Artwork/Sweetmac.icns "$app/Contents/Resources/"
cp Licenses/libwebp.txt Licenses/dictation.txt Licenses/agent-logos.txt "$app/Contents/Resources/"
# yt-dlp travels inside the app, fetched once and checked against the release's own checksums.
tool=.build/vendor/yt-dlp_macos.zip
if [[ ! -f "$tool" ]]; then
    mkdir -p .build/vendor
    release=https://github.com/yt-dlp/yt-dlp/releases/latest/download
    curl -fsSL "$release/SHA2-256SUMS" -o .build/vendor/SHA2-256SUMS
    curl -fSL "$release/yt-dlp_macos.zip" -o "$tool.part"
    [[ "$(shasum -a 256 "$tool.part" | cut -d' ' -f1)" == "$(awk '$2=="yt-dlp_macos.zip"{print $1}' .build/vendor/SHA2-256SUMS)" ]] \
        || { echo "yt-dlp download was damaged" >&2; rm "$tool.part"; exit 1; }
    mv "$tool.part" "$tool"
fi
cp "$tool" "$app/Contents/Resources/"
# SwiftPM otherwise records the deployment target as the SDK version, disabling native glass.
swift build -c release --product Sweetmac \
  -Xlinker -platform_version -Xlinker macos -Xlinker 14.0 \
  -Xlinker "$(xcrun --sdk macosx --show-sdk-version)"
swift build -c release --product FolderPeekPreview
cp .build/release/Sweetmac "$app/Contents/MacOS/Sweetmac"
# llama.cpp, which runs Dictation's cleanup model, is a dynamic framework and travels inside the app.
mkdir -p "$app/Contents/Frameworks"
ditto .build/release/llama.framework "$app/Contents/Frameworks/llama.framework"
install_name_tool -add_rpath "@executable_path/../Frameworks" "$app/Contents/MacOS/Sweetmac" 2>/dev/null || true
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.nachikethreddyy.sweetmac</string>
    <key>CFBundleIconFile</key><string>Sweetmac.icns</string>
    <key>CFBundleName</key><string>Sweetmac</string>
    <key>CFBundleExecutable</key><string>Sweetmac</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.5.0</string>
    <key>CFBundleVersion</key><string>6</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>NSMicrophoneUsageDescription</key><string>Sweetmac records your voice for dictation, and for screen recordings when you enable the microphone.</string>
    <key>NSSpeechRecognitionUsageDescription</key><string>Sweetmac turns your speech into text on this Mac when you choose Apple speech for dictation.</string>
    <key>NSBluetoothAlwaysUsageDescription</key><string>Sweetmac shows in the notch when your Bluetooth devices connect or run low, and connects paired headphones when you ask it to in Switches.</string>
    <key>NSCameraUsageDescription</key><string>Glance checks for a face while history is visible. Screenshot can include your camera when you enable it for a recording, and the notch mirror shows it when you click it.</string>
    <key>NSRemindersFullAccessUsageDescription</key><string>Sweetmac adds your timers to Apple Reminders when you turn on sync, so your other devices can alert you.</string>
    <key>NSAppleEventsUsageDescription</key><string>Sweetmac reads the front browser tab to block websites during a focus session, shows and controls what Music or Spotify is playing, and opens Finder’s Get Info for a shelved file.</string>
    <key>NSCalendarsFullAccessUsageDescription</key><string>Sweetmac shows your next events in the notch and menu bar when you turn that on.</string>
    <key>NSPasteboardUsageDescription</key><string>Sweetmac reads new copies to show them in your local clipboard history.</string>
    <!-- Finder's right-click items (Sources/Sweetmac/Finder). -->
    <key>NSServices</key>
    <array>
        <dict>
            <key>NSMenuItem</key><dict><key>default</key><string>Convert with Sweetmac…</string></dict>
            <key>NSMessage</key><string>finderTool</string><key>NSUserData</key><string>convert</string>
            <key>NSPortName</key><string>Sweetmac</string><key>NSRequiredContext</key><dict/>
            <key>NSSendFileTypes</key><array><string>public.image</string><string>public.movie</string><string>public.audio</string></array>
        </dict>
        <dict>
            <key>NSMenuItem</key><dict><key>default</key><string>New Text File Here</string></dict>
            <key>NSMessage</key><string>finderTool</string><key>NSUserData</key><string>newText</string>
            <key>NSPortName</key><string>Sweetmac</string><key>NSRequiredContext</key><dict/>
            <key>NSSendFileTypes</key><array><string>public.item</string></array>
        </dict>
        <dict>
            <key>NSMenuItem</key><dict><key>default</key><string>Copy Path</string></dict>
            <key>NSMessage</key><string>finderTool</string><key>NSUserData</key><string>copyPath</string>
            <key>NSPortName</key><string>Sweetmac</string><key>NSRequiredContext</key><dict/>
            <key>NSSendFileTypes</key><array><string>public.item</string></array>
        </dict>
        <dict>
            <key>NSMenuItem</key><dict><key>default</key><string>Rename with Sweetmac…</string></dict>
            <key>NSMessage</key><string>finderTool</string><key>NSUserData</key><string>rename</string>
            <key>NSPortName</key><string>Sweetmac</string><key>NSRequiredContext</key><dict/>
            <key>NSSendFileTypes</key><array><string>public.item</string></array>
        </dict>
        <dict>
            <key>NSMenuItem</key><dict><key>default</key><string>Send to Notch Shelf</string></dict>
            <key>NSMessage</key><string>finderTool</string><key>NSUserData</key><string>shelf</string>
            <key>NSPortName</key><string>Sweetmac</string><key>NSRequiredContext</key><dict/>
            <key>NSSendFileTypes</key><array><string>public.item</string></array>
        </dict>
    </array>
</dict>
</plist>
PLIST
identity=-
if [[ "${1:-}" == "--install" ]]; then
    # A stable certificate lets macOS keep Screen Recording and other permissions between builds.
    identity=$(security find-identity -v -p codesigning | awk '/Apple Development/ { print $2; exit }')
    [[ -n "$identity" ]] || { echo "No Apple Development certificate found" >&2; exit 1; }
fi
codesign --force --sign "$identity" "$app/Contents/Frameworks/llama.framework"
Sources/FolderPeekPreview/embed.sh .build/release/FolderPeekPreview "$app" "$identity"
codesign --force --sign "$identity" "$app"
echo "Built $app"
if [[ "${1:-}" == "--site" ]]; then
    ditto -c -k --keepParent "$app" site/Sweetmac.zip
fi
if [[ "${1:-}" == "--install" ]]; then
    installed="/Applications/Sweetmac.app"
    [[ ! -e "$installed" ]] || mv "$installed" "$HOME/.Trash/Sweetmac $(date +%Y-%m-%d-%H%M%S).app"
    ditto "$app" "$installed"
    codesign --verify --strict "$installed"
    echo "Installed $installed"
fi
