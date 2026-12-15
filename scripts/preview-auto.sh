#!/bin/bash
# Local preview only. Keep the preview's bundle ID and library separate from the release.
set -euo pipefail
cd "$(dirname "$0")/.."
model="${1:?Pass the path to Mega.mlpackage produced by convert-mega.py}"
test -f "$model/Manifest.json"
root="$PWD/.build"
mkdir -p "$root/review"
xcodebuild -project Shedcraft.xcodeproj -scheme ShedApp -configuration Release \
    -derivedDataPath "$root/Xcode" -destination 'generic/platform=macOS' \
    PRODUCT_BUNDLE_IDENTIFIER=org.shedcraft.macos.auto-preview \
    SWIFT_ACTIVE_COMPILATION_CONDITIONS=SHED_PREVIEW CODE_SIGNING_ALLOWED=NO build
scripts/check-render.sh
stage=$(mktemp -d "$root/review/stage.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/Shedcraft Auto.app"
ditto "$root/Xcode/Build/Products/Release/Shedcraft.app" "$app"
plutil -remove CFBundleDocumentTypes "$app/Contents/Info.plist"
plutil -remove UTExportedTypeDeclarations "$app/Contents/Info.plist"
plutil -insert CFBundleDisplayName -string 'Shedcraft Auto' "$app/Contents/Info.plist"
xcrun coremlcompiler compile "$model" "$app/Contents/Resources"
test -f "$app/Contents/Resources/Mega.mlmodelc/coremldata.bin"
cp ThirdPartyNotices.md LICENSE "$app/Contents/Resources/"
codesign --force --sign - "$app"
codesign --verify --strict --deep "$app"
dest="$root/review/Shedcraft Auto.app"
if [[ -e "$dest" ]]; then
    mv "$dest" "$stage/previous.app"
fi
mv "$app" "$dest"
printf '%s\n' "$dest"
