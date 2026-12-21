#!/usr/bin/env python3
"""naimer-tiny builds side by side on public lines: the same answers, and how long each takes (no personal data).

    serve_compare.py MODEL NAME=NAIMER_TINY [NAME=NAIMER_TINY ...] [--rounds 3] [--json OUT]

Each build is started as naimer-core starts it (linux/tiny/test/protocol_test.py), in a support folder of its own with
nothing recorded, once per mode: the ten keys, all 26 keys (HOMEROW_HAND=all), one hand (left, right). Cases: prefixes
of exactly 16, 32 and 64 characters of the public test lines with punctuation (tools/ptbr/*-test.txt), typed with Shift
for capitals and shifted symbols (in the ten keys each mark with its own key, as it is), plus ten lines typed key by key
in the ten keys (each prefix asked in turn, as the keyboard does). The builds take turns, ROUNDS times; the answers of
every round must be the same as the first build's.
Prints per mode and length: identical answers, right answers, the server's own decode ms p50/p95 (median of the
rounds), and VmHWM of each build. Exit 1 when any answer differs.
"""
import argparse
import json
import os
import shutil
import statistics
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.path.join(HERE, '..', '..', '..'))
sys.path.insert(0, os.path.join(ROOT, 'linux', 'tiny', 'test'))
import protocol_test as pt  # noqa: E402

PUNCT = set('.,?!:;"')


def lines():
    out = []
    for f in ('tweets-test.txt', 'casual-test.txt', 'formal-test.txt'):
        for l in open(os.path.join(ROOT, 'tools', 'ptbr', f), encoding='utf-8'):
            l = ' '.join(l.split())
            if l and all(c == ' ' or c in pt.KEY_OF or c.isdigit() for c in l):
                out.append(l)
    return out


def cases():
    ls = lines()
    joined = [' '.join(ls[i:i + 3]) for i in range(len(ls) - 2)]
    got = []
    for L in (16, 32, 64):
        src = [l for l in (ls if L < 64 else joined) if len(l) >= L and PUNCT & set(l[:L])]
        got += [(L, l[:L]) for l in src[:30]]
    return got


def request(text, mode):
    if mode == 'ten':  # the ten keys read letters only: each mark typed with its own key, fixed as it is
        typed, fixed = pt.keys(text)
        fixed.update({str(i): c for i, c in enumerate(text) if c in pt.KEY_OF and not c.isalpha()})
    else:  # what naimer-core sends for those keys: each by its name, Shift as fixed capitals
        typed = pt.named(text, mode)
        fixed = {str(i): c for i, c in enumerate(text) if c.isupper()}
    return dict(op='decode', typed=typed, fixed=fixed, exact_shift=True, live=True, slips=True, run=1, run_offset=0)


def hwm(pid):
    for l in open('/proc/%d/status' % pid):
        if l.startswith('VmHWM:'):
            return int(l.split()[1])
    return -1


def run_build(exe, model, mode, cs, stream, tmp):
    sup = tempfile.mkdtemp(dir=tmp)
    base = {k: v for k, v in os.environ.items() if not k.startswith(('HOMEROW_', 'NAIMER_'))}
    env = dict(base, NAIMER_SUPPORT=sup, NAIMER_TINY_MODEL=model, HOMEROW_RECORD='0')
    if mode != 'ten':
        env['HOMEROW_HAND'] = mode
    t = pt.Tiny(exe, env)
    assert t.hello.get('ready') is True, t.hello
    for L, text in cs[:5]:  # warm
        t.ask(**request(text, mode))
    answers, ms = [], []
    for L, text in cs:
        r = t.ask(**request(text, mode))
        answers.append(r.get('text'))
        ms.append((L, r.get('ms')))
    for text in stream:
        for i in range(1, len(text) + 1):
            r = t.ask(**request(text[:i], mode))
            ms.append(('key', r.get('ms')))
        answers.append(r.get('text'))
    peak = hwm(t.p.pid)
    t.close()
    shutil.rmtree(sup, ignore_errors=True)
    return answers, ms, peak


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('model')
    ap.add_argument('builds', nargs='+')
    ap.add_argument('--rounds', type=int, default=3)
    ap.add_argument('--modes', default='ten,all,left,right')
    ap.add_argument('--json')
    a = ap.parse_args()
    builds = [b.split('=', 1) for b in a.builds]
    cs = cases()
    stream = [l for l in lines() if PUNCT & set(l)][:10]
    tmp = tempfile.mkdtemp(prefix='naimer-tiny-compare-')
    res, bad = {}, []
    try:
        for mode in a.modes.split(','):
            ref = None
            for rnd in range(a.rounds):
                for name, exe in builds:
                    answers, ms, peak = run_build(exe, os.path.abspath(a.model), mode, cs, stream if mode == 'ten' else [], tmp)
                    if ref is None:
                        ref = answers
                    diff = [i for i, (x, y) in enumerate(zip(ref, answers)) if x != y]
                    if diff:
                        bad.append((mode, name, rnd, [(ref[i], answers[i]) for i in diff[:3]]))
                    r = res.setdefault(mode, {}).setdefault(name, dict(same=0, n=0, right=0, ms={}, hwm=[]))
                    r['same'] += len(answers) - len(diff)
                    r['n'] += len(answers)
                    if rnd == 0:
                        r['right'] = sum(x == text for x, (L, text) in zip(answers, cs))
                    for k in ('16', '32', '64', 'key'):
                        v = sorted(m for L, m in ms if str(L) == k)
                        if v:
                            r['ms'].setdefault(k, []).append((v[len(v) // 2], v[len(v) * 95 // 100]))
                    r['hwm'].append(peak)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    print('mode   build      same       right    ' + '  '.join('%-13s' % ('L' + k if k != 'key' else 'per key') for k in
                                                              ('16', '32', '64', 'key')) + '  VmHWM MB')
    for mode, rs in res.items():
        for name, r in rs.items():
            cells = []
            for k in ('16', '32', '64', 'key'):
                v = r['ms'].get(k)
                cells.append('%5.2f/%6.2f' % (statistics.median(x[0] for x in v), statistics.median(x[1] for x in v))
                             if v else '%-12s' % '-')
            print('%-6s %-10s %4d/%-4d  %3d/%-3d   %s  %6.1f' % (mode, name, r['same'], r['n'], r['right'], len(cs),
                                                                '  '.join(cells), statistics.median(r['hwm']) / 1024))
    for b in bad:
        print('DIFFERS', b)
    if a.json:
        json.dump(dict(results=res, differs=bad), open(a.json, 'w'), ensure_ascii=False)
    sys.exit(1 if bad else 0)


if __name__ == '__main__':
    main()
