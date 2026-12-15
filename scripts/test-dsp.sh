#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
compiler=${CXX:-clang++}
flags=()
if [[ ${1:-} == --rtsan ]]; then
    if ! "$compiler" -fsanitize=realtime -x c++ -fsyntax-only /dev/null 2>/dev/null; then
        compiler="$(brew --prefix llvm)/bin/clang++"
    fi
    flags=(-fsanitize=realtime -DRTSAN)
fi
"$compiler" -std=c++20 -O3 -isysroot "$(xcrun --show-sdk-path)" \
    -ISources/ShedDSP/include \
    ${flags[@]+"${flags[@]}"} Sources/ShedDSP/*.cpp Tests/ShedDSPTests/main.cpp \
    -framework Accelerate -framework AudioToolbox -o .build/ShedDSPTests
.build/ShedDSPTests
"$compiler" -std=c++20 -O3 -ISources/ShedDSP/include -ISources/ShedDSP \
    Sources/ShedDSP/Graph.cpp Tests/ShedDSPTests/Loop.cpp -o .build/LoopTest
.build/LoopTest
