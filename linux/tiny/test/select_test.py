#!/usr/bin/env python3
"""Which decoder naimer-core starts: Python's homerow.server (the language model, the default) or naimer-tiny, in
folders of its own, with a stand-in for Python that only says it is ready and notes that it was started.

    select_test.py NAIMER_CORE NAIMER_TINY MODEL [--double]

--double: MODEL is the stand-in's (linux/tiny/test/double), so a damaged model can be made to fail as it would.
"""
import json
import os
import select
import shutil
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
if [ -n "$HOMEROW_HAND" ]; then
  echo '{"ready": true, "decoder": "sent", "hand": {"hand": "'"$HOMEROW_HAND"'", "keys": "x"}}'
else
  echo '{"ready": true, "decoder": "sent"}'
fi
exec cat > /dev/null
'''


class Case:
    def __init__(self, tmp, name, core, tiny, model, decoder=None, keys=None, lang=None, env=None, model_at=None):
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
        return json.loads(line)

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

    def children(self):
        """the command lines of the processes naimer-core started"""
        out = []
        for pid in os.listdir('/proc'):
            try:
                if pid.isdigit() and open('/proc/%s/stat' % pid).read().rsplit(')', 1)[1].split()[1] == str(self.p.pid):
                    out.append(open('/proc/%s/cmdline' % pid, 'rb').read().replace(b'\0', b' ').decode(errors='replace'))
            except (OSError, IndexError):
                pass
        return out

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


def expect(c, ready, python, what, log_has=()):
    r = c.ready()
    time.sleep(0.3)
    n = c.python_starts()
    log = c.log()
    ok = r is ready and (n > 0) == python and all(x in log for x in log_has)
    check(ok, '%s (ready %s, Python started %d times%s)' % (what, r, n, '' if ok else '; log: ' + log[-600:]))


def run(tmp, core, tiny, model, double):
    def case(name, **kw):
        return Case(tmp, name, core, tiny, model, **kw)

    c = case('default')
    expect(c, True, True, 'by default the language model (Python)', ['decoder-chosen tiny=0.0 tiny_asked=0.0'])
    c.stop()

    c = case('tiny', decoder='tiny')
    expect(c, True, False, 'tiny chosen: naimer-tiny, no Python, its model found beside the support folder',
           ['decoder-chosen tiny=1.0'])
    # all 26 keys (three taps of the right Alt key): the language model, and back to the tiny one with ten keys
    check(any('naimer-tiny' in x for x in c.children()), 'naimer-tiny is the process reading: %s' % c.children())
    c.send(t='keys')
    time.sleep(1.5)
    kids = c.children()
    check(c.python_starts() == 1 and not any('naimer-tiny' in x for x in kids),
          '26 keys at once: Python started for them, naimer-tiny stopped: %s' % kids)
    c.send(t='keys')
    time.sleep(1.5)
    kids = c.children()
    check(c.python_starts() == 1 and any('naimer-tiny' in x for x in kids) and not any('cat' == x.strip() for x in kids),
          'ten keys again: naimer-tiny again, Python stopped: %s' % kids)
    c.stop()

    # (the stand-in Python does not say which keys it reads, so naimer-core never takes it as ready here)
    c = case('tiny-26', decoder='tiny', keys='26')
    expect(c, None, True, 'tiny chosen with all 26 keys: the language model', ['decoder-chosen tiny=0.0 tiny_asked=1.0'])
    c.stop()
    c = case('tiny-left', decoder='tiny', keys='left')
    expect(c, None, True, 'tiny chosen with the left hand alone: the language model',
           ['decoder-chosen tiny=0.0 tiny_asked=1.0'])
    c.stop()
    c = case('tiny-en', decoder='tiny', lang='en')
    expect(c, True, True, 'tiny chosen in English: the language model', ['decoder-tiny-missing', 'pt=0.0'])
    c.stop()
    c = case('tiny-no-model', decoder='tiny', model_at='none')
    expect(c, True, True, 'tiny chosen without its model: the language model', ['model=0.0'])
    c.stop()
    c = case('tiny-no-server', decoder='tiny', env=dict(NAIMER_TINY_SERVER=os.path.join(tmp, 'none')))
    expect(c, True, True, 'tiny chosen without naimer-tiny: the language model', ['server=0.0'])
    c.stop()
    c = case('env-llama', decoder='tiny', env=dict(NAIMER_DECODER='llama'))
    expect(c, True, True, 'NAIMER_DECODER=llama over the file')
    c.stop()
    if double:
        bad = os.path.join(tmp, 'bad.bin')
        open(bad, 'w').write('damaged')
        c = case('tiny-damaged', decoder='tiny', model_at=bad)
        expect(c, True, True, 'a model that does not load: the language model takes over', ['decoder-tiny-gave-way'])
        c.stop()


if __name__ == '__main__':
    main()
