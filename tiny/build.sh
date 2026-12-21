#!/usr/bin/env bash
# Builds tinybench (tools/tinybench), the Linux tests (tests/) and the kernels' tests (tests/kernel) with the Swift
# toolchain, from tiny/*.swift.
#   SWIFTC=/path/to/swiftc tiny/build.sh       (default: ~/.local/share/swift/*/usr/bin/swiftc)
#   tiny/build.sh stub    the same against tests/AccelerateStub (build/stub/): runs the Accelerate branch on Linux
# TINY_X86_64_V3 (x86-64 Linux, not with stub): auto (default) links in TinyNet.swift's SIMD kernels compiled again for
# x86-64-v3 (AVX2) when this machine's loader has that level, 1 always (a build for other machines: they run only
# where the loader has it), 0 never (the portable kernels alone).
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
# the x86-64-v3 kernels: TinyKernels as the module TinyNetV3; without them (no nm, a compiler that does not build them,
# or symbols that are not their own: a weak copy of generic code the linker could also take for the portable kernels)
# the portable kernels alone
V3=${TINY_X86_64_V3:-auto}
rm -rf "$OUT/v3"
if [ "${1:-}" != stub ] && [ "$V3" != 0 ] && [ "$(uname -sm)" = "Linux x86_64" ] && { [ "$V3" = 1 ] ||
        /lib64/ld-linux-x86-64.so.2 --help 2>/dev/null | grep -q 'x86-64-v3 (supported'; }; then
    mkdir -p "$OUT/v3"
    if command -v nm >/dev/null && "$SWIFTC" -O -swift-version 5 -parse-as-library -module-name TinyNetV3 \
            -D TINY_KERNEL_ONLY -Xcc -march=x86-64-v3 -emit-module -emit-module-path "$OUT/v3/TinyNetV3.swiftmodule" \
            -c TinyNet.swift -o "$OUT/v3/TinyNetV3.o" && [ -z "$(nm --defined-only "$OUT/v3/TinyNetV3.o" |
            awk '$2 ~ /^[A-Z]$/ && $0 !~ /9TinyNetV3/ && $3 != "__swift_reflection_version"')" ]; then
        FLAGS+=(-D TINY_X86_64_V3 -I "$OUT/v3" "$OUT/v3/TinyNetV3.o")
    else
        echo "warning: no x86-64-v3 kernels (TINY_X86_64_V3): the portable ones alone" >&2
    fi
fi
"$SWIFTC" "${FLAGS[@]}" -module-name TinyBench *.swift tools/tinybench/main.swift -o "$OUT/tinybench"
"$SWIFTC" "${FLAGS[@]}" -module-name TinyTests *.swift tests/*.swift -o "$OUT/tinytests"
"$SWIFTC" "${FLAGS[@]}" -module-name KernelTests *.swift tests/kernel/main.swift -o "$OUT/kerneltests"
