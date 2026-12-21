#!/bin/bash
# Builds naimer-tiny, the decoder process for the tiny model (linux/tiny), with the model's own Swift module
# (TinyDecoder: tiny/*.swift at the top of this repository, shared with the iPhone) and naimer-core's key maps
# (app/Sources/Core/Keys.swift, linux/core/KeyMaps.swift), into OUT (default: linux/tiny/build/naimer-tiny).
#   linux/tiny/build.sh [OUT]
# TINY_SRC: another folder with the module's *.swift (no main): this repository's tiny/ as it is now (Allowed.swift
# reads some of TinyDecoder's insides), or a stand-in with its own decode(allowed:context:personal:). Needs swiftc
# (SWIFTC, else on PATH, else ~/.local/share/swift/*/usr/bin/swiftc). SWIFT_FLAGS: more flags for swiftc.
# TINY_X86_64_V3 (x86-64): auto (default) links in the module's SIMD kernels compiled again for x86-64-v3 (AVX2) when
# this machine's loader has that level, 1 always (a build for other machines: they run only where the loader has
# it), 0 never (a build with the portable kernels alone).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
SRC=${TINY_SRC:-$ROOT/tiny}
OUT=${1:-$HERE/build/naimer-tiny}
SWIFTC=${SWIFTC:-$(command -v swiftc || ls -d "$HOME"/.local/share/swift/*/usr/bin/swiftc 2>/dev/null | tail -1)}
[ -x "$SWIFTC" ] || { echo "error: swiftc not found (install Swift for Linux, or set SWIFTC)" >&2; exit 1; }
shopt -s nullglob
MODULE=("$SRC"/*.swift)
[ ${#MODULE[@]} -gt 0 ] || { echo "error: the tiny model's Swift module is not in $SRC (set TINY_SRC)" >&2; exit 3; }
grep -lE '^\s*(final\s+)?class\s+TinyDecoder\b' "${MODULE[@]}" >/dev/null \
    || { echo "error: $SRC has no class TinyDecoder" >&2; exit 3; }
# reading with what each key may read (26 keys, one hand): the module's own, else linux/tiny/Allowed.swift
grep -q 'func decode(allowed:' "${MODULE[@]}" || MODULE+=("$HERE"/Allowed.swift)
# the Swift tarball for Ubuntu asks for libncurses.so.6; Arch names it libncursesw.so.6 (as linux/core/build.sh)
COMPAT=$HOME/.local/share/swift/compat
if ! ldconfig -p 2>/dev/null | grep -q 'libncurses\.so\.6 ' && [ -e /usr/lib/libncursesw.so.6 ]; then
  mkdir -p "$COMPAT" && ln -sf /usr/lib/libncursesw.so.6 "$COMPAT/libncurses.so.6"
  export LD_LIBRARY_PATH=$COMPAT${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
fi
mkdir -p "$(dirname "$OUT")"
# the x86-64-v3 kernels (TinyNet.swift's TinyKernels as the module TinyNetV3); without them (no nm, a compiler that does
# not build them, or symbols that are not their own: a weak copy of generic code the linker could also take for the
# portable kernels) the portable kernels alone
V3=${TINY_X86_64_V3:-auto} V3FLAGS=()
if [ "$V3" != 0 ] && [ "$(uname -m)" = x86_64 ] && grep -q TINY_KERNEL_ONLY "$SRC/TinyNet.swift" 2>/dev/null && {
        [ "$V3" = 1 ] || /lib64/ld-linux-x86-64.so.2 --help 2>/dev/null | grep -q 'x86-64-v3 (supported'; }; then
    V3DIR=$(mktemp -d "${TMPDIR:-/tmp}/naimer-tiny-v3.XXXXXX")
    trap 'rm -rf "$V3DIR"' EXIT
    if command -v nm >/dev/null && "$SWIFTC" -O -swift-version 5 -parse-as-library -module-name TinyNetV3 \
            -D TINY_KERNEL_ONLY -Xcc -march=x86-64-v3 -emit-module -emit-module-path "$V3DIR/TinyNetV3.swiftmodule" \
            -c "$SRC/TinyNet.swift" -o "$V3DIR/TinyNetV3.o" && [ -z "$(nm --defined-only "$V3DIR/TinyNetV3.o" |
            awk '$2 ~ /^[A-Z]$/ && $0 !~ /9TinyNetV3/ && $3 != "__swift_reflection_version"')" ]; then
        V3FLAGS=(-D TINY_X86_64_V3 -I "$V3DIR" "$V3DIR/TinyNetV3.o")
    else
        echo "warning: no x86-64-v3 kernels (TINY_X86_64_V3): the portable ones alone" >&2
    fi
fi
# shellcheck disable=SC2086
"$SWIFTC" -O -swift-version 5 -module-name NaimerTiny -static-stdlib ${SWIFT_FLAGS:-} "${V3FLAGS[@]}" \
    "${MODULE[@]}" "$ROOT"/app/Sources/Core/Keys.swift "$ROOT"/linux/core/KeyMaps.swift \
    "$HERE"/Columns.swift "$HERE"/Bridge.swift "$HERE"/Personal.swift "$HERE"/Lexicon.swift \
    "$HERE"/Serve.swift "$HERE"/main.swift -o "$OUT"
echo "built $OUT"
