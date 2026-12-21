#!/bin/bash
# Builds naimer-tiny, the decoder process for the tiny model (linux/tiny), with the model's own Swift module
# (TinyDecoder: tiny/*.swift at the top of this repository, shared with the iPhone), into OUT
# (default: linux/tiny/build/naimer-tiny).
#   linux/tiny/build.sh [OUT]
# TINY_SRC: another folder with the module's *.swift (no main). Needs swiftc (SWIFTC, else on PATH, else
# ~/.local/share/swift/*/usr/bin/swiftc). SWIFT_FLAGS: more flags for swiftc.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
SRC=${TINY_SRC:-$HERE/../../tiny}
OUT=${1:-$HERE/build/naimer-tiny}
SWIFTC=${SWIFTC:-$(command -v swiftc || ls -d "$HOME"/.local/share/swift/*/usr/bin/swiftc 2>/dev/null | tail -1)}
[ -x "$SWIFTC" ] || { echo "error: swiftc not found (install Swift for Linux, or set SWIFTC)" >&2; exit 1; }
shopt -s nullglob
MODULE=("$SRC"/*.swift)
[ ${#MODULE[@]} -gt 0 ] || { echo "error: the tiny model's Swift module is not in $SRC (set TINY_SRC)" >&2; exit 3; }
grep -lE '^\s*(final\s+)?class\s+TinyDecoder\b' "${MODULE[@]}" >/dev/null \
    || { echo "error: $SRC has no class TinyDecoder" >&2; exit 3; }
# the Swift tarball for Ubuntu asks for libncurses.so.6; Arch names it libncursesw.so.6 (as linux/core/build.sh)
COMPAT=$HOME/.local/share/swift/compat
if ! ldconfig -p 2>/dev/null | grep -q 'libncurses\.so\.6 ' && [ -e /usr/lib/libncursesw.so.6 ]; then
  mkdir -p "$COMPAT" && ln -sf /usr/lib/libncursesw.so.6 "$COMPAT/libncurses.so.6"
  export LD_LIBRARY_PATH=$COMPAT${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
fi
mkdir -p "$(dirname "$OUT")"
# shellcheck disable=SC2086
"$SWIFTC" -O -swift-version 5 -module-name NaimerTiny -static-stdlib ${SWIFT_FLAGS:-} \
    "${MODULE[@]}" "$HERE"/Keys.swift "$HERE"/Bridge.swift "$HERE"/Personal.swift "$HERE"/Lexicon.swift \
    "$HERE"/Serve.swift "$HERE"/main.swift -o "$OUT"
echo "built $OUT"
