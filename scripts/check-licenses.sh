#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
pattern='(^|[^[:alnum:]])((A|L)?GPL)([^[:alnum:]]|$)|GNU[[:space:]]+((Affero|Lesser|Library)[[:space:]]+)?General Public License'
scan() {
    local status=0
    grep -rEinI "$pattern" "$@" || status=$?
    case "$status" in
        0) echo 'Disallowed license' >&2; return 1 ;;
        1) return 0 ;;
        *) return "$status" ;;
    esac
}
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
printf '%s\n' 'SPDX-License-Identifier: GPL-3.0-only' > "$fixture/LICENSE"
if scan "$fixture/LICENSE" >"$fixture/result.log" 2>&1; then
    echo 'GPL control escaped detection' >&2; exit 1
fi
grep -q 'GPL-3.0-only' "$fixture/result.log"
rm -f "$fixture/result.log"
echo 'Rejected GPL-3.0 control'
# Compare the complete set of upstream license references. MPL section
# 1.12, Eigen provenance and upstream README text mention other licenses.
grep -rEinI "$pattern" Sources Tests Package.swift project.yml Resources/Brand/web/fonts Models > "$fixture/references"
LC_ALL=C sort "$fixture/references" | diff -u scripts/bungee-references.txt -
for build in Package.swift project.yml scripts/test-dsp.sh Shedcraft.xcodeproj/project.pbxproj; do
    grep -q EIGEN_MPL2_ONLY "$build"
done
# The catalog must stay identical to the supplied artwork. Check the model
# exclusion against a positive control before scanning the build inputs.
diff -r Resources/Brand/macOS/AppIcon.appiconset Resources/Assets.xcassets/AppIcon.appiconset
weights='\.(mlmodelc?|mlpackage|safetensors|onnx|pth|pt|ckpt|th|npz|tflite|bin)([./]|$)'
printf '%s\n' 'Models/mock.mlpackage/Data' | grep -Eiq "$weights"
find Models Sources Resources -print > "$fixture/inputs"
if grep -Ei "$weights" "$fixture/inputs"; then
    echo "Model weights must stay out of the build" >&2; exit 1
fi
test "$(find Models -type f)" = Models/registry.json
if [[ $# -gt 0 ]]; then scan "$@"; fi
if grep -Eq '\.package[[:space:]]*\(|XCRemoteSwiftPackageReference' Package.swift Shedcraft.xcodeproj/project.pbxproj; then
    echo 'Unreviewed package dependency. Review licensing and extend the inventory.' >&2
    exit 1
fi
find Sources/ShedDSP/vendor Resources/Brand/web/fonts Tests/Fixtures/musicxml -type f | LC_ALL=C sort | xargs shasum -a 256 > "$fixture/current"
diff -u scripts/vendor.sha256 "$fixture/current"
echo 'Source scan and pinned vendor inventory passed'
scripts/check-weights.sh
scripts/generate-notices.sh | diff -u ThirdPartyNotices.md -
