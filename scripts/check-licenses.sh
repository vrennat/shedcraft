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
scan Sources Tests Package.swift project.yml "$@"
if grep -Eq '\.package[[:space:]]*\(|XCRemoteSwiftPackageReference' Package.swift Shedcraft.xcodeproj/project.pbxproj; then
    echo 'Unreviewed package dependency. Review licensing and extend the inventory.' >&2
    exit 1
fi
find Sources/ShedDSP/vendor -type f | LC_ALL=C sort | while IFS= read -r file; do
    shasum -a 256 "$file"
done > "$fixture/current"
diff -u scripts/vendor.sha256 "$fixture/current"
echo 'Source scan and pinned vendor inventory passed'
