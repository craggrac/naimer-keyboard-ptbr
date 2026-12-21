#!/usr/bin/env python3
"""naimer-core's hand alone on Linux, end to end and without a model: one hand recognised by itself (the Mac app's
autoHand, 1.0.16) and the left hand's keys (1.0.17: Tab goes as Return, the key left of 1 as Tab).

It runs the built naimer-core (linux/core/build/naimer-core, or NAIMER_CORE) as naimer_linux.py does, with the real
homerow.server of decoder/ behind it (chosen as the legacy language model) and a stand-in decoder module in place of the
model: it answers each line with its keys' own letters and says, as STUB_HANDS asks, whether it takes one hand's keys.
With NAIMER_TINY and NAIMER_TINY_MODEL (linux/tiny/build.sh and its model), the same with the tiny model's decoder, which
takes them too. Everything goes into a temporary folder; nothing of yours is read.

    linux/core/build.sh && linux/core/tests/autohand_test.py [-v]
"""
import json
import os
import select
import shutil
import subprocess
import sys
import tempfile
import time
import unittest

sys.dont_write_bytecode = True  # importing tools/ and decoder/ leaves no __pycache__ behind

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(os.path.dirname(HERE)))
sys.path.insert(0, os.path.join(REPO, 'tools'))
import core_sim  # noqa: E402  (its U.S. key codes and the one-hand mirror)

CORE = os.environ.get('NAIMER_CORE') or os.path.join(REPO, 'linux', 'core', 'build', 'naimer-core')
TAB, TILDE, RETURN, SPACE, LSHIFT = 48, 50, 36, 49, 56
# typed with the left hand alone: each letter of the right half with its mirror on the left half
LINE = 'a casa dela fica perto da praia e eu vou todo dia ver o mar com ela'

STUB = '''
import json, os

def takes_hands():
    return os.environ.get('STUB_HANDS') == '1'

def decode(typed, fixed=None, hands=None):
    if hands:
        with open(os.environ['STUB_LOG'], 'a') as f:
            f.write(json.dumps(sorted({str(v) for v in hands.values()})) + '\\n')
    return typed
'''


def left_keys(line):
    return [SPACE if c == ' ' else core_sim.MAC[core_sim.one_hand(c, 'left')][0] for c in line]


class Core:
    """naimer-core with a support folder of its own"""

    def __init__(self, rt, tmp, hands=True, apps=None, keys=None, odds=None, tiny=None):
        self.dir = tempfile.mkdtemp(dir=tmp)
        self.support = os.path.join(self.dir, 'support')
        self.state = os.path.join(self.dir, 'state')
        os.makedirs(self.support)
        if apps is not None:
            with open(os.path.join(self.support, 'apps.json'), 'w') as f:
                json.dump(apps, f)
        if keys is not None:
            with open(os.path.join(self.support, 'keys'), 'w') as f:
                f.write(keys + '\n')
        if odds is not None:
            with open(self.odds_path, 'w') as f:
                json.dump(odds, f)
        self.stub_log = os.path.join(self.dir, 'hands.jsonl')
        env = {k: v for k, v in os.environ.items() if not k.startswith(('NAIMER_', 'HOMEROW_'))}
        env.update(NAIMER_RT=rt, NAIMER_PYTHON=sys.executable, NAIMER_SUPPORT=self.support, NAIMER_STATE=self.state,
                   STUB_HANDS='1' if hands else '0', STUB_LOG=self.stub_log, HOMEROW_LANG='pt', NAIMER_DECODER='llama')
        if tiny:
            env.update(NAIMER_DECODER='tiny', NAIMER_TINY_SERVER=tiny[0], NAIMER_TINY_MODEL=tiny[1])
        self.p = subprocess.Popen([CORE], stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env, text=True, bufsize=1,
                                  start_new_session=True)
        self.id = 0
        self.buf = b''
        self.t = time.monotonic()
        m = self.read(30)
        while 'ready' not in m:
            m = self.read(30)
        assert m['ready'], self.log()

    @property
    def odds_path(self):
        return os.path.join(self.support, 'hand-odds')

    def read(self, timeout):
        # lines read off the descriptor itself: a buffered readline would keep the next ones where select cannot see
        end = time.monotonic() + timeout
        while b'\n' not in self.buf:
            if not select.select([self.p.stdout], [], [], max(0, end - time.monotonic()))[0]:
                raise AssertionError('naimer-core said nothing in %s s\n%s' % (timeout, self.log()))
            chunk = os.read(self.p.stdout.fileno(), 1 << 16)
            if not chunk:
                raise AssertionError('naimer-core stopped\n' + self.log())
            self.buf += chunk
        line, self.buf = self.buf.split(b'\n', 1)
        return json.loads(line)

    def send(self, **m):
        self.p.stdin.write(json.dumps(m) + '\n')
        self.p.stdin.flush()

    def answer(self, i):
        while True:
            m = self.read(10)
            if m.get('id') == i:
                return m

    def tick(self, gap=0.03):
        self.t = max(self.t + gap, time.monotonic())
        return self.t

    def key(self, code, rep=False, up=True):
        self.id += 1
        t = self.tick()
        self.send(t='key', id=self.id, code=code, mods=0, rep=rep, time=t)
        if up:
            self.send(t='up', code=code, time=t + 0.02)
        return self.answer(self.id)

    def type(self, codes):
        return [self.key(c) for c in codes]

    def shift_taps(self, code=LSHIFT):
        for _ in range(3):
            self.send(t='shift', code=code, down=True, time=self.tick(0.05), mods=0)
            self.send(t='shift', code=code, down=False, time=self.tick(0.05), mods=0)
        self.sync()

    def sync(self):
        self.id += 1
        self.send(t='ping', id=self.id)
        self.answer(self.id)

    def on(self, app='kitty'):
        self.send(t='on')
        self.front(app)

    def front(self, app):
        self.send(t='front', app=app, window=app + '-1', kind=None, terminal=False)
        self.sync()

    def off(self):
        self.send(t='off')
        self.sync()

    def stop(self):
        if self.p.poll() is None:
            self.p.stdin.close()
            try:
                self.p.wait(10)
            except subprocess.TimeoutExpired:
                self.p.kill()
                self.p.wait()
        self.p.stdout.close()

    def log(self):
        try:
            with open(os.path.join(self.state, 'core.log'), encoding='utf-8') as f:
                return f.read()
        except OSError:
            return ''

    def logged(self, word, wait=2.0, field=None):
        """the log has a line with WORD, and FIELD=... in it when given (it is written a moment later, from a queue of
        its own)"""
        end = time.monotonic() + wait
        while True:
            for ln in self.log().splitlines():
                w = ln.split()
                if word in w and (field is None or any(f.startswith(field + '=') for f in w)):
                    return True
            if time.monotonic() > end:
                return False
            time.sleep(0.05)

    def counted(self, name):
        return self.logged('counts', field=name)

    def decoder_got_hands(self):
        return os.path.exists(self.stub_log) and os.path.getsize(self.stub_log) > 0


class AutoHand(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if not os.access(CORE, os.X_OK):
            raise unittest.SkipTest('build naimer-core first: linux/core/build.sh (or set NAIMER_CORE)')
        cls.tmp = tempfile.mkdtemp(prefix='naimer-autohand-')
        rt = os.path.join(cls.tmp, 'rt')
        src = os.path.join(REPO, 'decoder')
        shutil.copytree(os.path.join(src, 'homerow'), os.path.join(rt, 'homerow'),
                        ignore=shutil.ignore_patterns('sentence', '__pycache__'))
        shutil.copy(os.path.join(src, 'settings.env'), rt)
        os.makedirs(os.path.join(rt, 'lang', 'pt'))
        shutil.copy(os.path.join(src, 'lang', 'pt', 'settings.env'), os.path.join(rt, 'lang', 'pt'))
        with open(os.path.join(rt, 'homerow', 'decoders', 'sent.py'), 'w') as f:
            f.write(STUB)
        # the language model as installed (linux/install.sh --llama): naimer-core starts it only where it is
        os.makedirs(os.path.join(rt, 'models', 'sent'))
        cls.rt = rt

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp, ignore_errors=True)

    def core(self, **kw):
        c = Core(self.rt, self.tmp, **kw)
        self.addCleanup(c.stop)
        return c

    def test_left_hand_recognised_by_itself(self):
        c = self.core()
        c.on()
        c.type(left_keys(LINE))
        self.assertTrue(c.logged('hand-recognised'), c.log())
        self.assertTrue(c.decoder_got_hands(), 'the decoder was never asked with one hand marked')
        # recognised, the left hand's Tab is Return and the key left of 1 is Tab
        self.assertEqual(c.key(TAB).get('as'), RETURN)
        self.assertEqual(c.key(TILDE).get('as'), TAB)
        # a key of the other half ends it: Tab is Tab again
        c.key(core_sim.MAC['j'][0])
        self.assertIsNone(c.key(TAB).get('as'))
        c.off()
        self.assertTrue(c.counted('hand-recognised-left'), c.log())
        self.assertTrue(c.counted('hand-alone-off-other-half-key'), c.log())
        with open(c.odds_path) as f:
            kept = json.load(f)
        self.assertEqual(len(kept), 4)
        self.assertTrue(all(isinstance(n, int) and n >= 0 for n in kept))
        self.assertGreaterEqual(kept[0], 2020)

    def test_both_hands_not_recognised(self):
        c = self.core()
        c.on()
        home = {'a': 0, 's': 1, 'e': 2, 't': 3, 'g': 5, 'y': 4, 'n': 38, 'i': 40, 'o': 37, 'h': 41}
        c.type([SPACE if ch == ' ' else home.get(ch, 0) for ch in 'a casa e o sol nas ilhas tao lindas se ia'])
        c.off()
        self.assertFalse(c.logged('hand-recognised', wait=0.3), c.log())

    def test_setting_off(self):
        c = self.core(apps={'autoHand': False, 'screen': True})
        c.on()
        c.type(left_keys(LINE))
        self.assertIsNone(c.key(TAB).get('as'))
        c.off()
        self.assertFalse(c.logged('hand-recognised', wait=0.3), c.log())
        self.assertFalse(c.decoder_got_hands())
        self.assertFalse(os.path.exists(c.odds_path))

    def test_setting_read_at_each_switch_on(self):
        c = self.core(apps={'autoHand': False})
        c.on()
        c.off()
        with open(os.path.join(c.support, 'apps.json'), 'w') as f:
            json.dump({'autoHand': True}, f)
        c.on()
        c.type(left_keys(LINE))
        self.assertTrue(c.logged('hand-recognised'), c.log())

    def test_decoder_without_hands(self):
        c = self.core(hands=False)
        c.on()
        c.type(left_keys(LINE))
        self.assertIsNone(c.key(TAB).get('as'))
        c.off()
        self.assertFalse(c.logged('hand-recognised', wait=0.3), c.log())
        self.assertFalse(c.decoder_got_hands())

    def test_all_26_keys(self):
        c = self.core(keys='26')
        c.on()
        c.type(left_keys(LINE))
        self.assertIsNone(c.key(TAB).get('as'))
        c.off()
        self.assertFalse(c.logged('hand-recognised', wait=0.3), c.log())

    def test_not_for_the_phone(self):
        c = self.core()
        c.on(app='iphone')
        c.type(left_keys(LINE))
        self.assertIsNone(c.key(TAB).get('as'))
        c.off()
        self.assertFalse(c.logged('hand-recognised', wait=0.3), c.log())

    def test_phone_ends_the_pcs_hand(self):
        c = self.core()
        c.on()
        c.type(left_keys(LINE))
        self.assertTrue(c.logged('hand-recognised'), c.log())
        c.front('iphone')
        c.type(left_keys('a casa'))
        self.assertIsNone(c.key(TAB).get('as'))
        c.front('kitty')
        self.assertIsNone(c.key(TAB).get('as'))

    def test_key_repeats_are_not_evidence(self):
        c = self.core()
        c.on()
        x = core_sim.MAC['x'][0]
        c.key(x, up=False)
        for _ in range(60):
            c.key(x, rep=True, up=False)
        c.send(t='up', code=x, time=c.tick())
        c.sync()
        self.assertFalse(c.logged('hand-recognised', wait=0.3), c.log())

    def test_three_taps_still_set_the_left_hand(self):
        c = self.core(apps={'autoHand': False})
        c.on()
        c.shift_taps()
        self.assertEqual(c.key(TAB).get('as'), RETURN)
        self.assertEqual(c.key(TILDE).get('as'), TAB)

    def test_counts_kept_from_session_to_session(self):
        kept = [5000, 40, 900, 300]
        c = self.core(odds=kept)
        c.on()
        c.type(left_keys(LINE))
        c.off()
        c.stop()
        with open(c.odds_path) as f:
            after = json.load(f)
        self.assertEqual(len(after), 4)
        self.assertGreaterEqual(after[0], kept[0])
        self.assertGreaterEqual(after[1], kept[1])
        self.assertGreaterEqual(after[2], kept[2])

    def test_unreadable_counts_start_over(self):
        c = self.core(odds=[1, 2])
        c.on()
        c.type(left_keys(LINE))
        c.off()
        with open(c.odds_path) as f:
            after = json.load(f)
        self.assertEqual(len(after), 4)
        self.assertGreaterEqual(after[0], 2020)


class AutoHandTiny(unittest.TestCase):
    """the same with the tiny model's decoder (it takes one hand's keys): NAIMER_TINY and NAIMER_TINY_MODEL"""

    @classmethod
    def setUpClass(cls):
        cls.tiny = (os.environ.get('NAIMER_TINY', ''), os.environ.get('NAIMER_TINY_MODEL', ''))
        if not (os.access(CORE, os.X_OK) and os.access(cls.tiny[0], os.X_OK) and os.path.isfile(cls.tiny[1])):
            raise unittest.SkipTest('needs naimer-core, NAIMER_TINY (linux/tiny/build.sh) and NAIMER_TINY_MODEL')
        cls.tmp = tempfile.mkdtemp(prefix='naimer-autohand-tiny-')
        cls.rt = os.path.join(cls.tmp, 'rt')
        os.makedirs(cls.rt)

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp, ignore_errors=True)

    def core(self, **kw):
        c = Core(self.rt, self.tmp, tiny=self.tiny, **kw)
        self.addCleanup(c.stop)
        return c

    def test_left_hand_recognised_by_itself(self):
        c = self.core()
        c.on()
        c.type(left_keys(LINE))
        self.assertTrue(c.logged('hand-recognised'), c.log())
        self.assertEqual(c.key(TAB).get('as'), RETURN)
        self.assertEqual(c.key(TILDE).get('as'), TAB)
        c.key(core_sim.MAC['j'][0])
        self.assertIsNone(c.key(TAB).get('as'))

    def test_three_taps_set_the_left_hand(self):
        c = self.core(apps={'autoHand': False})
        c.on()
        c.shift_taps()
        self.assertEqual(c.key(TAB).get('as'), RETURN)
        self.assertEqual(c.key(TILDE).get('as'), TAB)

    def test_not_with_all_26_keys(self):
        c = self.core(keys='26')
        c.on()
        c.type(left_keys(LINE))
        self.assertIsNone(c.key(TAB).get('as'))
        c.off()
        self.assertFalse(c.logged('hand-recognised', wait=0.3), c.log())


class SimLeftReturn(unittest.TestCase):
    """tools/core_sim.py ends a left-hand line with Tab (1.0.17), and with Return when the hand is recognised"""

    class Fake:
        def __init__(self):
            self.keys, self.shifts, self.screen, self.posts = [], [], '', 0
            self.p = self

        def send(self, **m):
            pass

        def idle(self, secs):
            pass

        def shift(self, code, down):
            self.shifts.append(code)

        def key(self, code, shift=False, char='', held=0.06):
            self.keys.append(code)
            return {'way': 'pass'}

        stdin = property(lambda self: self)

        def close(self):
            pass

        def wait(self, *a):
            pass

    def run_sim(self, hand, auto=False):
        import argparse
        f = self.Fake()
        a = argparse.Namespace(warm=0, pace=0, app='kitty', hand=hand, auto=auto, keys=10, shifts=False, retype=False,
                               show=False)
        core_sim.simulate(a, f, ['a casa'])
        return f

    def test_left_ends_with_tab(self):
        f = self.run_sim('left')
        self.assertEqual(f.keys[-1], TAB)
        self.assertEqual(f.shifts.count(LSHIFT), 6)

    def test_right_ends_with_return(self):
        self.assertEqual(self.run_sim('right').keys[-1], RETURN)

    def test_auto_no_taps_and_return(self):
        f = self.run_sim('left', auto=True)
        self.assertEqual(f.keys[-1], RETURN)
        self.assertEqual(f.shifts, [])


if __name__ == '__main__':
    unittest.main()
