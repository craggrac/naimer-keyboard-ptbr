#!/usr/bin/env bash
# The beam of tiny/*.swift now against BASE's (default HEAD): the same answers, and the time of stats.beam, on public text
# only: short lines (tools/ptbr/casual-test.txt), long lines (tweets-test.txt, casual lines four at a time) and a
# synthetic profile with punctuation, digits and capitals; ten keys, 26 keys and one hand (linux/tiny/Allowed.swift),
# personal list decoder/lang/pt/front-casual.txt; plus random beams (tests/beam/main.swift). Fails on any answer that
# differs. CPU only; LOCK=FILE runs each measurement under flock FILE.
#   tiny/tests/beam/ab.sh [MODEL] [REPEATS]       (default ~/.local/share/naimer-keyboard/tiny/naimer.bin, 5)
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
TINY=$(cd "$HERE/../.." && pwd)
ROOT=$(dirname "$TINY")
MODEL=${1:-$HOME/.local/share/naimer-keyboard/tiny/naimer.bin}
REPEATS=${2:-5}
BASE=${BASE:-HEAD}
SWIFTC=${SWIFTC:-$(ls -d "$HOME"/.local/share/swift/*/usr/bin 2>/dev/null | head -1)/swiftc}
COMPAT=$HOME/.local/share/swift/compat
[ -d "$COMPAT" ] && export LD_LIBRARY_PATH=$COMPAT${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
OUT=$(mktemp -d "${TMPDIR:-/tmp}/tiny-beam-ab.XXXXXX")
trap 'rm -rf "$OUT"' EXIT

# the two module sources: BASE's TinyDecoder.swift and TinyLM.swift, every other file as it is now
mkdir -p "$OUT/base" "$OUT/new"
cp "$TINY"/*.swift "$OUT/base/"
cp "$TINY"/*.swift "$OUT/new/"
for f in TinyDecoder.swift TinyLM.swift; do git -C "$ROOT" show "$BASE:tiny/$f" > "$OUT/base/$f"; done
for v in base new; do
    "$SWIFTC" -O -swift-version 5 -module-name BeamAB "$OUT/$v"/*.swift "$ROOT/linux/tiny/Allowed.swift" \
        "$TINY/tests/TinyChecks.swift" "$HERE/main.swift" -o "$OUT/beamab-$v"
done

python3 - "$ROOT" "$OUT" <<'EOF'
import random, sys
root, out = sys.argv[1], sys.argv[2]
def lines(f):
    return [' '.join(l.split()) for l in open(f, encoding='utf-8') if l.strip() and not l.startswith('#')]
casual = lines(f'{root}/tools/ptbr/casual-test.txt')
tweets = lines(f'{root}/tools/ptbr/tweets-test.txt')
open(f'{out}/short.txt', 'w').write('\n'.join(l for l in casual if len(l.split()) <= 5) + '\n')
longs = [l for l in tweets if len(l.split()) >= 12] + [' '.join(casual[i:i + 4]) for i in range(0, 80, 4)]
open(f'{out}/long.txt', 'w').write('\n'.join(longs) + '\n')
# punctuation glued and alone, digits, capitals, quotes: pieces of several n-gram tokens
r = random.Random(7)
marks = [',', '.', '?', '!', '...', ':', ';', '?!', ')']
extra = ['18h30', '#42', '(ok)', '"não"', '3x', 'PC-2', '100%', 'R$50', 'e-mail', 'Tá?']
punct = []
for l in casual[:60] + tweets[:40]:
    w = l.split()
    for i in range(len(w)):
        if r.random() < 0.3:
            w[i] += r.choice(marks)
        if r.random() < 0.08:
            w[i] = r.choice(extra)
        if r.random() < 0.1:
            w[i] = w[i].capitalize()
    punct.append(' '.join(w)[0].upper() + ' '.join(w)[1:])
open(f'{out}/punct.txt', 'w').write('\n'.join(punct) + '\n')
EOF

lock() { if [ -n "${LOCK:-}" ]; then flock "$LOCK" "$@"; else "$@"; fi; }
for set in short long punct; do
    for ((i = 0; i < REPEATS; i++)); do
        for v in base new; do
            lock "$OUT/beamab-$v" "$MODEL" "$OUT/$set.txt" "$ROOT/decoder/lang/pt/front-casual.txt" \
                > "$OUT/$set-$v-$i.txt" 2>> "$OUT/$set-$v.ms"
        done
    done
done

python3 - "$OUT" "$REPEATS" <<'EOF'
import filecmp, json, sys
out, n = sys.argv[1], int(sys.argv[2])
bad = 0
print(f'{"set":6} {"mode":19} {"base ms":>9} {"new ms":>9} {"x":>6}   (stats.beam, best of {n})')
for s in ['short', 'long', 'punct']:
    for i in range(n):
        for v in ['base', 'new']:
            if not filecmp.cmp(f'{out}/{s}-base-0.txt', f'{out}/{s}-{v}-{i}.txt', shallow=False):
                a, b = open(f'{out}/{s}-base-0.txt').readlines(), open(f'{out}/{s}-{v}-{i}.txt').readlines()
                k = next((j for j, (x, y) in enumerate(zip(a, b)) if x != y), min(len(a), len(b)))
                print(f'DIFFERENT ANSWERS: {s} {v} run {i}, answer {k}: {a[k:k + 1]} vs {b[k:k + 1]}')
                bad += 1
    ms = {v: [json.loads(l) for l in open(f'{out}/{s}-{v}.ms')] for v in ['base', 'new']}
    for m in ms['base'][0]:
        b, w = min(r[m] for r in ms['base']), min(r[m] for r in ms['new'])
        print(f'{s:6} {m:19} {b:9.2f} {w:9.2f} {b / max(w, 1e-9):6.2f}')
    print(f'{s:6} answers: {sum(1 for _ in open(f"{out}/{s}-base-0.txt"))}, identical' if not bad else '')
print('BEAM A/B', 'OK' if bad == 0 else 'FAILED')
sys.exit(1 if bad else 0)
EOF
