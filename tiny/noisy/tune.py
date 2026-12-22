#!/usr/bin/env python3
"""Validation of a model that reads slips, the keyboard's way (tinybench type): public dev lines typed word by word, a
slip in some words, each word closed by a space and an edit of it put in place as the iPhone's session does.

    ~/.cache/naimer-tiny/venv/bin/python tiny/noisy/tune.py MODEL.bin [--lines 300] [--grid "kappa=-4,-6;alpha_e=0.2,0.4"]

Lines: the phase-1 dev lines of wc48_user and tw (pack.py dev/: never trained on, kept apart from the iOS test's
tweets), in lower case, letters and spaces only, 4 to 30 words. Each word of 4 letters or more gets one slip with
probability 1/3, the kind drawn uniformly (any key of the word, as the tests' hand does). Reports, for each setting,
the words read right (all, the slipped ones, those typed right) with the slips and with the lines typed right, against
decode alone (no edits). Only public text; nothing is written but the summary on stdout (and --out).
"""
import argparse
import itertools
import json
import lzma
import os
import subprocess
import sys
import tempfile

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
TINY = os.path.dirname(HERE)
sys.path.insert(0, HERE)
import noise  # noqa: E402  (puts tiny/py on the path)
import cols  # noqa: E402

PACK = os.path.expanduser('~/.cache/naimer-tiny/noisy/pack')


def lines_of(pack, n):
    out = []
    for name in ('wc48_user', 'tw'):
        with lzma.open(os.path.join(pack, 'dev', name + '.txt.xz'), 'rt', encoding='utf-8') as f:
            got = []
            for l in f:
                w = [''.join(c for c in t.lower() if c.isalpha()) for t in l.split()]
                w = [x for x in w if x and cols.code(x)]
                if 4 <= len(w) <= 30:
                    got.append(w)
        out += got[:n // 2]
    return out


def slipped(lines, seed=11):
    rng = np.random.default_rng(seed)
    jobs, marks = [], []
    for words in lines:
        keys, mk = [], []
        for w in words:
            k = cols.code(w)
            s = False
            if len(w) >= 4 and rng.random() < 1 / 3:
                for _ in range(8):
                    got = noise.slip([(c, False) for c in k], noise.KINDS[int(rng.integers(4))], rng)
                    if got is not None:
                        k, s = ''.join(c for c, _ in got[0]), True
                        break
            keys.append(k)
            mk.append(s)
        jobs.append(keys)
        marks.append(mk)
    return jobs, marks


def bench(model, cmd, jobs, extra):
    with tempfile.TemporaryDirectory() as d:
        jp, op = os.path.join(d, 'j.jsonl'), os.path.join(d, 'o.jsonl')
        with open(jp, 'w') as f:
            for j in jobs:
                f.write(json.dumps(j, ensure_ascii=False) + '\n')
        subprocess.run([os.path.join(TINY, 'build', 'tinybench'), cmd, model, jp, op, '--letters', *extra], check=True,
                       stderr=subprocess.DEVNULL)
        return [json.loads(l) for l in open(op)]


def score(lines, marks, outs):
    r = dict(words=0, right=0, slips=0, slips_right=0, clean=0, clean_right=0, lines_right=0)
    for words, mk, o in zip(lines, marks, outs):
        got = o['got'].split(' ')
        ok_line = len(got) == len(words)
        for i, w in enumerate(words):
            ok = ok_line and got[i] == w
            r['words'] += 1
            r['right'] += ok
            if mk[i]:
                r['slips'] += 1
                r['slips_right'] += ok
            else:
                r['clean'] += 1
                r['clean_right'] += ok
        r['lines_right'] += ok_line and got == words
    pct = lambda a, b: round(100 * a / max(1, b), 2)
    r.update(all_pct=pct(r['right'], r['words']), slip_pct=pct(r['slips_right'], r['slips']),
             clean_pct=pct(r['clean_right'], r['clean']))
    return r


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('model')
    ap.add_argument('--pack', default=PACK)
    ap.add_argument('--lines', type=int, default=300)
    ap.add_argument('--grid', default='')
    ap.add_argument('--threads', default='4')
    ap.add_argument('--out', default='')
    a = ap.parse_args()
    lines = lines_of(a.pack, a.lines)
    keys, marks = slipped(lines)
    clean_marks = [[False] * len(w) for w in lines]
    th = ['--threads', a.threads]
    res = dict(lines=len(lines), words=sum(map(len, lines)), slips=sum(map(sum, marks)), runs=[])
    # decode alone: the keys as typed, read at the end
    base = bench(a.model, 'decode', [dict(keys=' '.join(k)) for k in keys], th)
    base_clean = bench(a.model, 'decode', [dict(keys=' '.join(cols.code(w) for w in l)) for l in lines], th)
    res['decode'] = dict(slipped=score(lines, marks, base), clean=score(lines, clean_marks, base_clean))
    print('decode', json.dumps(res['decode']), flush=True)
    axes = [(kv.split('=')[0], kv.split('=')[1].split(',')) for kv in filter(None, a.grid.split(';'))]
    for combo in itertools.product(*[v for _, v in axes]) if axes else [()]:
        sets = ','.join('%s=%s' % (k, v) for (k, _), v in zip(axes, combo))
        extra = th + (['--set', sets] if sets else [])
        o1 = bench(a.model, 'type', [dict(words=k) for k in keys], extra)
        o2 = bench(a.model, 'type', [dict(words=[cols.code(w) for w in l]) for l in lines], extra)
        run = dict(set=sets, slipped=score(lines, marks, o1), clean=score(lines, clean_marks, o2),
                   edits_slipped=sum(o['edited'] for o in o1), edits_clean=sum(o['edited'] for o in o2))
        res['runs'].append(run)
        print(sets or 'file', json.dumps(run), flush=True)
    if a.out:
        json.dump(res, open(a.out, 'w'), indent=1)


if __name__ == '__main__':
    main()
