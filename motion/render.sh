#!/bin/bash
set -eu
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
SWEETMAC_ARTWORK="$PWD/public" swift test --package-path .. --filter DemoTests
browser="${CHROME:-$(node -p "require('playwright').chromium.executablePath()")}"
npx remotion still index.jsx Clipboard ../site/assets/poster.jpg --frame=56 --browser-executable="$browser"
npx remotion render index.jsx Clipboard ../site/assets/clipboard.mp4 --browser-executable="$browser" --concurrency=4 --crf=16
