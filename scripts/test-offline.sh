#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ ${1:-} != --already-restricted ]]; then
    exec sandbox-exec -p '(version 1)(allow default)(deny network-outbound)' "$0" --already-restricted
fi
python3 - <<'PY'
import errno, socket
with socket.socket() as sock:
    result = sock.connect_ex(("127.0.0.1", 1))
    if result not in (errno.EACCES, errno.EPERM):
        raise SystemExit(f"Outbound socket control failed ({result})")
    print(f"Outbound socket denied ({result})")
PY
export CLANG_MODULE_CACHE_PATH="$PWD/.build/modules"
export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"
# Run the AVFoundation and system archive fixtures serially. Keep C++ DSP
# optimized even in the test build, as in the standalone render probe.
swift test --no-parallel -Xcxx -O3 --scratch-path "${SHED_TEST_BUILD:-.build}" --disable-sandbox --cache-path .build/cache --config-path .build/config --security-path .build/security
# CI runs the sanitized DSP tests as their own job.
[[ -n ${SHED_SKIP_DSP:-} ]] || scripts/test-dsp.sh
