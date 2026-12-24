#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
: "${SHED_MEGA_PACKAGE:?Set SHED_MEGA_PACKAGE to the Mega.mlpackage from scripts/convert-mega.py or the Mega.mlmodelc from Shedcraft 0.1.1}"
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
python3 -I scripts/compile-mega.py "$SHED_MEGA_PACKAGE" "$stage"
xcodebuild -project Shedcraft.xcodeproj -scheme ShedApp -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath .build/Xcode CODE_SIGNING_ALLOWED=NO build
ditto .build/Xcode/Build/Products/Release/Shedcraft.app "$app"
mkdir -p "$app/Contents/Resources"
cp LICENSE ThirdPartyNotices.md "$app/Contents/Resources/"
scripts/check-weights.sh "$app/Contents/Resources"
model="$app/Contents/Resources/Mega.mlmodelc"
mv "$stage/Mega.mlmodelc" "$model"
sign=(--force --options runtime --entitlements scripts/audio.entitlements)
if [[ -n "$identity" ]]; then
    codesign "${sign[@]}" --timestamp --sign "$identity" "$app"
else
    # macOS remembers a microphone permission by signature. An ad-hoc one is new
    # for every build and asks again, so use a Developer ID if this Mac has one.
    found=$(security find-identity -v -p codesigning |
        awk '/"Developer ID Application: / && !id { id = $2 } END { print id }')
    echo "Local build only, signed with ${found:-an ad-hoc signature}"
    codesign "${sign[@]}" --timestamp=none --sign "${found:--}" "$app"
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
for file in coremldata.bin model.mil weights/weight.bin; do
    [[ -s "$model/$file" ]] || { echo "Missing compiled Mega resource: $file" >&2; exit 1; }
done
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
