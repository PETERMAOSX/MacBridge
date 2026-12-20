#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app=".build/image/MacBridge.app"
mkdir -p .build/MacBridge.iconset "$app/Contents/MacOS" "$app/Contents/Resources"
swift Tools/Icon.swift
iconutil -c icns .build/MacBridge.iconset -o "$app/Contents/Resources/MacBridge.icns"
plutil -lint Info.plist
cp Info.plist "$app/Contents/"
swiftc -swift-version 5 -O -target arm64-apple-macosx14.0 Sources/*.swift -o "$app/Contents/MacOS/MacBridge"
# Ad-hoc by default. A stable SIGN_ID (optionally from SIGN_KEYCHAIN) keeps
# macOS privacy permissions across updates.
codesign --force --sign "${SIGN_ID:--}" ${SIGN_KEYCHAIN:+--keychain "$SIGN_KEYCHAIN"} --options runtime "$app"
./Tools/package.sh "$app"
