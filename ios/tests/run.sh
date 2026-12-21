#!/bin/bash
# Builds and runs the keyboard's portable tests (ios/tests/main.swift) with swiftc: on Linux the toolchain unpacked in
# ~/.local/share/swift (or SWIFTC), on macOS Xcode's. They need python3 (the word index and linux/naimer_linux.py).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
IOS=$(dirname "$HERE")
SWIFTC=${SWIFTC:-$(command -v swiftc || ls -d "$HOME"/.local/share/swift/*/usr/bin/swiftc 2>/dev/null | tail -1)}
[ -x "$SWIFTC" ] || { echo "error: swiftc not found (set SWIFTC)" >&2; exit 1; }
# the Swift tarball for Ubuntu asks for libncurses.so.6; Arch names it libncursesw.so.6 (see linux/core/build.sh)
COMPAT=$HOME/.local/share/swift/compat
[ -d "$COMPAT" ] && export LD_LIBRARY_PATH=$COMPAT${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
OUT=${TMPDIR:-/tmp}/naimer-keyboard-tests
"$SWIFTC" -O -swift-version 5 \
  "$IOS"/Shared/Columns.swift "$IOS"/Shared/SelectionWord.swift "$IOS"/Shared/WordIndex.swift \
  "$IOS"/Shared/Scheduler.swift "$IOS"/Shared/Link.swift \
  "$IOS"/Keyboard/KeyboardSession.swift "$IOS"/Keyboard/KeyboardLayout.swift \
  "$HERE"/TestSupport.swift "$HERE"/main.swift -o "$OUT"
"$OUT"
