#!/usr/bin/env bash
# Builds tinybench (tools/tinybench) and the Linux tests (tests/) with the Swift toolchain, from tiny/*.swift.
#   SWIFTC=/path/to/swiftc tiny/build.sh       (default: ~/.local/share/swift/*/usr/bin/swiftc)
#   tiny/build.sh stub    the same against tests/AccelerateStub (build/stub/): runs the Accelerate branch on Linux
set -euo pipefail
cd "$(dirname "$0")"
SWIFTC=${SWIFTC:-$(ls -d "$HOME"/.local/share/swift/*/usr/bin 2>/dev/null | head -1)/swiftc}
if [ -d "$HOME/.local/share/swift/compat" ]; then
    export LD_LIBRARY_PATH="$HOME/.local/share/swift/compat${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
fi
FLAGS=(-O -swift-version 5)
OUT=build
if [ "${1:-}" = stub ]; then
    OUT=build/stub
    mkdir -p "$OUT"
    "$SWIFTC" -O -swift-version 5 -parse-as-library -emit-library -emit-module -module-name Accelerate \
        -emit-module-path "$OUT/Accelerate.swiftmodule" tests/AccelerateStub/Accelerate.swift -o "$OUT/libAccelerate.so"
    FLAGS+=(-I "$OUT" -L "$OUT" -lAccelerate -Xlinker -rpath -Xlinker "$PWD/$OUT")
fi
mkdir -p "$OUT"
"$SWIFTC" "${FLAGS[@]}" -module-name TinyBench *.swift tools/tinybench/main.swift -o "$OUT/tinybench"
"$SWIFTC" "${FLAGS[@]}" -module-name TinyTests *.swift tests/*.swift -o "$OUT/tinytests"
