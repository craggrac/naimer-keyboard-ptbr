#!/usr/bin/env python3
"""Types sentences into naimer-core (linux/core) as the Linux front end does, onto a screen of its own, and checks what
ends up on it: the whole path from key to screen (the typist, its decoder, the corrections that come late), no window.

    tools/core_sim.py SENTENCES [--core PATH] [--pace 0.15] [--app APP] [--limit N] [--show]
                      [--shifts]   also tries both Shift keys on each line's last word and checks the line changes
                      [--retype]   also holds both Shift keys and types an earlier word's keys again, and checks that
                                   only that word changed

Each line is typed with its home-row keys (Shift for capitals, the key itself for what is not a letter), then Return.
"""
import argparse
import json
import os
import select
import shutil
import subprocess
import sys
import tempfile
import time
import unicodedata

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
sys.path.insert(0, os.path.join(ROOT, 'decoder'))
os.environ.setdefault('HOMEROW_LAYOUT', 'qwerty')
from homerow.keymap import KEY_OF  # noqa: E402

# Mac key codes (what naimer-core reads), U.S. layout: character -> (code, shift)
MAC = {}
for row, shifted, codes in (
        ("`1234567890-=", "~!@#$%^&*()_+", [50, 18, 19, 20, 21, 23, 22, 26, 28, 25, 29, 27, 24]),
        ("qwertyuiop[]\\", "QWERTYUIOP{}|", [12, 13, 14, 15, 17, 16, 32, 34, 31, 35, 33, 30, 42]),
        ("asdfghjkl;'", "ASDFGHJKL:\"", [0, 1, 2, 3, 5, 4, 38, 40, 37, 41, 39]),
        ("zxcvbnm,./", "ZXCVBNM<>?", [6, 7, 8, 9, 11, 45, 46, 43, 47, 44])):
    for c, s, k in zip(row, shifted, codes):
        MAC[c] = (k, False)
        MAC[s] = (k, True)
MAC[' '] = (49, False)
RETURN, LSHIFT, RSHIFT, SHIFT_BIT = 36, 56, 60, 1
HOME_KEY = {'a': 'a', 's': 's', 'e': 'd', 't': 'f', 'g': 'g', 'y': 'h', 'n': 'j', 'i': 'k', 'o': 'l', 'h': ';'}


def fold(s):
    return ''.join(c for c in unicodedata.normalize('NFD', s) if unicodedata.category(c) != 'Mn')


class Core:
    def __init__(self, path, env):
        self.p = subprocess.Popen([path], stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env, text=True, bufsize=1)
        self.id = 0
        self.screen = ''
        self.posts = 0
        ready = None
        while ready is None:
            m = self.read(None)
            if m is not None and 'ready' in m:
                ready = m['ready']
        if not ready:
            raise SystemExit('the decoder did not load')

    def read(self, timeout):
        if timeout is not None and not select.select([self.p.stdout], [], [], timeout)[0]:
            return None
        line = self.p.stdout.readline()
        if not line:
            raise SystemExit('naimer-core stopped (exit %s)' % self.p.wait())
        return json.loads(line)

    def apply(self, d, text):
        self.screen = (self.screen[:-d] if d else self.screen) + text

    def take(self, m):
        if 'post' in m:
            d, t = m['post']
            self.apply(d, t)
            self.posts += 1

    def send(self, **m):
        self.p.stdin.write(json.dumps(m) + '\n')
        self.p.stdin.flush()

    def key(self, code, shift=False, char='', held=0.06):
        # the key goes up HELD seconds after it went down, told at once as the front end does (it does not wait for the
        # answer to forward a release): a slow answer is not a long press
        self.id += 1
        t = time.monotonic()
        self.send(t='key', id=self.id, code=code, mods=SHIFT_BIT if shift else 0, rep=False, time=t)
        self.send(t='up', code=code, time=t + held)
        while True:
            m = self.read(5)
            if m is None:
                raise SystemExit('no answer to a key')
            if m.get('id') == self.id:
                break
            self.take(m)
        if m['way'] == 'pass':
            self.apply(0, char)
        elif m['way'] == 'edit':
            self.apply(m['d'], m['text'] + (char if m.get('then') else ''))
        return m

    def idle(self, secs):
        end = time.monotonic() + secs
        while True:
            left = end - time.monotonic()
            if left <= 0:
                return
            m = self.read(left)
            if m is not None:
                self.take(m)

    def shift(self, code, down):
        self.send(t='shift', code=code, down=down, time=time.monotonic())


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('sentences')
    ap.add_argument('--core', default=os.path.join(ROOT, 'linux', 'core', 'build', 'naimer-core'))
    ap.add_argument('--pace', type=float, default=0.15)
    ap.add_argument('--app', default='kitty')
    ap.add_argument('--limit', type=int, default=0)
    ap.add_argument('--show', action='store_true')
    ap.add_argument('--shifts', action='store_true')
    ap.add_argument('--warm', type=float, default=20, help='seconds idle after loading, as before you first type')
    ap.add_argument('--retype', action='store_true')
    a = ap.parse_args()
    lines = [l.strip() for l in open(a.sentences, encoding='utf-8') if l.strip() and not l.startswith('#')]
    lines = lines[:a.limit] if a.limit else lines
    sys.path.insert(0, HERE)
    from bench import gpu_lock
    lock = gpu_lock()
    # the lines typed here are learned (typed.jsonl): on a copy of the support folder, never into the one given
    env = dict(os.environ)
    tmp = tempfile.mkdtemp(prefix='naimer-sim-')
    src = os.environ.get('NAIMER_SUPPORT')
    if src and os.path.isdir(src):
        shutil.copytree(src, os.path.join(tmp, 'support'))
    env['NAIMER_SUPPORT'] = os.path.join(tmp, 'support')
    env.setdefault('NAIMER_STATE', os.path.join(tmp, 'state'))
    core = Core(a.core, env)
    core.send(t='on')
    core.send(t='front', app=a.app, window='sim', kind=None, terminal=False)
    core.idle(a.warm)
    words = right = right_f = ok = changed = retyped = retry_lines = 0
    for want in lines:
        core.screen = ''
        for c in want:
            if c == ' ':
                code, sh = MAC[' ']
            elif c in KEY_OF and (c.isalpha() or fold(c) != c):
                code, sh = MAC[HOME_KEY[KEY_OF[c]]][0], c.isupper()
            elif c in MAC:
                code, sh = MAC[c]
            else:
                continue
            if sh:
                core.shift(LSHIFT, True)
            core.key(code, shift=sh, char=c if sh else c.lower() if c in MAC else c)
            if sh:
                core.shift(LSHIFT, False)
            core.idle(a.pace)
        core.idle(0.4)
        before = core.screen
        if a.shifts:
            core.shift(LSHIFT, True)
            core.shift(RSHIFT, True)
            core.shift(RSHIFT, False)
            core.shift(LSHIFT, False)
            core.idle(0.6)
            changed += core.screen != before
            core.shift(LSHIFT, True)
            core.shift(RSHIFT, True)
            core.shift(RSHIFT, False)
            core.shift(LSHIFT, False)
            core.idle(0.6)
        got = before
        if a.retype:
            ws = before.split(' ')
            pick = next((i for i, w in enumerate(ws[:-1]) if len(w) >= 3 and w.isalpha()), None)
            if pick is not None:
                retry_lines += 1
                core.shift(LSHIFT, True)
                core.idle(0.03)
                core.shift(RSHIFT, True)
                for c in ws[pick]:
                    k = KEY_OF.get(c.lower()) or KEY_OF.get(c)
                    core.key(MAC[HOME_KEY[k]][0], shift=True, char='')
                    core.idle(0.05)
                core.shift(RSHIFT, False)
                core.shift(LSHIFT, False)
                core.idle(0.8)
                now = core.screen.split(' ')
                if len(now) == len(ws) and now[pick] != ws[pick] and all(x == y for i, (x, y) in enumerate(zip(now, ws)) if i != pick):
                    retyped += 1
                elif a.show:
                    print('  retype %r: %s -> %s' % (ws[pick], before, core.screen), flush=True)
        core.key(RETURN, char='\n')
        core.idle(0.3)
        gw, ww = got.split(), want.split()
        words += len(ww)
        right += sum(g == w for g, w in zip(gw, ww))
        right_f += sum(fold(g).lower() == fold(w).lower() for g, w in zip(gw, ww))
        ok += got == want
        if a.show and got != want:
            print('  - %s\n  + %s' % (want, got), flush=True)
    core.send(t='off')
    core.idle(0.3)
    core.p.stdin.close()
    core.p.wait(10)
    lock.close()
    shutil.rmtree(tmp, ignore_errors=True)
    out = dict(sentences=len(lines), words=words, word_acc=round(right / words, 4), word_acc_folded=round(right_f / words, 4),
               line_acc=round(ok / len(lines), 4), late_changes=core.posts)
    if a.shifts:
        out['shift_changed'] = changed
    if a.retype:
        out['retyped'] = '%d of %d' % (retyped, retry_lines)
    print(json.dumps(out))


if __name__ == '__main__':
    main()
