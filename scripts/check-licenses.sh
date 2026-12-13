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
grep -rEinI "$pattern" Sources/ShedDSP/vendor/bungee > "$fixture/references"
LC_ALL=C sort "$fixture/references" | diff -u scripts/bungee-references.txt -
for build in Package.swift project.yml scripts/test-dsp.sh Shedcraft.xcodeproj/project.pbxproj; do
    grep -q EIGEN_MPL2_ONLY "$build"
done
scan --exclude-dir=bungee Sources Tests Package.swift project.yml Resources/Brand/web/fonts
if [[ $# -gt 0 ]]; then scan "$@"; fi
if grep -Eq '\.package[[:space:]]*\(|XCRemoteSwiftPackageReference' Package.swift Shedcraft.xcodeproj/project.pbxproj; then
    echo 'Unreviewed package dependency. Review licensing and extend the inventory.' >&2
    exit 1
fi
find Sources/ShedDSP/vendor Resources/Brand/web/fonts -type f | LC_ALL=C sort | xargs shasum -a 256 > "$fixture/current"
diff -u scripts/vendor.sha256 "$fixture/current"
echo 'Source scan and pinned vendor inventory passed'
