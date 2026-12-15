#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app_name=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleName' Packaging/Info.plist)
mkdir -p .build dist
stage=$(mktemp -d "$PWD/.build/$app_name.XXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/image/$app_name.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
minimum=$(plutil -extract LSMinimumSystemVersion raw Packaging/Info.plist)
sdk=$(xcrun --sdk macosx --show-sdk-path)
sdk_version=$(xcrun --sdk macosx --show-sdk-version)
target="arm64-apple-macosx$minimum"
args=(-c release --triple "$target" --sdk "$sdk")
# Keep the linked SDK independent of the minimum supported OS.
swift build "${args[@]}" --product Riai \
    -Xlinker -platform_version -Xlinker macos -Xlinker "$minimum" -Xlinker "$sdk_version"
bin=$(swift build "${args[@]}" --show-bin-path)
install -m 755 "$bin/Riai" "$app/Contents/MacOS/$app_name"
mkdir -p "$app/Contents/Helpers"
helper="$app/Contents/Helpers/RiaiRelaunch"
swiftc -O -sdk "$sdk" -target "$target" Scripts/Relaunch.swift -o "$helper"
codesign --force --sign - --timestamp=none "$helper"
install -m 644 Packaging/Info.plist "$app/Contents/Info.plist"
plutil -lint "$app/Contents/Info.plist"
for localization in Sources/Riai/Resources/*.lproj; do
    ditto "$localization" "$app/Contents/Resources/$(basename "$localization")"
done
for resource in Sources/Riai/Resources/Marks/*; do
    install -m 644 "$resource" "$app/Contents/Resources/$(basename "$resource")"
done
icon_source="Packaging/$app_name.icon"
swift Scripts/Icon.swift "$icon_source/Assets/Character.png" "$stage/$app_name.iconset"
iconutil -c icns "$stage/$app_name.iconset" -o "$app/Contents/Resources/$app_name.icns"
swift Scripts/Icon.swift "$icon_source/Assets/Character.png" "$stage/$app_name-dark.iconset" dark
iconutil -c icns "$stage/$app_name-dark.iconset" -o "$app/Contents/Resources/$app_name-dark.icns"
# Icon Composer variants require the asset catalog compiler from Xcode 26 or newer.
if xcrun --find actool >/dev/null 2>&1; then
    xcrun actool "$icon_source" --compile "$app/Contents/Resources" --app-icon "$app_name" \
        --output-partial-info-plist "$stage/icon-info.plist" \
        --target-device mac --minimum-deployment-target "$minimum" --platform macosx
    test -s "$app/Contents/Resources/Assets.car"
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconName string $app_name" "$app/Contents/Info.plist"
elif [[ -s Packaging/Assets.car ]]; then
    install -m 644 Packaging/Assets.car "$app/Contents/Resources/Assets.car"
    install -m 644 Packaging/IconCatalog-LICENSE.txt "$app/Contents/Resources/IconCatalog-LICENSE.txt"
    /usr/libexec/PlistBuddy -c 'Add :CFBundleIconName string Icon' "$app/Contents/Info.plist"
else
    echo "Xcode actool unavailable. Packaging the standard macOS icon."
fi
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
if [[ "${RIAI_SIGN_UPDATE:-0}" == 1 ]]; then
    version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Packaging/Info.plist)
    release="$app_name-$version.dmg"
    cp "dist/$app_name.dmg" "$stage/$release"
    swift Scripts/SignUpdate.swift "$stage/$release"
    (cd "$stage" && shasum -a 256 "$release" > "$release.sha256")
    mv "$stage/$release" "$stage/$release.sig" "$stage/$release.sha256" dist/
    echo "Upload $release, $release.sig and $release.sha256 to the v$version release."
fi
echo "Built $PWD/dist/$app_name.app and $PWD/dist/$app_name.dmg"
