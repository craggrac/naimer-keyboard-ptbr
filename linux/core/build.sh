#!/bin/bash
# Builds naimer-core, the Mac app's typing logic (app/Sources/Core: the typist, the decoder client, both-Shift picks, holds)
# with the Linux engine in this folder, into OUT (default: linux/core/build/naimer-core).
#   linux/core/build.sh [OUT]
# Needs swiftc (SWIFTC, else on PATH, else ~/.local/share/swift/*/usr/bin/swiftc).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
CORE=$HERE/../../app/Sources/Core
OUT=${1:-$HERE/build/naimer-core}
SWIFTC=${SWIFTC:-$(command -v swiftc || ls -d "$HOME"/.local/share/swift/*/usr/bin/swiftc 2>/dev/null | tail -1)}
[ -x "$SWIFTC" ] || { echo "error: swiftc not found (install Swift for Linux, or set SWIFTC)" >&2; exit 1; }
# the Swift tarball for Ubuntu asks for libncurses.so.6; Arch names it libncursesw.so.6
COMPAT=$HOME/.local/share/swift/compat
if ! ldconfig -p 2>/dev/null | grep -q 'libncurses\.so\.6 ' && [ -e /usr/lib/libncursesw.so.6 ]; then
  mkdir -p "$COMPAT" && ln -sf /usr/lib/libncursesw.so.6 "$COMPAT/libncurses.so.6"
  export LD_LIBRARY_PATH=$COMPAT${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
fi
# Memory.swift and AuthGuard.swift read the Mac's process tables; MemoryLinux.swift and the engine stand in for them
SOURCES=$(ls "$CORE"/*.swift | grep -v -e '/Memory\.swift$' -e '/AuthGuard\.swift$')
mkdir -p "$(dirname "$OUT")"
"$SWIFTC" -O -swift-version 5 -module-name NaimerCore -static-stdlib $SOURCES "$HERE"/*.swift -o "$OUT"
echo "built $OUT"
