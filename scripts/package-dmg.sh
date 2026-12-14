#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/check-licenses.sh
out="$PWD/.build/distribution"
mkdir -p "$out"
stage=$(mktemp -d "$out/stage.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
image="$out/Shedcraft.dmg"
app="$stage/Shedcraft.app"
identity=${SHED_DEVELOPER_ID:-}
profile=${SHED_NOTARY_PROFILE:-}
if [[ -n "$profile" && -z "$identity" ]]; then
    echo "Notarization requires SHED_DEVELOPER_ID" >&2
    exit 2
fi
if [[ -e "$image" || -L "$image" ]]; then
    echo "Move the previous $image before packaging" >&2
    exit 2
fi
xcodebuild -project Shedcraft.xcodeproj -scheme ShedApp -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath .build/Xcode CODE_SIGNING_ALLOWED=NO build
ditto .build/Xcode/Build/Products/Release/Shedcraft.app "$app"
mkdir -p "$app/Contents/Resources"
cp LICENSE ThirdPartyNotices.md "$app/Contents/Resources/"
cp Sources/ShedDSP/vendor/bungee/LICENSE "$app/Contents/Resources/Bungee-LICENSE.txt"
sed '/^\*\//q' Sources/ShedDSP/vendor/bungee/pffft/pffft.c > "$app/Contents/Resources/PFFFT-LICENSE.txt"
for library in stretch signalsmith-linear; do
    cp "Sources/ShedDSP/vendor/$library/LICENSE.txt" "$app/Contents/Resources/$library-LICENSE.txt"
done
scripts/check-weights.sh "$app/Contents/Resources"
sign=(--force --options runtime --entitlements scripts/audio.entitlements)
if [[ -n "$identity" ]]; then
    codesign "${sign[@]}" --timestamp --sign "$identity" "$app"
else
    echo "Local ad-hoc build only"
    codesign "${sign[@]}" --timestamp=none --sign - "$app"
fi
codesign --verify --strict "$app"
if [[ -n "$profile" ]]; then
    ditto -c -k --keepParent "$app" "$stage/app.zip"
    xcrun notarytool submit "$stage/app.zip" --keychain-profile "$profile" --wait
    rm "$stage/app.zip"
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
    spctl --assess --type execute --verbose "$app"
fi
ln -s /Applications "$stage/Applications"
hdiutil create -volname Shedcraft -srcfolder "$stage" -format UDZO "$image"
if [[ -n "$identity" ]]; then
    codesign --timestamp --sign "$identity" "$image"
fi
if [[ -n "$profile" ]]; then
    xcrun notarytool submit "$image" --keychain-profile "$profile" --wait
    xcrun stapler staple "$image"
    xcrun stapler validate "$image"
    spctl --assess --type open --context context:primary-signature --verbose "$image"
fi
hdiutil verify "$image"
printf '%s\n' "$image"
