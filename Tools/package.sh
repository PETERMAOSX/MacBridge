#!/bin/bash
# Package the signed app without changing its signature or including local build files.
set -euo pipefail
cd "$(dirname "$0")/.."
app=${1:-.build/image/MacBridge.app}
version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
cmp Info.plist "$app/Contents/Info.plist"
codesign --verify --strict --verbose=2 "$app"
lipo -verify_arch arm64 "$app/Contents/MacOS/MacBridge"
mkdir -p .build dist
work=$(mktemp -d .build/package.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
mkdir "$work/image"
ditto --noextattr --noqtn "$app" "$work/image/MacBridge.app"
codesign --verify --strict "$work/image/MacBridge.app"
ln -s /Applications "$work/image/Applications"
cp -X docs/USAGE.md "$work/image/使用说明.txt"
cp -X LICENSE "$work/image/LICENSE.txt"
name="MacBridge-$version-arm64.dmg"
hdiutil create -quiet -volname MacBridge -srcfolder "$work/image" -format UDZO "$work/$name"
hdiutil verify -quiet "$work/$name"
mv "$work/$name" "dist/$name"
(cd dist && shasum -a 256 "$name" >SHA256SUMS && shasum -a 256 -c SHA256SUMS)
