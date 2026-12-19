#!/usr/bin/env python3
"""Sets aside some of your own typed prompts to measure the keyboard on the way you write.

    tools/user_bench.py OUT_DIR [--n 100] [--seed 1]

Takes N of the typed prompts in the support folder's prompts.jsonl (fixed, with accents, as the keyboard should write
them) and writes OUT_DIR/test.txt, one a line, and OUT_DIR/support/, a copy of the support folder without them, so the
app profiles built from it never saw the test lines. Then:

    NAIMER_SUPPORT=OUT_DIR/support tools/eval_decoder.py OUT_DIR/test.txt --app com.t3tools.T3Code

Your prompts stay on this machine: OUT_DIR is yours, nothing here is sent anywhere.
"""
import argparse
import json
import os
import random
import shutil
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(os.path.dirname(HERE), 'decoder'))
from homerow import lang as LANG  # noqa: E402
from homerow.keymap import KEY_OF  # noqa: E402


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('out')
    ap.add_argument('--n', type=int, default=100)
    ap.add_argument('--seed', type=int, default=1)
    ap.add_argument('--words', default='3,30', help='least and most words in a test line')
    a = ap.parse_args()
    lo, hi = map(int, a.words.split(','))
    src = LANG.SUPPORT
    rows = [json.loads(l) for l in open(os.path.join(src, 'prompts.jsonl'), encoding='utf-8') if l.strip()]
    edits = {}
    try:
        edits = json.load(open(os.path.join(src, 'prompts-edits.json'), encoding='utf-8'))
    except (OSError, ValueError):
        pass

    def text(r):
        e = edits.get(r.get('hash')) or {}
        if e.get('skip') or (e.get('kind') or r.get('kind')) != 'typed':
            return None
        t = ' '.join((e.get('text') or r.get('accented') or r.get('fixed') or '').split())
        return t if lo <= len(t.split()) <= hi and all(c == ' ' or c in KEY_OF for c in t) else None

    pool = [(r['hash'], text(r)) for r in rows]
    pool = [(h, t) for h, t in pool if t]
    random.Random(a.seed).shuffle(pool)
    test = pool[:a.n]
    held = {h for h, _ in test}
    os.makedirs(a.out, exist_ok=True)
    with open(os.path.join(a.out, 'test.txt'), 'w', encoding='utf-8') as f:
        f.write('# %d of your typed prompts, kept out of support/ beside this file\n' % len(test))
        f.writelines(t + '\n' for _, t in test)
    dst = os.path.join(a.out, 'support')
    shutil.rmtree(dst, ignore_errors=True)
    shutil.copytree(src, dst, ignore=shutil.ignore_patterns('place-*.txt', 'typed.jsonl', 'slips.json'))
    with open(os.path.join(dst, 'prompts.jsonl'), 'w', encoding='utf-8') as f:
        f.writelines(json.dumps(r, ensure_ascii=False) + '\n' for r in rows if r.get('hash') not in held)
    print('%d test lines of %d usable; profile copy in %s' % (len(test), len(pool), dst))


if __name__ == '__main__':
    main()
