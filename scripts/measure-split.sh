#!/bin/bash
# Fresh process and model load per observation. Keep music and weights local.
set -euo pipefail
cd "$(dirname "$0")/.."
export SHED_SPLIT_BENCH=${1:?Specify fixture or an absolute song path}
export SHED_ONE_TRIAL=1
export CLANG_MODULE_CACHE_PATH="$PWD/.build/modules"
export SWIFTPM_MODULECACHE_OVERRIDE="$CLANG_MODULE_CACHE_PATH"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for trial in 1 2 3 4 5; do
    swift test --disable-sandbox --cache-path .build/cache --config-path .build/config \
        --security-path .build/security -Xswiftc -O -Xcxx -O3 --filter splitBenchmark > "$tmp/$trial.log" || {
        cat "$tmp/$trial.log"
        exit 1
    }
    grep '^Trial ' "$tmp/$trial.log" | tee -a "$tmp/results"
done
python3 - "$tmp/results" <<'PY'
import os, statistics, sys
rows = open(sys.argv[1]).read().splitlines()
print("Fake predictor" if os.environ["SHED_SPLIT_BENCH"] == "fixture" else "HTDemucs")
for label in ("seconds", "process high-water MiB"):
    values = [float(row.split()[-1]) for row in rows if label in row]
    assert len(values) == 5
    print(f"{label} n=5 {statistics.mean(values):.3f} ± {statistics.stdev(values):.3f}, max {max(values):.3f}")
PY
