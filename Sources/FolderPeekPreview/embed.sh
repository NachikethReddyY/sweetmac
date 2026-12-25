#!/bin/bash
# Puts the Quick Look extension inside an app: embed.sh <built executable> <app> <signing identity>
# Sign the app itself afterwards, since its signature covers this one.
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
appex="$2/Contents/PlugIns/FolderPeekPreview.appex"
rm -rf "$appex"
mkdir -p "$appex/Contents/MacOS"
cp "$1" "$appex/Contents/MacOS/FolderPeekPreview"
cp "$here/Info.plist" "$appex/Contents/Info.plist"
# An extension has to carry the same version as its app.
for key in CFBundleShortVersionString CFBundleVersion; do
    plutil -replace "$key" -string "$(plutil -extract "$key" raw "$2/Contents/Info.plist")" "$appex/Contents/Info.plist"
done
# macOS only loads extensions that are sandboxed.
codesign --force --sign "$3" --entitlements "$here/FolderPeek.entitlements" "$appex"
