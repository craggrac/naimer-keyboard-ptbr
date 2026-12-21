#!/bin/bash
# Tests of the tiny decoder on Linux, all in temporary folders (nothing installed is read or changed):
#   1. the bridge's own tests (linux/tiny/test/main.swift), no model;
#   2. naimer-tiny built with TinyDecoder (tiny/ at the top of the repository, else TINY_SRC, else the stand-in in
#      linux/tiny/test/double) and spoken to over its JSON lines (protocol_test.py);
#   3. naimer-core built from this repository: which decoder it starts (select_test.py), the PC's and the iPhone's ten
#      keys read as letters only, marks only as typed with their own keys (phone_test.py), and lines typed through it
#      with the tiny decoder (tools/core_sim.py --decoder tiny); with a real model, fixed lines with and without marks
#      in every way of typing, one hand's marks typed with its mirror's keys (hands_test.py).
#   linux/tiny/test/run.sh [--quick]     --quick: only 1 and 2
# NAIMER_TINY_MODEL: a real model for steps 2 and 3 (with TINY_SRC or tiny/ holding the real module).
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
TINY=$(dirname "$HERE")
ROOT=$(cd "$TINY/../.." && pwd)
SWIFTC=${SWIFTC:-$(command -v swiftc || ls -d "$HOME"/.local/share/swift/*/usr/bin/swiftc 2>/dev/null | tail -1)}
[ -x "$SWIFTC" ] || { echo "error: swiftc not found (set SWIFTC)" >&2; exit 1; }
COMPAT=$HOME/.local/share/swift/compat
[ -d "$COMPAT" ] && export LD_LIBRARY_PATH=$COMPAT${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
export SWIFTC
OUT=$(mktemp -d "${TMPDIR:-/tmp}/naimer-tiny-tests.XXXXXX")
trap 'rm -rf "$OUT"' EXIT

echo "== 1. bridge"
"$SWIFTC" -O -swift-version 5 "$ROOT"/app/Sources/Core/Keys.swift "$ROOT"/linux/core/KeyMaps.swift "$TINY"/Columns.swift \
    "$TINY"/Bridge.swift "$TINY"/Personal.swift "$TINY"/Lexicon.swift "$TINY"/Serve.swift "$HERE"/main.swift \
    -o "$OUT/bridge-tests"
"$OUT/bridge-tests"

echo "== 2. naimer-tiny over its JSON lines"
if [ -n "${TINY_SRC:-}" ]; then SRC=$TINY_SRC
elif compgen -G "$ROOT/tiny/*.swift" >/dev/null; then SRC=$ROOT/tiny
else SRC=$HERE/double; echo "(the tiny model's module is not in $ROOT/tiny: the stand-in TinyDecoder)"
fi
# a build's warnings (and the static Foundation's linker notes) only when it fails
quiet() { "$@" > "$OUT/build.log" 2>&1 || { cat "$OUT/build.log" >&2; return 1; }; }
quiet env TINY_SRC="$SRC" "$TINY"/build.sh "$OUT/naimer-tiny"
DOUBLE=()
if [ "$SRC" = "$HERE/double" ]; then
    printf 'NAIMER-TINY-DOUBLE\n' > "$OUT/naimer.bin"
    MODEL=$OUT/naimer.bin
    DOUBLE=(--double)
else
    MODEL=${NAIMER_TINY_MODEL:?the real module needs NAIMER_TINY_MODEL, the model file}
fi
python3 "$HERE"/protocol_test.py "$OUT/naimer-tiny" "$MODEL" "${DOUBLE[@]}"
printf 'damaged\n' > "$OUT/bad.bin"
"$HERE"/cli_test.sh "$OUT/naimer-tiny" "$MODEL" "$OUT/bad.bin"
[ "${1:-}" = --quick ] && exit 0

echo "== 3. naimer-core"
quiet "$ROOT"/linux/core/build.sh "$OUT/naimer-core"
python3 "$HERE"/select_test.py "$OUT/naimer-core" "$OUT/naimer-tiny" "$MODEL" "${DOUBLE[@]}"
python3 "$HERE"/phone_test.py "$OUT/naimer-core" "$OUT/naimer-tiny" "$MODEL" "${DOUBLE[@]}"
[ ${#DOUBLE[@]} -eq 0 ] && python3 "$HERE"/hands_test.py "$OUT/naimer-core" "$OUT/naimer-tiny" "$MODEL"
if [ ${#DOUBLE[@]} -gt 0 ]; then
    # the stand-in reads these words; a real model is measured on your own lines instead (linux/README.md)
    printf 'olá tudo bem\nvamos testar o teclado novo hoje\nOi, tudo bem?\n' > "$OUT/lines.txt"
    for more in "" --shifts --retype; do
        env -u NAIMER_SUPPORT python3 "$ROOT"/tools/core_sim.py "$OUT/lines.txt" --core "$OUT/naimer-core" --decoder tiny \
            --tiny-server "$OUT/naimer-tiny" --tiny-model "$MODEL" --warm 0.5 --pace 0.05 --show --expect 1 $more
    done
fi
echo "all tiny decoder tests passed"
