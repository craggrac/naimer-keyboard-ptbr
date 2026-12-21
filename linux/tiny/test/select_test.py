#!/usr/bin/env python3
"""Which decoder naimer-core starts, in folders of its own: naimer-tiny wherever the tiny model is installed, with any
keys; Python's homerow.server (the language model, legacy) only when chosen and installed, or on an install without
the tiny model; else none, and every key goes through as typed. Also that a decoder failing never swallows a key.
Python is a stand-in that only says it is ready and notes that it was started.

    select_test.py NAIMER_CORE NAIMER_TINY MODEL [--double]

--double: MODEL is the stand-in's (linux/tiny/test/double), whose words the typing checks use.
"""
import json
import os
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import time

failures = []


def check(ok, what):
    print(('ok   ' if ok else 'FAIL ') + what)
    if not ok:
        failures.append(what)


FAKE_PYTHON = r'''#!/bin/sh
# a stand-in for the decoder's Python: says it started and is ready, then waits for its input to close
echo started >> "$NAIMER_TEST_MARK"
echo '{"ready": true, "decoder": "sent"}'
exec cat > /dev/null
'''
# the ten keys by their column's name: Mac key codes of the home row (a s d f g h j k l ;), and what each types as it is
HOME = {'a': 0, 's': 1, 'e': 2, 't': 3, 'g': 5, 'y': 4, 'n': 38, 'i': 40, 'o': 37, 'h': 41}
OWN = {'a': 'a', 's': 's', 'e': 'd', 't': 'f', 'g': 'g', 'y': 'h', 'n': 'j', 'i': 'k', 'o': 'l', 'h': ';', ' ': ' '}
SPACE = 49


class Case:
    def __init__(self, tmp, name, core, tiny, model, decoder=None, keys=None, lang=None, env=None, model_at=None,
                 llama=False):
        self.dir = os.path.join(tmp, name)
        self.sup = os.path.join(self.dir, 'data', 'support')
        self.state = os.path.join(self.dir, 'state')
        self.rt = os.path.join(self.dir, 'rt')
        for d in (self.sup, self.state, self.rt):
            os.makedirs(d)
        self.mark = os.path.join(self.dir, 'python-started')
        py = os.path.join(self.dir, 'python')
        open(py, 'w').write(FAKE_PYTHON)
        os.chmod(py, 0o755)
        if llama:
            # the language model as linux/install.sh --llama leaves it: homerow.server and models/sent in the runtime
            os.makedirs(os.path.join(self.rt, 'homerow'))
            open(os.path.join(self.rt, 'homerow', 'server.py'), 'w').close()
            os.makedirs(os.path.join(self.rt, 'models', 'sent'))
        if decoder:
            open(os.path.join(self.sup, 'decoder'), 'w').write(decoder + '\n')
        if keys:
            open(os.path.join(self.sup, 'keys'), 'w').write(keys + '\n')
        if lang:
            open(os.path.join(self.sup, 'lang'), 'w').write(lang + '\n')
        # the model where naimer-keyboard motor puts it: tiny/naimer.bin beside the support folder
        if model_at != 'none':
            os.makedirs(os.path.join(self.dir, 'data', 'tiny'))
            shutil.copy(model_at or model, os.path.join(self.dir, 'data', 'tiny', 'naimer.bin'))
        e = {k: v for k, v in os.environ.items() if not k.startswith(('HOMEROW_', 'NAIMER_'))}
        e.update(NAIMER_SUPPORT=self.sup, NAIMER_STATE=self.state, NAIMER_RT=self.rt, NAIMER_PYTHON=py,
                 NAIMER_TINY_SERVER=tiny, NAIMER_TEST_MARK=self.mark, HOMEROW_LAYOUT='qwerty')
        e.update(env or {})
        self.p = subprocess.Popen([core], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, env=e,
                                  text=True, bufsize=1, start_new_session=True)
        self.buf = b''
        self.id = 0
        self.screen = ''
        self.readies = []

    def read(self, timeout):
        # lines read off the descriptor itself: a buffered readline would keep the next ones where select cannot see
        end = time.monotonic() + timeout
        while b'\n' not in self.buf:
            if not select.select([self.p.stdout], [], [], max(0, end - time.monotonic()))[0]:
                return None
            chunk = os.read(self.p.stdout.fileno(), 1 << 16)
            if not chunk:
                return None
            self.buf += chunk
        line, self.buf = self.buf.split(b'\n', 1)
        m = json.loads(line)
        if 'ready' in m:
            self.readies.append(m['ready'])
        if 'post' in m:
            d, t = m['post']
            self.screen = (self.screen[:-d] if d else self.screen) + t
        return m

    def ready(self, timeout=8):
        end = time.monotonic() + timeout
        while time.monotonic() < end:
            m = self.read(end - time.monotonic())
            if m is not None and 'ready' in m:
                return m['ready']
        return None

    def send(self, **m):
        self.p.stdin.write(json.dumps(m) + '\n')
        self.p.stdin.flush()

    def key(self, code, ch):
        """a key down and up, as the front end tells it; its answer put on the screen as the front end types it"""
        self.id += 1
        t = time.monotonic()
        self.send(t='key', id=self.id, code=code, mods=0, rep=False, time=t)
        self.send(t='up', code=code, time=t + 0.03)
        while True:
            m = self.read(5)
            if m is None:
                return None
            if m.get('id') == self.id:
                break
        if m['way'] == 'pass':
            self.screen += ch
        elif m['way'] == 'edit':
            self.screen = (self.screen[:-m['d']] if m['d'] else self.screen) + m['text'] + (ch if m.get('then') else '')
        return m['way']

    def type(self, keys):
        """the ten keys named in KEYS (column names, spaces as Space): their answers"""
        return [self.key(SPACE if c == ' ' else HOME[c], OWN[c]) for c in keys]

    def settle(self, secs=0.6):
        end = time.monotonic() + secs
        while time.monotonic() < end:
            self.read(end - time.monotonic())

    def children(self):
        """the pids and command lines of the processes naimer-core started"""
        out = []
        for pid in os.listdir('/proc'):
            try:
                if pid.isdigit() and open('/proc/%s/stat' % pid).read().rsplit(')', 1)[1].split()[1] == str(self.p.pid):
                    out.append((int(pid), open('/proc/%s/cmdline' % pid, 'rb').read().replace(b'\0', b' ').decode(errors='replace'),
                                open('/proc/%s/environ' % pid, 'rb').read().split(b'\0')))
            except (OSError, IndexError):
                pass
        return out

    def tiny_env(self, name):
        """NAME in the environment of the naimer-tiny naimer-core started (None: no naimer-tiny, '': not set)"""
        for _, cmd, env in self.children():
            if 'naimer-tiny' in cmd:
                for kv in env:
                    if kv.startswith(name.encode() + b'='):
                        return kv.split(b'=', 1)[1].decode()
                return ''
        return None

    def python_starts(self):
        try:
            return len(open(self.mark).read().split())
        except OSError:
            return 0

    def log(self):
        try:
            return open(os.path.join(self.state, 'core.log'), errors='replace').read()
        except OSError:
            return ''

    def stop(self):
        try:
            self.p.stdin.close()
            self.p.wait(10)
        except (subprocess.TimeoutExpired, BrokenPipeError):
            os.killpg(self.p.pid, 9)
            self.p.wait()


def main():
    core, tiny, model = sys.argv[1:4]
    double = '--double' in sys.argv
    tmp = tempfile.mkdtemp(prefix='naimer-tiny-select-')
    try:
        run(tmp, core, tiny, model, double)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    if failures:
        raise SystemExit('%d failed' % len(failures))
    print('selection: all passed')


def expect(c, ready, python, what, log_has=(), tiny=None):
    r = c.ready()
    time.sleep(0.3)
    n = c.python_starts()
    log = c.log()
    kids = [cmd for _, cmd, _ in c.children()]
    ok = (r is ready and (n > 0) == python and all(x in log for x in log_has)
          and (tiny is None or any('naimer-tiny' in x for x in kids) == tiny))
    check(ok, '%s (ready %s, Python started %d times, children %s%s)' % (what, r, n, kids, '' if ok else '; log: ' + log[-700:]))


def run(tmp, core, tiny, model, double):
    def case(name, **kw):
        return Case(tmp, name, core, tiny, model, **kw)

    c = case('default')
    expect(c, True, False, 'by default the tiny model, its model found beside the support folder', ['decoder-chosen tiny=1.0'],
           tiny=True)
    check(c.tiny_env('HOMEROW_HAND') == '', 'with the ten keys, no hand set')
    # all 26 keys (three taps of the right Alt key): naimer-tiny again, for 26 keys; and back
    c.send(t='keys')
    time.sleep(1.5)
    check(c.python_starts() == 0 and c.tiny_env('HOMEROW_HAND') == 'all', '26 keys at once: naimer-tiny for 26 keys, no Python')
    c.send(t='keys')
    time.sleep(1.5)
    check(c.python_starts() == 0 and c.tiny_env('HOMEROW_HAND') == '', 'ten keys again: naimer-tiny for ten, no Python')
    check(c.readies.count(False) == 0, 'never without a decoder: %s' % c.readies)
    c.stop()

    for keys, hand in (('26', 'all'), ('left', 'left'), ('right', 'right')):
        c = case('tiny-' + keys, keys=keys)
        expect(c, True, False, 'keys %s: the tiny model reads them' % keys, ['decoder-chosen tiny=1.0'], tiny=True)
        check(c.tiny_env('HOMEROW_HAND') == hand, 'keys %s: naimer-tiny told HOMEROW_HAND=%s' % (keys, hand))
        c.stop()

    c = case('legacy', model_at='none', llama=True)
    expect(c, True, True, 'an install with the language model and no tiny model: the language model',
           ['decoder-chosen tiny=0.0 llama=1.0'], tiny=False)
    c.stop()
    c = case('both', llama=True)
    expect(c, True, False, 'both installed, nothing chosen: the tiny model, Python never started', ['decoder-chosen tiny=1.0'],
           tiny=True)
    c.stop()
    c = case('llama-chosen', decoder='llama', llama=True)
    expect(c, True, True, 'the language model chosen and installed: the language model', ['llama_asked=1.0'], tiny=False)
    c.stop()
    c = case('llama-chosen-missing', decoder='llama')
    expect(c, True, False, 'the language model chosen but not installed: the tiny model', ['decoder-chosen tiny=1.0'], tiny=True)
    c.stop()
    c = case('env-llama', decoder='tiny', llama=True, env=dict(NAIMER_DECODER='llama'))
    expect(c, True, True, 'NAIMER_DECODER=llama over the file')
    c.stop()
    c = case('tiny-no-model', decoder='tiny', model_at='none', llama=True)
    expect(c, False, False, 'tiny chosen without its model: no decoder (no language model in its place)', ['tiny_model=0.0'],
           tiny=False)
    c.stop()
    c = case('tiny-no-server', llama=True, env=dict(NAIMER_TINY_SERVER=os.path.join(tmp, 'none')))
    expect(c, True, True, 'nothing chosen, no naimer-tiny, the language model installed: the language model',
           ['tiny_server=0.0'])
    c.stop()
    c = case('nothing', model_at='none')
    expect(c, False, False, 'nothing installed: no decoder', ['decoder-chosen tiny=0.0 llama=0.0'], tiny=False)
    c.send(t='on')
    c.send(t='front', app='kitty', window='w', kind=None, terminal=False)
    ways = c.type('oi gneo')
    check(ways == ['pass'] * 7 and c.screen == 'lk gjdl', 'and every key goes through as typed: %s %r' % (ways, c.screen))
    c.stop()
    c = case('tiny-en', lang='en', llama=True)
    expect(c, False, False, 'English with the tiny model: no decoder, Python never started', ['pt=0.0'], tiny=False)
    c.stop()
    c = case('llama-en', decoder='llama', lang='en', llama=True)
    expect(c, True, True, 'English with the language model chosen: the language model')
    c.stop()
    c = case('norman', llama=True, env=dict(HOMEROW_LAYOUT='norman'))
    expect(c, False, False, 'Norman with the tiny model: no decoder', ['qwerty=0.0'], tiny=False)
    c.stop()

    bad = os.path.join(tmp, 'bad.bin')
    open(bad, 'w').write('damaged')
    c = case('tiny-damaged', model_at=bad, llama=True)
    expect(c, False, False, 'a model that does not load: no decoder, the language model not started', tiny=False)
    c.send(t='on')
    c.send(t='front', app='kitty', window='w', kind=None, terminal=False)
    ways = c.type('oi')
    check(ways == ['pass', 'pass'] and c.screen == 'lk', 'and the keys go through as typed: %s %r' % (ways, c.screen))
    c.stop()

    if double:
        # the decoder dies in the middle of a line: no key is lost, the keys after it go through as typed, and it is
        # started again
        c = case('tiny-dies')
        expect(c, True, False, 'the tiny model reads', tiny=True)
        c.send(t='on')
        c.send(t='front', app='kitty', window='w', kind=None, terminal=False)
        c.type('oi ')
        c.settle()
        before = c.screen
        for pid, cmd, _ in c.children():
            if 'naimer-tiny' in cmd:
                os.kill(pid, signal.SIGKILL)
        time.sleep(0.2)
        ways = c.type('gneo')
        c.settle(0.3)
        check(before == 'oi ' and ways == ['pass'] * 4 and c.screen == 'oi gjdl',
              'killed mid-line: the keys after it go through as typed (%r then %s, %r)' % (before, ways, c.screen))
        r = c.ready(6)
        check(r is True and c.python_starts() == 0, 'and it is started again, no Python (ready %s)' % r)
        c.send(t='break', why='mouse')
        c.screen = ''
        c.type('gneo gen')
        c.settle()
        check(c.screen == 'tudo bem', 'and reads again: %r' % c.screen)
        c.stop()


if __name__ == '__main__':
    main()
