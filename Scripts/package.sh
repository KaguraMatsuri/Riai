#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app_name=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleName' Packaging/Info.plist)
swift build -c release --product Aster
bin=$(swift build -c release --show-bin-path)
mkdir -p dist
stage=$(mktemp -d "$PWD/.build/$app_name.XXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/image/$app_name.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$bin/Aster" "$app/Contents/MacOS/$app_name"
install -m 644 Packaging/Info.plist "$app/Contents/Info.plist"
plutil -lint "$app/Contents/Info.plist"
swift Scripts/Icon.swift "$stage/$app_name.iconset"
iconutil -c icns "$stage/$app_name.iconset" -o "$app/Contents/Resources/$app_name.icns"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict --verbose=2 "$app"
if [[ -e "dist/$app_name.app" ]]; then
    mv "dist/$app_name.app" "$stage/previous.app"
fi
mv "$app" "dist/$app_name.app"
ditto "dist/$app_name.app" "$app"
ln -s /Applications "$stage/image/Applications"
hdiutil create -fs HFS+ -format UDZO -volname "$app_name" -srcfolder "$stage/image" "$stage/$app_name.dmg"
# DiskImages may hold an exclusive lock briefly after create returns.
for delay in 0 1 2 4; do
    sleep "$delay"
    if hdiutil verify "$stage/$app_name.dmg" >/dev/null; then break; fi
    if [[ "$delay" == 4 ]]; then exit 1; fi
done
mv "$stage/$app_name.dmg" "dist/$app_name.dmg"
echo "Built $PWD/dist/$app_name.app and $PWD/dist/$app_name.dmg"
