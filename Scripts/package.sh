#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product Aster
bin=$(swift build -c release --show-bin-path)
mkdir -p dist
stage=$(mktemp -d "$PWD/.build/Aster.XXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/image/Aster.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
install -m 755 "$bin/Aster" "$app/Contents/MacOS/Aster"
install -m 644 Packaging/Info.plist "$app/Contents/Info.plist"
plutil -lint "$app/Contents/Info.plist"
swift Scripts/Icon.swift "$stage/Aster.iconset"
iconutil -c icns "$stage/Aster.iconset" -o "$app/Contents/Resources/Aster.icns"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict --verbose=2 "$app"
if [[ -e dist/Aster.app ]]; then
    mv dist/Aster.app "$stage/previous.app"
fi
mv "$app" dist/Aster.app
ditto dist/Aster.app "$app"
ln -s /Applications "$stage/image/Applications"
hdiutil create -fs HFS+ -format UDZO -volname Aster -srcfolder "$stage/image" "$stage/Aster.dmg"
# DiskImages may hold an exclusive lock briefly after create returns.
for delay in 0 1 2 4; do
    sleep "$delay"
    if hdiutil verify "$stage/Aster.dmg" >/dev/null; then break; fi
    if [[ "$delay" == 4 ]]; then exit 1; fi
done
mv "$stage/Aster.dmg" dist/Aster.dmg
echo "Built $PWD/dist/Aster.app and $PWD/dist/Aster.dmg"
