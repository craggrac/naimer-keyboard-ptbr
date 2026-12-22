#!/usr/bin/env python3
"""Parity of tiny/*.swift (via build/tinybench) with the numpy reference (ref.py) and the torch model, public text only.

    ~/.cache/naimer-tiny/venv/bin/python tiny/py/parity.py MODEL.bin [--run RUN] [--n 120]

Cases: lines of tools/ptbr/casual-test.txt and tweets-test.txt typed as columns, some with the line before as context,
some with public phrases (decoder/lang/pt/front-casual.txt) as the personal list, long lines (the encoder's windows),
literals, digits and capitals. Checks, failing the run (exit 1) past the limits:

    encoder   Swift vs numpy (same int8 weights): max |log p| difference      <= 2e-3
              numpy int8 vs torch fp32 (--run): the same best reading per key  >= 99 % (reported)
    decoder   Swift vs ref.py: the same text                                   >= 99 % of the cases
    edits     (a model with the edits heads) Swift decodeEdits vs ref.decode_edits on lines of casual-test.txt and
              formal-test.txt with slips put in some words, the place of the touches given in some: the same text, edits
              and word still open  >= 99 % of the cases, their margins within 1e-2
"""
import argparse
import json
import os
import subprocess
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
TINY = os.path.dirname(HERE)
sys.path.insert(0, HERE)
import cols  # noqa: E402
import pub  # noqa: E402
import ref  # noqa: E402


def public_cases(n):
    root = pub.ROOT
    lines = []
    for f in ('casual-test.txt', 'tweets-test.txt'):
        lines += [' '.join(l.split()) for l in pub.lines_of(os.path.join(root, 'tools', 'ptbr', f))]
    ok = [l for l in lines if all(c == ' ' or c in cols.KEY_OF for c in l)]
    pers = pub.lines_of(os.path.join(pub.PT, 'front-casual.txt'))
    cases = []
    for i, l in enumerate(ok[:n]):
        c = dict(keys=cols.compact(l), want=l, context='', personal='')
        if i % 3 == 1:
            c['context'] = ok[i - 1]
        if i % 4 == 2:
            c['personal'] = 'front'
        cases.append(c)
    # long lines (windows of the encoder), literals and digits, capitals, a context of several lines
    longs = [' '.join(ok[i:i + 4]) for i in range(0, min(len(ok), 40), 4)]
    for l in longs[:6]:
        cases.append(dict(keys=cols.compact(l), want=l, context='', personal=''))
    extra = ['Vou chegar às 18h30 (talvez 19h) no #42!', 'O QA do JS rodou 3x mais rápido: ok?', 'eu acho q vc ta certo kkk',
             'Ele disse "não" e foi embora...', 'CPU 100% de novo; reinicia o PC-2 depois']
    for l in extra:
        cases.append(dict(keys=cols.compact(l), want=l, context='Antes disso:\nmas então, ', personal='front'))
    return cases, {'front': pers}


def edit_cases(sets):
    """lines of casual-test.txt and formal-test.txt typed with a slip in about half their words of 4 keys or more"""
    sys.path.insert(0, os.path.join(TINY, 'noisy'))
    import noise
    rng = np.random.default_rng(3)
    lines = []
    for f in ('casual-test.txt', 'formal-test.txt'):
        lines += [' '.join(l.split()) for l in pub.lines_of(os.path.join(pub.ROOT, 'tools', 'ptbr', f))]
    lines = [l for l in lines if all(c == ' ' or c in cols.KEY_OF for c in l)]
    cases = []
    for i, l in enumerate(lines[:70]):
        words = []
        for w in l.split(' '):
            k = [p for p in cols.positions(w)]
            if len(k) >= 4 and rng.random() < 0.5:
                got = noise.slip(k, noise.KINDS[int(rng.integers(4))], rng)
                if got is not None:
                    k = got[0]
            words.append(''.join(p[0].upper() if p[1] else p[0] for p in k) + ('', ',', '!?')[int(rng.integers(3))
                                                                                       if rng.random() < 0.2 else 0])
        keys = ' '.join(words) + (' ' if i % 5 == 3 else '')
        # what a touch says of the columns beside, a third of the keys with none
        touches = [[] if c == ' ' or rng.random() < 1 / 3 else [float(x) for x in rng.uniform(-3, 6, 2)] for c in keys]
        cases.append(dict(keys=keys, context=lines[i - 1] if i % 3 == 1 else '', personal='front' if i % 4 == 2 else '',
                          touches=touches if i % 7 < 3 else [],
                          closed=i % 2 == 0, **{'from': int(rng.integers(len(keys) // 2 + 1)) if i % 3 == 0 else 0}))
    return cases


BENCH = os.path.join(TINY, 'build', 'tinybench')
BENCH_ARGS = []


def run_swift(model, cmd, jobs, extra=()):
    d = os.path.join(TINY, 'build')
    jp, op = os.path.join(d, 'parity-jobs.jsonl'), os.path.join(d, 'parity-out.jsonl')
    with open(jp, 'w') as f:
        for j in jobs:
            f.write(json.dumps(j, ensure_ascii=False) + '\n')
    subprocess.run([BENCH, cmd, model, jp, op, *extra, *BENCH_ARGS], check=True)
    return [json.loads(l) for l in open(op)]


def main():
    global BENCH, BENCH_ARGS
    ap = argparse.ArgumentParser()
    ap.add_argument('model')
    ap.add_argument('--run', default='', help='the training run, to compare with torch fp32')
    ap.add_argument('--n', type=int, default=120)
    ap.add_argument('--bench', default=BENCH, help='the tinybench binary (build/stub/tinybench: Accelerate branch)')
    ap.add_argument('--low-memory', action='store_true', help='the encoder\'s weights left int8 (the iPhone default)')
    a = ap.parse_args()
    BENCH = a.bench
    BENCH_ARGS = ['--low-memory'] if a.low_memory else []
    cases, sets = public_cases(a.n)
    m = ref.Model(a.model)
    dec = ref.Decoder(m)
    # encoder
    sw = run_swift(a.model, 'logp', cases)
    worst = 0.0
    for c, s in zip(cases, sw):
        kp, S, c0, _ = m.encoder_input(c['keys'], c['context'])
        lp = m.net_logp(S, c0)
        got = np.array(s['logp'], dtype=np.float32).reshape(len(kp), 8)
        for j, p in enumerate(kp):
            if isinstance(p, tuple):
                r = m.reads[2 * p[0] + p[1]]
                want = np.array([lp[j, m.out_id[ch]] for ch in r])
                worst = max(worst, float(np.abs(want - got[j, :len(r)]).max()))
    res = dict(cases=len(cases), encoder_max_abs_diff=worst)
    if a.run:
        import torch
        import net
        from export import load_state
        size, sd = load_state(a.run if os.path.exists(a.run) else os.path.join(pub.CACHE, 'runs', a.run))
        tm = net.build(size)
        # a model with the edits heads: its readings are out's first len(OUT) rows, as tiny/*.swift reads them
        sd = {k: (v[:len(net.OUT)] if k.startswith('out.') else v) for k, v in sd.items() if not k.startswith('ins.')}
        tm.load_state_dict({k: torch.from_numpy(v) for k, v in sd.items()})
        tm.eval()
        same = tot = 0
        for c in cases:
            kp = m.key_positions(c['keys'])
            if len(kp) > m.dec['full']:
                continue
            ids = np.array([m.in_id(p) for p in kp], dtype=np.int64)
            with torch.no_grad():
                t = tm(torch.from_numpy(ids)[None])[0].numpy()
            q = m.forward(ids)
            k = [j for j, p in enumerate(kp) if isinstance(p, tuple)]
            same += int((t[k].argmax(-1) == q[k].argmax(-1)).sum())
            tot += len(k)
        res['int8_vs_fp32_same_reading'] = round(same / tot, 4)
    # decoder
    with open(os.path.join(TINY, 'build', 'parity-sets.json'), 'w') as f:
        json.dump(sets, f, ensure_ascii=False)
    out = run_swift(a.model, 'decode', [dict(keys=c['keys'], context=c['context'], personal=c['personal']) for c in cases],
                    ['--personal', os.path.join(TINY, 'build', 'parity-sets.json')])
    same = right = 0
    diffs = []
    for c, o in zip(cases, out):
        r = dec.decode(c['keys'], c['context'], sets.get(c['personal'], []))
        assert len(o['got']) == len(c['keys']), (c['keys'], o['got'])
        same += r == o['got']
        right += o['got'] == c['want']
        if r != o['got']:
            diffs.append([c['keys'], r, o['got']])
    res.update(decoder_same=round(same / len(cases), 4), lines_right=round(right / len(cases), 4), diffs=diffs[:5])
    ok = worst <= 2e-3 and same / len(cases) >= 0.99
    if 'edits' in m.meta:
        ecases = edit_cases(sets)
        out = run_swift(a.model, 'edits', [dict(c, personal=sets.get(c['personal'], [])) for c in ecases])
        same_e, n_edits, n_open, margin, ediffs = 0, 0, 0, 0.0, []
        for c, o in zip(ecases, out):
            text, edits, word = dec.decode_edits(c['keys'], c['context'], sets.get(c['personal'], []), closed=c['closed'],
                                                 start=c['from'], touches=c['touches'])
            want = [text, [list(e[:4]) for e in edits], word or '']
            got = [o['got'], [e[:4] for e in o['edits']], o['open']]
            n_edits += len(edits)
            n_open += word is not None
            if want == got:
                same_e += 1
                margin = max([margin] + [abs(a - b) for x, y in zip(edits, o['edits']) for a, b in zip(x[4:], y[4:])])
            else:
                ediffs.append([c['keys'], want, got])
        res.update(edits_cases=len(ecases), edits_same=round(same_e / len(ecases), 4), edits_found=n_edits,
                   edits_open=n_open, edits_max_margin_diff=margin, edits_diffs=ediffs[:5])
        ok = ok and same_e / len(ecases) >= 0.99 and margin <= 1e-2
    print(json.dumps(res, ensure_ascii=False, indent=1))
    print('PARITY', 'OK' if ok else 'FAILED')
    sys.exit(0 if ok else 1)


if __name__ == '__main__':
    main()
