#!/usr/bin/env python3
"""The pilot's comparison of the two ways to read slips, on public dev lines with slips made at random.

    python3 tiny/noisy/pilot_eval.py --pack PACK --words decoder/lang/pt/words-casual.tsv \
        --model A=runs/A/model.pt --model B=runs/B/model.pt --phase1 f8m.pt [--lines 600] [--out pilot.json]

Lines: the phase-1 dev lines (never trained on) of wc48_user and tw, in lower case with letters and spaces only, as
the iPhone's ten keys type them. Each word of 4 letters or more in the public word list gets one slip with
probability 1/3 (kinds drawn as noise.KIND_P). For each such word the candidates are the list's words (30 commonest
per code) whose keys are the keys typed or one slip away from them; a method picks one by

    model score + beta * log(count / total) + kappa * [keys changed]

with beta and kappa chosen on the even lines and reported on the odd ones (slips read right, clean words kept).

    A   edits head: the best alignment of the word against the keys typed (one forward pass per line)
    B   judge head: sum of log P(as meant) over the line with the word's keys edited + the readings' log p (one forward
        pass per edited key sequence)
    B0  the phase-1 model, no training on slips: the readings' log p under the edited keys (one pass each)
"""
import argparse
import json
import lzma
import math
import os
import re
import sys

import numpy as np
import torch
import torch.nn.functional as F

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import model as M  # noqa: E402
import noise  # noqa: E402
import net  # noqa: E402
import cols  # noqa: E402

KEYS = cols.KEYS


def norm(line):
    w = [''.join(c for c in t.lower() if c.isalpha()) for t in line.split()]
    w = [x for x in w if x and cols.code(x)]
    return w


def load_words(path, per_code=30):
    by = {}
    total = 0.0
    for l in open(path, encoding='utf-8'):
        if l.startswith('#'):
            continue
        p = l.rstrip('\n').split('\t')
        if len(p) < 2:
            continue
        w, c = p[0], float(p[1])
        if not w.isalpha() or w != w.lower():
            continue
        code = cols.code(w)
        if not code:
            continue
        total += c
        by.setdefault(code, []).append((w, c))
    for k in by:
        by[k].sort(key=lambda x: -x[1])
        del by[k][per_code:]
    return by, total


def meant_codes(typed):
    """codes that become `typed` with one slip, with the kind (and typed itself)"""
    out = {typed: 'none'}
    n = len(typed)
    for i in range(n):
        k = KEYS.index(typed[i])
        for d in (-1, 1):
            if 0 <= k + d < 10:
                out.setdefault(typed[:i] + KEYS[k + d] + typed[i + 1:], 'beside')
        if i + 1 < n and typed[i] != typed[i + 1]:
            out.setdefault(typed[:i] + typed[i + 1] + typed[i] + typed[i + 2:], 'swapped')
        if i > 0 and typed[i] == typed[i - 1]:
            out.setdefault(typed[:i] + typed[i + 1:], 'repeated')
    for i in range(n + 1):
        for k in KEYS:
            out.setdefault(typed[:i] + k + typed[i:], 'missed')
    return out


def make_slip(code, rng):
    keys = [(c, False) for c in code]
    while True:
        kind = noise.KINDS[rng.choice(4, p=noise.KIND_P)]
        got = noise.slip(keys, kind, rng)
        if got is not None:
            return ''.join(k for k, _ in got[0]), kind


def ids_of(words_codes):
    """input ids of words given as codes, joined by spaces, + a trailing space"""
    out = []
    for i, c in enumerate(words_codes):
        if i:
            out.append(net.SPACE)
        out += [net.KEY0 + 2 * KEYS.index(k) for k in c]
    out.append(net.SPACE)
    return out


def align(word, sub_lp, ins_lp):
    """best log-prob alignment of word's characters to the typed keys (sub_lp [n, NCLS]) with ins_lp [n + 1, NCLS]
    (the last row: the position after the word)"""
    n, m = sub_lp.shape[0], len(word)
    c = [net.OUT_ID[ch] for ch in word]
    NEG = -1e9
    # D[i, j]: keys 0..i-1 read as chars 0..j-1; before each key at most one char missed, then the key reads the next
    # char or none (typed twice)
    D = np.full((n + 1, m + 1), NEG)
    D[0, 0] = 0.0
    for i in range(n + 1):
        for j in range(m + 1):
            if D[i, j] <= NEG / 2:
                continue
            if i < n:
                # before key i: nothing missed, or char j missed
                pre = [(ins_lp[i, noise.NONE], j)]
                if j < m:
                    pre.append((ins_lp[i, c[j]], j + 1))
                for lp, jj in pre:
                    if jj < m:  # key i reads char jj
                        v = D[i, j] + lp + sub_lp[i, c[jj]]
                        if v > D[i + 1, jj + 1]:
                            D[i + 1, jj + 1] = v
                    v = D[i, j] + lp + sub_lp[i, noise.DEL]  # key i typed twice
                    if v > D[i + 1, jj]:
                        D[i + 1, jj] = v
    best = NEG
    for j in range(m + 1):  # after the word: nothing missed, or its last char
        if D[n, j] <= NEG / 2:
            continue
        if j == m:
            best = max(best, D[n, j] + ins_lp[n, noise.NONE])
        elif j == m - 1:
            best = max(best, D[n, j] + ins_lp[n, c[j]])
    return best


@torch.no_grad()
def run(models, phase1, lines, by, total, device, rng):
    recs = []  # (line no, slipped, {method: [(score, count, changed, is_meant)]})
    for ln, words in enumerate(lines):
        codes = [cols.code(w) for w in words]
        typed = list(codes)
        targets = []
        for i, w in enumerate(words):
            if len(w) < 4 or w not in [x for x, _ in by.get(codes[i], [])]:
                continue
            s = rng.random() < 1 / 3
            if s:
                typed[i], s = make_slip(codes[i], rng)
            targets.append((i, s))
        if not targets:
            continue
        base = ids_of(typed)
        starts, o = [], 0
        for c in typed:
            starts.append(o)
            o += len(c) + 1
        x = torch.tensor([base], device=device)
        outA = {}
        for name, m in models.items():
            if m.variant == 'A':
                so, io = m(x)
                outA[name] = (F.log_softmax(so[0], -1).cpu().numpy(), F.log_softmax(io[0], -1).cpu().numpy())
        for i, s in targets:
            cands = []
            for code, kind in meant_codes(typed[i]).items():
                for w, cnt in by.get(code, []):
                    cands.append((w, code, cnt))
            if not any(w == words[i] for w, _, _ in cands):
                continue
            a, n = starts[i], len(typed[i])
            res = {}
            for name, (sl, il) in outA.items():
                res[name] = [align(w, sl[a:a + n], il[a:a + n + 1]) for w, _, _ in cands]
            # one pass per distinct code for the judge and the phase-1 readings
            hyp = sorted({c for _, c, _ in cands})
            if hyp and (phase1 is not None or any(m.variant == 'B' for m in models.values())):
                seqs = []
                for c in hyp:
                    t2 = list(typed)
                    t2[i] = c
                    seqs.append(ids_of(t2))
                L = max(map(len, seqs))
                X = torch.zeros((len(seqs), L), dtype=torch.long, device=device)
                for r, sq in enumerate(seqs):
                    X[r, :len(sq)] = torch.tensor(sq)
                hpos = {c: r for r, c in enumerate(hyp)}
                for name, m in list(models.items()) + ([('B0', phase1)] if phase1 is not None else []):
                    if name != 'B0' and m.variant != 'B':
                        continue
                    if name == 'B0':
                        lp = m(X)
                        judge = None
                    else:
                        lp, j = m(X)
                        judge = F.logsigmoid(-j) * (X != net.PAD)
                        judge = judge.sum(-1).cpu().numpy()
                    lp = lp.cpu().numpy()
                    sc = []
                    for w, c, _ in cands:
                        r = hpos[c]
                        v = sum(lp[r, a + q, net.OUT_ID[ch]] for q, ch in enumerate(w))
                        if judge is not None:
                            v += judge[r]
                        sc.append(float(v))
                    res[name] = sc
            recs.append(dict(line=ln, slipped=bool(s), kind=s or 'none', changed=[c != typed[i] for _, c, _ in cands],
                             logc=[math.log(cnt / total) for _, _, cnt in cands],
                             meant=[w == words[i] for w, _, _ in cands], score=res))
    return recs


def pick(rec, name, beta, kappa):
    s = np.array(rec['score'][name]) + beta * np.array(rec['logc']) + kappa * np.array(rec['changed'], dtype=float)
    return bool(rec['meant'][int(np.argmax(s))])


def summarize(recs, name, beta, kappa, half):
    sl = [r for r in recs if r['line'] % 2 == half and r['slipped']]
    cl = [r for r in recs if r['line'] % 2 == half and not r['slipped']]
    a = sum(pick(r, name, beta, kappa) for r in sl)
    b = sum(pick(r, name, beta, kappa) for r in cl)
    kinds = {k: [sum(pick(r, name, beta, kappa) for r in sl if r['kind'] == k), sum(r['kind'] == k for r in sl)]
             for k in noise.KINDS}
    return dict(slip_right=a, slips=len(sl), clean_right=b, clean=len(cl), kinds=kinds,
                slip_pct=round(100 * a / max(1, len(sl)), 2), clean_pct=round(100 * b / max(1, len(cl)), 2),
                all_pct=round(100 * (a + b) / max(1, len(sl) + len(cl)), 2))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--pack', required=True)
    ap.add_argument('--words', required=True)
    ap.add_argument('--model', action='append', default=[], help='NAME=model.pt (train.py)')
    ap.add_argument('--phase1', help='a phase-1 model.pt, for B0')
    ap.add_argument('--lines', type=int, default=600)
    ap.add_argument('--out', default='pilot.json')
    ap.add_argument('--device', default='cuda' if torch.cuda.is_available() else 'cpu')
    a = ap.parse_args()
    by, total = load_words(a.words)
    lines = []
    for n in ('wc48_user', 'tw'):
        with lzma.open(os.path.join(a.pack, 'dev', n + '.txt.xz'), 'rt', encoding='utf-8') as f:
            src = [norm(l) for l in f]
        src = [w for w in src if 4 <= len(w) <= 30]
        lines += src[:a.lines // 2]
    models = {}
    for spec in a.model:
        name, path = spec.split('=', 1)
        models[name] = M.load(path, a.device)
    phase1 = None
    if a.phase1:
        ck = torch.load(a.phase1, map_location=a.device, weights_only=False)
        phase1 = net.build(ck['size'])
        phase1.load_state_dict(ck['model'])
        phase1 = phase1.to(a.device).eval()
    recs = run(models, phase1, lines, by, total, a.device, np.random.default_rng(7))
    names = list(recs[0]['score']) if recs else []
    out = dict(lines=len(lines), words=len(recs), methods={})
    for name in names:
        grid = [(b, k) for b in (0, 0.25, 0.5, 0.75, 1.0) for k in (0, -1, -2, -3, -4, -5, -6, -8, -10, -12)]
        best = max(grid, key=lambda bk: summarize(recs, name, bk[0], bk[1], 0)['all_pct'])
        out['methods'][name] = dict(beta=best[0], kappa=best[1], tune=summarize(recs, name, *best, 0),
                                    report=summarize(recs, name, *best, 1))
        print(name, json.dumps(out['methods'][name]), flush=True)
    json.dump(out, open(a.out, 'w'), indent=1)


if __name__ == '__main__':
    main()
