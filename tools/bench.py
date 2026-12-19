#!/usr/bin/env python3
"""Compares decoder variants on your held-out lines (from tools/user_bench.py), quickly first and in full for finalists.

    tools/bench.py pick [--n 12]                       pick the triage lines from test.txt into test12.txt
    tools/bench.py run NAME [--full] [--app APP] [--support DIR] [--model DIR] [--set K=V ...]
    tools/bench.py cmp A B [C ...]                     words and lines right, latency, where the time goes, and
                                                       every line one variant reads differently from the first
    tools/bench.py list

A run without --full types the triage lines with no pause between keys (the decoder gets no idle time to read ahead,
so its times are each request's whole cost); --full types every test line at 150 ms a key, as a person does. Results
go to BENCH/results/NAME-12.json or NAME-60.json with the settings, the decoder code's hash and the timing rows of
HOMEROW_SENT_TIMES. A run whose settings, support folder and code are unchanged is not run again.
BENCH is NAIMER_BENCH or ~/.local/share/naimer-keyboard/bench.
"""
import argparse
import fcntl
import hashlib
import json
import os
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
BENCH = os.path.expanduser(os.environ.get('NAIMER_BENCH') or '~/.local/share/naimer-keyboard/bench')
RES = os.path.join(BENCH, 'results')


def gpu_lock():
    """one decoder on the GPU at a time: two would share its memory (and run out) and time each other"""
    os.makedirs(BENCH, exist_ok=True)
    f = open(os.path.join(BENCH, 'gpu.lock'), 'w')
    fcntl.flock(f, fcntl.LOCK_EX)
    return f


def tree_hash(top, exts=('.py', '.txt', '.tsv', '.json', '.jsonl', '.env')):
    h = hashlib.sha1()
    for d, dirs, files in sorted(os.walk(top, followlinks=False)):
        dirs[:] = sorted(x for x in dirs if x not in ('__pycache__', '.venv', 'cuda', 'models'))
        for f in sorted(files):
            if f.endswith(exts):
                p = os.path.join(d, f)
                h.update(p[len(top):].encode())
                with open(p, 'rb') as fh:
                    h.update(fh.read())
    return h.hexdigest()[:12]


def lines_of(path):
    return [l.strip() for l in open(path, encoding='utf-8') if l.strip() and not l.startswith('#')]


def pick(a):
    test = lines_of(os.path.join(BENCH, 'test.txt'))
    # the lines some earlier full run read wrong carry the most signal; the rest keep it honest about lines it reads right
    wrong = set()
    for f in sorted(os.listdir(RES)) if os.path.isdir(RES) else ():
        if f.endswith('-60.json'):
            for r in json.load(open(os.path.join(RES, f)))['results']:
                if r['got'] != r['want']:
                    wrong.add(r['want'])
    by_len = sorted(test, key=lambda s: len(s.split()))
    bad = [s for s in by_len if s in wrong]
    good = [s for s in by_len if s not in wrong]
    half = a.n // 2
    spread = lambda xs, k: [xs[int(i * len(xs) / k)] for i in range(k)] if len(xs) > k else xs
    out = spread(bad, half) + spread(good, a.n - min(half, len(bad)))
    out = [s for s in test if s in set(out)][:a.n]
    with open(os.path.join(BENCH, 'test12.txt'), 'w', encoding='utf-8') as f:
        f.write('# triage lines: %d of test.txt (%d an earlier full run read wrong)\n' % (len(out), sum(s in wrong for s in out)))
        f.writelines(s + '\n' for s in out)
    print('\n'.join(out))


def summarize_times(path):
    rows = []
    for l in open(path, encoding='utf-8', errors='replace'):
        if l.startswith('SENT_TIMES '):
            rows.append(json.loads(l[11:]))
    if not rows:
        return None
    out = {}
    for k in ('L', 'S', 'E'):
        rs = sorted((r for r in rows if r['k'] == k), key=lambda r: r['ms'])
        if rs:
            n = len(rs)
            out[k] = dict(n=n, ms=round(sum(r['ms'] for r in rs) / n, 1), p95=rs[int(n * 0.95)]['ms'],
                          ae=round(sum(r['ae'] for r in rs) / n, 1), ev=round(sum(r['ev'] for r in rs) / n, 1),
                          dl=round(sum(r['dl'] for r in rs) / n, 1), nev=round(sum(r['nev'] for r in rs) / n, 1))
    return out


def run(a):
    full = a.full
    test = os.path.join(BENCH, 'test.txt' if full else 'test12.txt')
    support = os.path.abspath(os.path.expanduser(a.support or os.path.join(BENCH, 'support')))
    env = dict(x.split('=', 1) for x in a.set)
    if a.model:
        env['HOMEROW_SENT_MODEL'] = os.path.abspath(os.path.expanduser(a.model))
    key = dict(env=env, app=a.app, support=tree_hash(support), code=tree_hash(os.path.join(ROOT, 'decoder')), warm=a.warm, gap=1,
               test=hashlib.sha1(open(test, 'rb').read()).hexdigest()[:12], full=full)
    os.makedirs(RES, exist_ok=True)
    out = os.path.join(RES, '%s-%s.json' % (a.name, '60' if full else '12'))
    if os.path.exists(out) and not a.again:
        old = json.load(open(out))
        if old.get('key') == key:
            print('%s: unchanged, kept' % a.name)
            return
    err = out[:-5] + '.err'
    # both kinds of run let the decoder idle after loading and between lines, as it does in use: it reads the app texts
    # (and gets ahead on each line) then, so the first lines are not read without them
    cmd = [sys.executable, os.path.join(HERE, 'eval_decoder.py'), test, '--json', out + '.tmp', '--pace', '0.15' if full else '0',
           '--warm', str(a.warm), '--gap', '1']
    for k, v in env.items():
        cmd += ['--set', '%s=%s' % (k, v)]
    if a.app:
        cmd += ['--app', a.app]
    e = dict(os.environ, NAIMER_SUPPORT=support, EVAL_STDERR=err, HOMEROW_SENT_TIMES='1')
    lock = gpu_lock()
    t = time.time()
    p = subprocess.run(cmd, env=e, capture_output=True, text=True)
    lock.close()
    if p.returncode:
        sys.exit('%s failed:\n%s%s' % (a.name, p.stdout[-2000:], p.stderr[-2000:]))
    r = json.load(open(out + '.tmp'))
    os.remove(out + '.tmp')
    r.update(key=key, name=a.name, secs=round(time.time() - t), times=summarize_times(err))
    json.dump(r, open(out, 'w'), ensure_ascii=False, indent=1)
    print(row(r))


def row(r):
    t = r.get('times') or {}
    L = t.get('L') or {}
    return '%-22s %3d lines  words %5.1f%%  lines %5.1f%%  ms %6.1f  p95 %6.1f  load %5.1fs  key: %s ms (ae %s ev %s dl %s, %s evals)' % (
        r.get('name', '?'), r.get('sentences', 0), 100 * r['word_acc'], 100 * r['line_acc'], r['ms_mean'], r['ms_p95'], (r.get('load_ms') or 0) / 1000,
        L.get('ms', '-'), L.get('ae', '-'), L.get('ev', '-'), L.get('dl', '-'), L.get('nev', '-'))


def load(name):
    for p in (name, os.path.join(RES, name), os.path.join(RES, name + '.json')):
        if os.path.isfile(p):
            r = json.load(open(p))
            r.setdefault('name', os.path.basename(p)[:-5])
            return r
    sys.exit('no result %s (tools/bench.py list)' % name)


def cmp(a):
    rs = [load(n) for n in a.names]
    for r in rs:
        print(row(r))
    first = {x['want']: x['got'] for x in rs[0]['results']}
    for r in rs[1:]:
        fixed = broke = 0
        print('\n%s against %s:' % (r['name'], rs[0]['name']))
        for x in r['results']:
            was = first.get(x['want'])
            if was is None or was == x['got']:
                continue
            good_now, good_then = x['got'] == x['want'], was == x['want']
            fixed += good_now and not good_then
            broke += good_then and not good_now
            mark = '+' if good_now else '-' if good_then else '~'
            print(' %s %s\n     was %s\n     now %s' % (mark, x['want'], was, x['got']))
        print(' %d lines fixed, %d broken' % (fixed, broke))


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest='cmd', required=True)
    p = sub.add_parser('pick')
    p.add_argument('--n', type=int, default=12)
    p = sub.add_parser('run')
    p.add_argument('name')
    p.add_argument('--full', action='store_true')
    p.add_argument('--again', action='store_true')
    p.add_argument('--warm', type=float, default=20)
    p.add_argument('--app')
    p.add_argument('--support')
    p.add_argument('--model')
    p.add_argument('--set', action='append', default=[])
    p = sub.add_parser('cmp')
    p.add_argument('names', nargs='+')
    sub.add_parser('list')
    a = ap.parse_args()
    if a.cmd == 'pick':
        pick(a)
    elif a.cmd == 'run':
        run(a)
    elif a.cmd == 'cmp':
        cmp(a)
    else:
        for f in sorted(os.listdir(RES)):
            if f.endswith('.json'):
                print(row(load(os.path.join(RES, f))))


if __name__ == '__main__':
    main()
