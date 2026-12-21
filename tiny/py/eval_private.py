#!/usr/bin/env python3
"""Accuracy of tiny/*.swift on your own prompts, without leakage; only totals are printed and saved.

    ~/.cache/naimer-tiny/venv/bin/python tiny/py/eval_private.py MODEL.bin [--grid alpha=0.2,0.3;lam=0.85,0.93]
        [--set k=v,..] [--context] [--latency] [--out results.json]

Data (never copied into the repository; the jobs and answers live in ~/.cache/naimer-tiny/phase2/private):
    prompts   SUPPORT/prompts.jsonl (default ~/.cache/naimer-tiny/support-clean, the copy without the test lines),
              only kind "typed" (voice and other left out), prompts-edits.json applied
    test      BENCH/test.txt, the 60 held-out lines; every prompt sharing a 6-word run with one (or holding a short one
              whole) is left out of everything
Folds: the typed prompts that are 3-30 words of column characters are split in 5 by hash. For fold f the personal list
is every other prompt that shares no 6-word run with a fold-f line; the weights (--grid) for fold f are the ones that
read the other four folds best (nested cross-validation). The test is read once, personal = all prompts, with the
weights that read the five folds best.

--context: lines of 6+ words split in half, the first half given as context, the second typed; against the second
half typed alone. --latency: every key of the test lines typed in turn (the keyboard's case), ms per key.
"""
import argparse
import collections
import itertools
import json
import os
import re
import subprocess
import sys
import unicodedata
import zlib

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
TINY = os.path.dirname(HERE)
sys.path.insert(0, HERE)
import cols  # noqa: E402
from pub import CACHE, lm_tokens  # noqa: E402

BENCH = os.path.expanduser(os.environ.get('NAIMER_BENCH') or '~/.local/share/naimer-keyboard/bench')
PRIV = os.path.join(CACHE, 'phase2', 'private')


def norm(s):
    return ' '.join(s.split())


def grams(text, n=6):
    t = [x.lstrip('+') or x for x in lm_tokens(text)]
    return {tuple(t[i:i + n]) for i in range(len(t) - n + 1)}


class Overlap:
    def __init__(self, held):
        self.g = set().union(*(grams(h) for h in held)) if held else set()
        self.short = [' %s ' % ' '.join(lm_tokens(h)) for h in held if len(lm_tokens(h)) < 6]

    def hits(self, text):
        if grams(text) & self.g:
            return True
        t = ' %s ' % ' '.join(lm_tokens(text))
        return any(s in t for s in self.short)


def evalable(text):
    return 3 <= len(text.split()) <= 30 and all(c == ' ' or c in cols.KEY_OF for c in text)


def fold_of(h, k=5):
    return zlib.crc32(h.encode()) % k


def load(support):
    test = [norm(l) for l in open(os.path.join(BENCH, 'test.txt'), encoding='utf-8') if l.strip() and not l.startswith('#')]
    rows = [json.loads(l) for l in open(os.path.join(support, 'prompts.jsonl'), encoding='utf-8') if l.strip()]
    try:
        edits = json.load(open(os.path.join(support, 'prompts-edits.json'), encoding='utf-8'))
    except (OSError, ValueError):
        edits = {}
    ov = Overlap(test)
    pers, dropped = [], collections.Counter()
    seen = set()
    for r in rows:
        e = edits.get(r.get('hash')) or {}
        kind = e.get('kind') or r.get('kind')
        if kind != 'typed':
            dropped[kind or 'none'] += 1
            continue
        if e.get('skip'):
            dropped['skip'] += 1
            continue
        t = norm(e.get('text') or r.get('accented') or r.get('text') or '')
        if not t:
            continue
        if ov.hits(t):
            dropped['test overlap'] += 1
            continue
        if t in seen:
            dropped['repeat'] += 1
            continue
        seen.add(t)
        pers.append((r['hash'], t))
    return test, pers, dict(dropped)


def fold_fold(s):
    return ''.join(c for c in unicodedata.normalize('NFD', s) if unicodedata.category(c) != 'Mn').lower()


def score(pairs):
    words = right = rightf = lines = 0
    for want, got in pairs:
        ww, gw = want.split(), got.split()
        words += len(ww)
        right += sum(g == w for g, w in zip(gw, ww))
        rightf += sum(fold_fold(g) == fold_fold(w) for g, w in zip(gw, ww))
        lines += got == want
    n = max(1, len(pairs))
    return dict(lines=len(pairs), words=words, word_acc=round(right / max(1, words), 4),
                word_acc_folded=round(rightf / max(1, words), 4), line_acc=round(lines / n, 4))


def kinds(pairs):
    k = collections.Counter()
    for want, got in pairs:
        for w, g in zip(want.split(), got.split()):
            if w == g:
                continue
            if w.lower() == g.lower():
                k['case'] += 1
            elif fold_fold(w) == fold_fold(g):
                k['accent only'] += 1
            elif any(not c.isalpha() for c in w + g):
                k['punctuation'] += 1
            else:
                k['other word'] += 1
    return dict(k)


def run(model, jobs, sets, extra, tag):
    os.makedirs(PRIV, mode=0o700, exist_ok=True)
    jp, op, sp = (os.path.join(PRIV, tag + x) for x in ('-jobs.jsonl', '-out.jsonl', '-sets.json'))
    with open(jp, 'w', encoding='utf-8') as f:
        for j in jobs:
            f.write(json.dumps(j, ensure_ascii=False) + '\n')
    with open(sp, 'w', encoding='utf-8') as f:
        json.dump(sets, f, ensure_ascii=False)
    bench = os.environ.get('TINYBENCH') or os.path.join(TINY, 'build', 'tinybench')
    subprocess.run([bench, 'decode', model, jp, op, '--personal', sp, *extra], check=True)
    return [json.loads(l) for l in open(op, encoding='utf-8')]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('model')
    ap.add_argument('--support', default=os.path.join(CACHE, 'support-clean'))
    ap.add_argument('--grid', default='', help='weights to choose from, e.g. "alpha=0.2,0.3;lam=0.85,0.93"')
    ap.add_argument('--set', default='', help='fixed weights over the file\'s')
    ap.add_argument('--threads', default='1')
    ap.add_argument('--low-memory', action='store_true', help='the encoder\'s weights left int8 (the iPhone default)')
    ap.add_argument('--context', action='store_true')
    ap.add_argument('--latency', action='store_true')
    ap.add_argument('--latency-only', action='store_true', help='only the test lines, typed key by key')
    ap.add_argument('--no-personal', action='store_true', help='also read the folds and the test with no personal list')
    ap.add_argument('--confusions', type=int, default=0, help='print (never save) the N commonest word confusions')
    ap.add_argument('--tag', default='')
    ap.add_argument('--out', default='')
    a = ap.parse_args()
    test, pers, dropped = load(a.support)
    evl = [(h, x) for h, x in pers if evalable(x)]
    sets, fold_lines = {}, []
    for f in range(5):
        ev = [x for h, x in evl if fold_of(h) == f]
        ov = Overlap(ev)
        evs = set(ev)
        sets['f%d' % f] = [x for h, x in pers if x not in evs and not ov.hits(x)]
        fold_lines.append(ev)
    sets['all'] = [x for _, x in pers]
    grid = [()]
    if a.grid:
        axes = [[(k, v) for v in vs.split(',')] for k, vs in (ax.split('=') for ax in a.grid.split(';'))]
        grid = list(itertools.product(*axes))

    def setting(g):
        s = ','.join(filter(None, [a.set] + ['%s=%s' % kv for kv in g]))
        return (['--set', s] if s else []) + (['--low-memory'] if a.low_memory else [])

    name = os.path.basename(a.model)
    tag = re.sub(r'\W', '', name + a.tag)
    if a.latency_only:
        out = run(a.model, [dict(keys=cols.compact(x), personal='all') for x in test], sets,
                  setting(()) + ['--threads', a.threads, '--keys'], tag)
        k = np.array([x for o in out for x in o['key_ms']])
        print(json.dumps(dict(test=score([(x, o['got']) for x, o in zip(test, out)]), keys=len(k),
                              mean=round(float(k.mean()), 2), p50=round(float(np.percentile(k, 50)), 2),
                              p95=round(float(np.percentile(k, 95)), 2), max=round(float(k.max()), 1))))
        return
    per = {}
    jobs = [dict(keys=cols.compact(x), personal='f%d' % f) for f in range(5) for x in fold_lines[f]]
    wants = [(f, x) for f in range(5) for x in fold_lines[f]]
    for g in grid:
        out = run(a.model, jobs, sets, setting(g) + ['--threads', a.threads], tag)
        per[g] = [[(x, o['got']) for (ff, x), o in zip(wants, out) if ff == f] for f in range(5)]
        print('setting', g, score([p for f in range(5) for p in per[g][f]]), flush=True)
    key = lambda prs: (score(prs)['word_acc'], score(prs)['line_acc'])
    chosen, pairs = [], []
    for f in range(5):
        best = max(grid, key=lambda g: key([p for f2 in range(5) if f2 != f for p in per[g][f2]]))
        chosen.append(best)
        pairs += per[best][f]
    allbest = max(grid, key=lambda g: key([p for f in range(5) for p in per[g][f]]))
    if a.confusions:
        conf = collections.Counter((w, g) for x, y in pairs for w, g in zip(x.split(), y.split()) if w != g)
        print('confusions (want -> got):', ', '.join('%s->%s x%d' % (w, g, c) for (w, g), c in conf.most_common(a.confusions)))
    R = dict(model=name, data=dict(dropped=dropped, personal_rows=len(pers), fold_lines=len(evl),
                                   fold_words=sum(len(x.split()) for _, x in evl), test_lines=len(test),
                                   test_words=sum(len(x.split()) for x in test)),
             settings_fixed=a.set, folds_cv=dict(score(pairs), settings=[dict(g) for g in chosen], kinds=kinds(pairs)),
             folds_best_in_sample=dict(score([p for f in range(5) for p in per[allbest][f]]), setting=dict(allbest)))
    out = run(a.model, [dict(keys=cols.compact(x), personal='all') for x in test], sets,
              setting(allbest) + ['--threads', a.threads] + (['--keys'] if a.latency else []), tag)
    tp = [(x, o['got']) for x, o in zip(test, out)]
    R['test'] = dict(score(tp), setting=dict(allbest), kinds=kinds(tp))
    if a.latency:
        k = np.array([x for o in out for x in o['key_ms']])
        R['latency_test_keys'] = dict(keys=len(k), threads=int(a.threads), mean=round(float(k.mean()), 2),
                                      p50=round(float(np.percentile(k, 50)), 2), p95=round(float(np.percentile(k, 95)), 2),
                                      p99=round(float(np.percentile(k, 99)), 2), max=round(float(k.max()), 1))
    if a.no_personal:
        out = run(a.model, [dict(keys=j['keys']) for j in jobs] + [dict(keys=cols.compact(x)) for x in test], sets,
                  setting(allbest) + ['--threads', a.threads], tag)
        R['folds_no_personal'] = score([(x, o['got']) for (_, x), o in zip(wants, out)])
        R['test_no_personal'] = score([(x, o['got']) for x, o in zip(test, out[len(jobs):])])
    if a.context:
        cj, halves = [], []
        for f in range(5):
            for x in fold_lines[f]:
                w = x.split()
                if len(w) < 6:
                    continue
                h = len(w) // 2
                first, second = ' '.join(w[:h]), ' '.join(w[h:])
                halves.append(second)
                cj.append(dict(keys=cols.compact(second), context=first + ' ', personal='f%d' % f))
                cj.append(dict(keys=cols.compact(second), personal='f%d' % f))
        out = run(a.model, cj, sets, setting(allbest) + ['--threads', a.threads], tag)
        R['context_split'] = dict(with_context=score([(x, o['got']) for x, o in zip(halves, out[0::2])]),
                                  without=score([(x, o['got']) for x, o in zip(halves, out[1::2])]))
    print(json.dumps(R, ensure_ascii=False, indent=1))
    if a.out:
        allr = json.load(open(a.out)) if os.path.exists(a.out) else {}
        allr[name + a.tag] = R
        with open(a.out, 'w') as f:
            json.dump(allr, f, ensure_ascii=False, indent=1)


if __name__ == '__main__':
    main()
