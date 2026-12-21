#!/usr/bin/env python3
"""Types sentences into naimer-core (linux/core) as the Linux front end does, onto a screen of its own, and checks what
ends up on it: the whole path from key to screen (the typist, its decoder, the corrections that come late), no window.

    tools/core_sim.py SENTENCES [--core PATH] [--pace 0.15] [--app APP] [--limit N] [--show]
                      [--shifts]   also tries both Shift keys on each line's last word and checks the line changes
                      [--retype]   also holds both Shift keys and types an earlier word's keys again, and checks that
                                   only that word changed
                      [--keys 26]  types every letter with its own key (the 26 keys, three taps of the right Alt key)
                      [--hand left|right]  three taps of that hand's Shift key first, then types with that hand alone
                                   (a key of the other half typed with its mirror on this half, a shifted mark with its
                                   key alone, as naimer-core reads one hand; the left hand's Return is Tab)
                      [--auto]     with --hand, no Shift taps: naimer-core recognises the hand by itself (autoHand), and
                                   each line ends with Return
                      [--tiny-server PATH --tiny-model FILE]  the tiny model's decoder (linux/tiny/build.sh) and its
                                   model, on the CPU
                      [--decoder llama]  the legacy language model of --rt (with its Python and model) instead, under
                                   the GPU lock
                      [--expect ACC]  fails unless at least this share of the words came out right

Each line is typed with its home-row keys (Shift for capitals, the key itself for what is not a letter), then Return.
"""
import argparse
import json
import os
import select
import shutil
import signal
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
# with one hand a shifted mark is its key without Shift (Shift there gives the mirror's capital)
MARKS = {':': ';', '?': '/', '"': "'", '<': ',', '>': '.'}
GRID = ["qwertyuiop", "asdfghjkl;", "zxcvbnm,./"]
TAB = 48


def one_hand(c, hand):
    """the key one hand types c with: its own if it is on that half, else its mirror on that half"""
    if hand == 'left' and c == "'":
        return 'a'
    for row in GRID:
        if c in row:
            j = row.index(c)
            return c if (j < 5) == (hand == 'left') else row[9 - j]
    return c


def fold(s):
    return ''.join(c for c in unicodedata.normalize('NFD', s) if unicodedata.category(c) != 'Mn')


# what naimer-core logs when its decoder cannot serve it: the load is given up at once
STUCK = ('decoder-hand-unfit', 'decoder-died', 'decoder-launch-failed')


class Core:
    def __init__(self, path, env, load_timeout):
        # a session of its own: naimer-core and the decoder it starts are stopped together, whatever stops this
        self.p = subprocess.Popen([path], stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env, text=True, bufsize=1,
                                  start_new_session=True)
        self.log = os.path.join(env['NAIMER_STATE'], 'core.log')
        self.id = 0
        self.buf = b''
        self.screen = ''
        self.posts = 0
        end = time.monotonic() + load_timeout
        ready = None
        while ready is None:
            left = end - time.monotonic()
            if left <= 0:
                self.fail('the decoder did not load in %d s' % load_timeout)
            m = self.read(min(left, 1.0))
            if m is not None and 'ready' in m:
                ready = m['ready']
            elif m is None:
                stuck = [ln for ln in self.log_tail(40) if any(w in ln for w in STUCK)]
                if stuck:
                    self.fail('the decoder cannot serve naimer-core: ' + stuck[-1].strip())
        if not ready:
            self.fail('the decoder did not load')

    def log_tail(self, n):
        try:
            with open(self.log, encoding='utf-8', errors='replace') as f:
                return f.readlines()[-n:]
        except OSError:
            return []

    def fail(self, why):
        self.stop()
        raise SystemExit('%s\n%s' % (why, ''.join(self.log_tail(8))))

    def stop(self):
        if self.p.poll() is None:
            try:
                os.killpg(self.p.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            self.p.wait()

    def read(self, timeout):
        # lines read off the descriptor itself: a buffered readline would keep the next ones where select cannot see
        end = None if timeout is None else time.monotonic() + timeout
        while b'\n' not in self.buf:
            if end is not None and not select.select([self.p.stdout], [], [], max(0, end - time.monotonic()))[0]:
                return None
            chunk = os.read(self.p.stdout.fileno(), 1 << 16)
            if not chunk:
                raise SystemExit('naimer-core stopped (exit %s)' % self.p.wait())
            self.buf += chunk
        line, self.buf = self.buf.split(b'\n', 1)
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
                self.fail('no answer to a key in 5 s')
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
    ap.add_argument('--rt', default=os.path.join(ROOT, 'decoder'),
                    help="the decoder naimer-core starts (this repository's, not the installed one)")
    ap.add_argument('--load-timeout', type=float, default=180)
    ap.add_argument('--pace', type=float, default=0.15)
    ap.add_argument('--app', default='kitty')
    ap.add_argument('--limit', type=int, default=0)
    ap.add_argument('--show', action='store_true')
    ap.add_argument('--shifts', action='store_true')
    ap.add_argument('--warm', type=float, default=20, help='seconds idle after loading, as before you first type')
    ap.add_argument('--retype', action='store_true')
    ap.add_argument('--keys', type=int, choices=(10, 26), default=10)
    ap.add_argument('--hand', choices=('left', 'right'))
    ap.add_argument('--auto', action='store_true')
    ap.add_argument('--decoder', choices=('llama', 'tiny'), default='tiny')
    ap.add_argument('--tiny-server', default=os.path.join(ROOT, 'linux', 'tiny', 'build', 'naimer-tiny'))
    ap.add_argument('--tiny-model', default=os.path.expanduser('~/.local/share/naimer-keyboard/tiny/naimer.bin'))
    ap.add_argument('--expect', type=float)
    a = ap.parse_args()
    lines = [l.strip() for l in open(a.sentences, encoding='utf-8') if l.strip() and not l.startswith('#')]
    lines = lines[:a.limit] if a.limit else lines
    sys.path.insert(0, HERE)
    from bench import gpu_lock
    for sig in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, lambda *_: sys.exit('stopped'))
    lock = gpu_lock() if a.decoder == 'llama' else None
    # the lines typed here are learned (typed.jsonl): on a copy of the support folder, never into the one given
    env = dict(os.environ)
    tmp = tempfile.mkdtemp(prefix='naimer-sim-')
    src = os.environ.get('NAIMER_SUPPORT')
    if src and os.path.isdir(src):
        shutil.copytree(src, os.path.join(tmp, 'support'))
    env['NAIMER_SUPPORT'] = os.path.join(tmp, 'support')
    os.makedirs(env['NAIMER_SUPPORT'], exist_ok=True)
    keys_file = os.path.join(env['NAIMER_SUPPORT'], 'keys')
    if a.keys == 26:
        open(keys_file, 'w').write('26\n')
    elif os.path.exists(keys_file):
        os.remove(keys_file)
    env.setdefault('NAIMER_STATE', os.path.join(tmp, 'state'))
    env['NAIMER_RT'] = os.path.abspath(a.rt)
    env.pop('NAIMER_PYTHON', None)
    env['NAIMER_DECODER'] = a.decoder
    if a.decoder == 'tiny':
        env['NAIMER_TINY_SERVER'] = os.path.abspath(a.tiny_server)
        env['NAIMER_TINY_MODEL'] = os.path.abspath(a.tiny_model)
    if os.path.isdir(os.path.join(a.rt, 'cuda')):
        env.setdefault('CUDA_HOME', os.path.join(os.path.abspath(a.rt), 'cuda'))
    os.makedirs(env['NAIMER_STATE'], exist_ok=True)
    core = None
    try:
        core = Core(a.core, env, a.load_timeout)
        if a.decoder == 'tiny':
            log = ''.join(core.log_tail(200))
            if 'decoder-chosen tiny=1.0' not in log:
                core.fail('the tiny decoder is not the one reading')
        out = simulate(a, core, lines)
    finally:
        if core is not None:
            core.stop()
        if lock is not None:
            lock.close()
        shutil.rmtree(tmp, ignore_errors=True)
    print(json.dumps(out))
    if a.expect is not None and out['word_acc'] < a.expect:
        raise SystemExit('words right %.4f, below %.4f' % (out['word_acc'], a.expect))


def type_line(a, core, want):
    """types one line (its Return not yet) on a screen of its own as a.keys, a.hand and a.auto say, a.pace apart; what
    the screen shows once naimer-core is done with it"""
    core.screen = ''
    if a.hand and not a.auto:
        # three quick taps of that hand's Shift key: it types alone until a key of the other half
        sk = LSHIFT if a.hand == 'left' else RSHIFT
        for _ in range(3):
            core.shift(sk, True)
            core.idle(0.05)
            core.shift(sk, False)
            core.idle(0.08)
    for c in want:
        if c == ' ':
            code, sh = MAC[' ']
        elif a.hand and (c.isalpha() or c in ",./;'"):
            code, sh = MAC[one_hand(fold(c).lower(), a.hand)][0], c.isupper()
        elif a.hand and c in MARKS:
            code, sh = MAC[one_hand(MARKS[c], a.hand)][0], False
        elif a.keys == 26 and c.isalpha():
            code, sh = MAC[fold(c).lower()][0], c.isupper()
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
    return core.screen


def end_line(a, core):
    """the line's Return (the left hand's Tab while it types alone)"""
    core.key(TAB if a.hand == 'left' and not a.auto else RETURN, char='\n')
    core.idle(0.3)


def simulate(a, core, lines):
    core.send(t='on')
    core.send(t='front', app=a.app, window='sim', kind=None, terminal=False)
    core.idle(a.warm)
    words = right = right_f = ok = changed = retyped = retry_lines = 0
    for want in lines:
        before = type_line(a, core, want)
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
        end_line(a, core)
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
    try:
        core.p.wait(10)
    except subprocess.TimeoutExpired:
        pass
    out = dict(sentences=len(lines), words=words, word_acc=round(right / words, 4), word_acc_folded=round(right_f / words, 4),
               line_acc=round(ok / len(lines), 4), late_changes=core.posts)
    if a.shifts:
        out['shift_changed'] = changed
    if a.retype:
        out['retyped'] = '%d of %d' % (retyped, retry_lines)
    return out


if __name__ == '__main__':
    main()
