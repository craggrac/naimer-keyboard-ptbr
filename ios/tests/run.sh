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
OUT_DIR=$(mktemp -d "${TMPDIR:-/tmp}/naimer-keyboard-tests.XXXXXX")
trap 'rm -rf "$OUT_DIR"' EXIT
OUT=$OUT_DIR/tests
# the decoder the keyboard ships, the module shared with the PC: tiny/*.swift at the top of the repository (only those,
# as in project.yml: not tiny/tests or tiny/tools), or NAIMER_TINY_DIR. Required: there is no stand-in.
TINY_DIR=${NAIMER_TINY_DIR:-$IOS/../tiny}
shopt -s nullglob
TINY=("$TINY_DIR"/*.swift)
shopt -u nullglob
[ ${#TINY[@]} -gt 0 ] || { echo "error: no decoder module at $TINY_DIR/*.swift (set NAIMER_TINY_DIR)" >&2; exit 1; }
"$SWIFTC" -O -swift-version 5 \
  "$IOS"/Shared/Columns.swift "$IOS"/Shared/SelectionWord.swift "$IOS"/Shared/WordIndex.swift \
  "$IOS"/Shared/Scheduler.swift "$IOS"/Shared/Link.swift "$IOS"/Shared/KeyboardMode.swift \
  "$IOS"/Keyboard/KeyboardSession.swift "$IOS"/Keyboard/KeyboardLayout.swift "$IOS"/Keyboard/SymbolPlane.swift \
  "$IOS"/Keyboard/LocalDecoding.swift "$IOS"/Keyboard/TypoCorrector.swift "$IOS"/Keyboard/PersonalWords.swift \
  "$IOS"/Keyboard/TypedText.swift "$IOS"/Keyboard/Suggestions.swift \
  "${TINY[@]}" "$HERE"/TestSupport.swift "$HERE"/TypoTests.swift "$HERE"/SuggestionTests.swift \
  "$HERE"/TouchTests.swift "$HERE"/PersonalTests.swift "$HERE"/PersonalEval.swift "$HERE"/main.swift -o "$OUT"
# the counts of made-up prompts, made and checked by the script that makes the person's
python3 "$HERE"/personal_test.py "$OUT_DIR/personal.bin"
# only built, to that path (ios/tests/personal_eval.py runs it)
[ -z "${NAIMER_TESTS_BUILD:-}" ] || { cp "$OUT" "$NAIMER_TESTS_BUILD"; exit 0; }
# the weights are optional (never in git): with them, main.swift also types through the real decoder and measures it
NAIMER_TINY_MODEL=${NAIMER_TINY_MODEL:-$TINY_DIR/naimer.bin} NAIMER_TEST_COUNTS=$OUT_DIR/personal.bin "$OUT"
