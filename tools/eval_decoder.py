#!/usr/bin/env python3
"""Types sentences into the decoder key by key, as the keyboard does, and counts the words it reads right.

    tools/eval_decoder.py SENTENCES [--set NAME=VALUE ...] [--context N] [--limit N] [--show]
                          [--tiny NAIMER_TINY --tiny-model FILE]

SENTENCES has one line a sentence. Each is turned into the home-row keys that type it (Shift where a letter is a
capital), sent one key at a time, and the reading after the last key is compared with the sentence word by word:
exactly, and with accents set aside. --context N gives the decoder the N sentences before as the text in front.
--tiny reads with the tiny model's decoder (linux/tiny/build.sh) on the CPU instead of the language model; --app then
gives it that app's own lines (apps.json in NAIMER_SUPPORT), and nothing is written there. Its ten keys read letters
only, so with it each mark is typed as it is (its own key, the iPhone's 123 plane) instead of with its column's key.
"""
import argparse
import json
import os
import select
import subprocess
import sys
import time
import unicodedata

HERE = os.path.dirname(os.path.abspath(__file__))
DECODER = os.path.join(os.path.dirname(HERE), 'decoder')


def fold(s):
    return ''.join(c for c in unicodedata.normalize('NFD', s) if unicodedata.category(c) != 'Mn')


class Server:
    def __init__(self, env, tiny=None, tiny_model=None):
        e = dict(os.environ, PYTHONUNBUFFERED='1', HOMEROW_RECORD='0', **env)
        if os.path.isdir(os.path.join(DECODER, 'cuda')):
            e.setdefault('CUDA_HOME', os.path.join(DECODER, 'cuda'))
        self.err = open(os.environ.get('EVAL_STDERR', '/dev/null'), 'w')
        py = os.path.join(DECODER, '.venv', 'bin', 'python')
        keep = ['--keep-stderr'] if os.environ.get('EVAL_STDERR') else []
        if tiny:
            if tiny_model:
                e['NAIMER_TINY_MODEL'] = os.path.abspath(tiny_model)
            cmd = [os.path.abspath(tiny)] + keep
        else:
            cmd = [py if os.path.exists(py) else sys.executable, '-m', 'homerow.server', '--decoder', 'sent'] + keep
        self.p = subprocess.Popen(cmd, cwd=DECODER, env=e, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=self.err,
                                  text=True)
        hello = json.loads(self.p.stdout.readline() or '{}')
        if not hello.get('ready'):
            raise SystemExit('decoder did not load: %s' % hello)
        self.load_ms = hello.get('load_ms')
        self.id = 0

    def ask(self, **q):
        self.id += 1
        q['id'] = self.id
        self.p.stdin.write(json.dumps(q) + '\n')
        self.p.stdin.flush()
        while True:
            line = self.p.stdout.readline()
            if not line:
                raise SystemExit('decoder stopped (exit %s)' % self.p.wait())
            r = json.loads(line)
            if r.get('id') == self.id and ('text' in r or 'error' in r or 'alternatives' in r or 'learned' in r):
                return r

    def pause(self, wait=0.4):
        # the reading the decoder settles on while no key comes (pause finals), as the front end shows it
        out = []
        end = time.monotonic() + wait
        while time.monotonic() < end:
            if select.select([self.p.stdout], [], [], end - time.monotonic())[0]:
                r = json.loads(self.p.stdout.readline())
                if r.get('pause') and r.get('words'):
                    out.extend(r['words'])
        return out

    def close(self):
        self.p.terminate()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('sentences')
    ap.add_argument('--set', action='append', default=[], help='NAME=VALUE for the decoder')
    ap.add_argument('--context', type=int, default=0)
    ap.add_argument('--limit', type=int, default=0)
    ap.add_argument('--show', action='store_true', help='print every sentence read wrong')
    ap.add_argument('--pause', action='store_true', help='take the reading shown after a pause at the end')
    ap.add_argument('--json', help='write the results here')
    ap.add_argument('--pace', type=float, default=0.15, help='seconds from one key to the next (the decoder reads on between keys)')
    ap.add_argument('--app', help='the app the lines are typed in (its profile from apps.json, if it has one)')
    ap.add_argument('--warm', type=float, default=0, help='seconds the decoder idles after loading, as it does before you '
                    'first type (it reads the app texts then)')
    ap.add_argument('--gap', type=float, default=0, help='seconds of idle before each line, as between your lines')
    ap.add_argument('--tiny', help="the tiny model's decoder (linux/tiny/build.sh) in place of the language model")
    ap.add_argument('--tiny-model', help='its model (default: NAIMER_TINY_MODEL, else tiny/naimer.bin beside NAIMER_SUPPORT)')
    a = ap.parse_args()
    env = dict(x.split('=', 1) for x in a.set)
    for k, v in env.items():
        os.environ[k] = v
    sys.path.insert(0, DECODER)
    from homerow.keymap import COLUMNS, KEY_OF, SHIFTED
    shift_of = {b: s for s, b in SHIFTED.items()}
    lines = [l.strip() for l in open(a.sentences, encoding='utf-8') if l.strip() and not l.startswith('#')]
    if a.limit:
        lines = lines[:a.limit]
    srv = Server(env, a.tiny, a.tiny_model)
    if a.warm:
        time.sleep(a.warm)
    words = right = right_f = lines_ok = 0
    ms = []
    bad = []
    results = []
    for n, want in enumerate(lines):
        typed, fixed = [], {}
        for i, c in enumerate(want):
            if c == ' ':
                typed.append(' ')
            elif c in KEY_OF:
                k = KEY_OF[c]
                typed.append(k)
                if a.tiny and not c.isalpha():
                    fixed[str(i)] = c
                elif c.isupper() or c in shift_of.values():
                    fixed[str(i)] = ''.join(shift_of.get(x) or x.upper() for x in COLUMNS[k])
            else:
                typed.append(c)
                fixed[str(i)] = c
        ctx = '\n'.join(lines[max(0, n - a.context):n]) + '\n' if a.context and n else ''
        got = ''
        if a.gap:
            srv.pause(a.gap)
        for i in range(1, len(typed) + 1):
            t = time.perf_counter()
            if i > 1 and a.pace:
                time.sleep(max(0.0, last + a.pace - t))
                t = time.perf_counter()
            last = t
            r = srv.ask(op='decode', typed=''.join(typed[:i]), fixed={k: v for k, v in fixed.items() if int(k) < i},
                        live=True, slips=True, exact_shift=True, shift_slips=True, mark_slips=True, run=n + 1,
                        run_offset=0, context=ctx, **({'context_app': a.app} if a.app else {}))
            ms.append((time.perf_counter() - t) * 1000)
            got = r.get('text') or got
        if a.pause:
            for s, e, x in srv.pause():
                if len(x) == e - s:
                    got = got[:s] + x + got[e:]
        gw, ww = got.split(), want.split()
        ok = sum(g == w for g, w in zip(gw, ww))
        okf = sum(fold(g).lower() == fold(w).lower() for g, w in zip(gw, ww))
        words += len(ww)
        right += ok
        right_f += okf
        lines_ok += got == want
        results.append(dict(want=want, got=got))
        if got != want:
            bad.append((want, got))
            if a.show:
                print('  - %s\n  + %s' % (want, got), flush=True)
    srv.close()
    ms.sort()
    out = dict(sentences=len(lines), words=words, word_acc=round(right / words, 4), word_acc_folded=round(right_f / words, 4),
               line_acc=round(lines_ok / len(lines), 4), ms_mean=round(sum(ms) / len(ms), 1), ms_p95=round(ms[int(len(ms) * 0.95)], 1),
               load_ms=srv.load_ms)
    print(json.dumps(out))
    if a.json:
        json.dump(dict(out, results=results, settings=env), open(a.json, 'w'), ensure_ascii=False, indent=1)


if __name__ == '__main__':
    main()
