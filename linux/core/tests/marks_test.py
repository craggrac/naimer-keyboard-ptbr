#!/usr/bin/env python3
"""naimer-core with the ten keys keeps the marks typed with their own keys as typed: , . / ' and, with Shift, < > ? ".
The key ; stays the tenth home key (the column p ; / '): held a moment it types ; (with Shift at a word's start, :), and
with all 26 keys it is ; (Shift :) at once.

The marks , . / are the only keys off the home row both hands type with the ten keys, and they lie on the right half:
taken as evidence of one hand (autoHand), they made naimer-core read a line like "um, ok." as the right hand's alone and
type it again with each key's mirror ("jj, sd.", "oi?" as "lkZ"). They are neither evidence nor read again now.

It runs the built naimer-core (linux/core/build/naimer-core, or NAIMER_CORE) onto a screen of its own (tools/core_sim.py)
with a stand-in decoder behind the real homerow.server, as autohand_test.py does: it reads every key as a letter of its
column, never a mark, and takes one hand's keys. With NAIMER_TINY and NAIMER_TINY_MODEL (linux/tiny/build.sh and its
model), the same lines through the tiny model. Everything goes into a temporary folder; nothing of yours is read.

    linux/core/build.sh && linux/core/tests/marks_test.py [-v]
"""
import json
import os
import shutil
import sys
import tempfile
import time
import unittest

sys.dont_write_bytecode = True  # importing tools/ and decoder/ leaves no __pycache__ behind

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(os.path.dirname(HERE)))
sys.path.insert(0, os.path.join(REPO, 'tools'))
import core_sim  # noqa: E402  (its U.S. key codes, home keys and screen)
from homerow.keymap import KEY_OF  # noqa: E402  (core_sim puts decoder/ on the path)

CORE = os.environ.get('NAIMER_CORE') or os.path.join(REPO, 'linux', 'core', 'build', 'naimer-core')
RETURN, LSHIFT, BACKSPACE = 36, 56, 51
SHIFTED = set('<>?":ABCDEFGHIJKLMNOPQRSTUVWXYZ')
# counts of a while of typing with the ten keys (runs, tapped, keys, off the home row): an off-row key is rare there,
# so one weighs as much as one hand's evidence can
ODDS = [5000, 0, 40000, 40]
# words of the right half's columns alone, each with a mark typed with its own key
RIGHT = ['oi.', 'um, ok.', 'ok. mil, uni/lupi', 'oi?', 'hum.', 'mil/kilo', 'oi,', 'lupi.', 'ola> nu<', 'nulo/ ok?']

STUB = '''
import json, os

def takes_hands():
    return True

def decode(typed, fixed=None, hands=None):
    if hands:
        with open(os.environ['STUB_LOG'], 'a') as f:
            f.write(json.dumps(sorted({str(v) for v in hands.values()})) + '\\n')
    return typed
'''


def marks(s):
    """the characters other than letters and spaces, and where they are"""
    return [(i, c) for i, c in enumerate(s) if not (c.isalpha() or c == ' ')]


def stub_rt(tmp):
    """decoder/ as linux/install.sh --llama leaves it, with the stand-in in place of the language model"""
    rt = os.path.join(tmp, 'rt')
    src = os.path.join(REPO, 'decoder')
    shutil.copytree(os.path.join(src, 'homerow'), os.path.join(rt, 'homerow'),
                    ignore=shutil.ignore_patterns('sentence', '__pycache__'))
    shutil.copy(os.path.join(src, 'settings.env'), rt)
    os.makedirs(os.path.join(rt, 'lang', 'pt'))
    shutil.copy(os.path.join(src, 'lang', 'pt', 'settings.env'), os.path.join(rt, 'lang', 'pt'))
    with open(os.path.join(rt, 'homerow', 'decoders', 'sent.py'), 'w') as f:
        f.write(STUB)
    os.makedirs(os.path.join(rt, 'models', 'sent'))
    return rt


class Screen(core_sim.Core):
    """naimer-core with a support folder of its own, typed into key by key, its screen kept"""

    def __init__(self, tmp, rt=None, tiny=None, keys=None, odds=ODDS):
        self.dir = tempfile.mkdtemp(dir=tmp)
        support, state = os.path.join(self.dir, 'support'), os.path.join(self.dir, 'state')
        os.makedirs(support)
        os.makedirs(state)
        if keys is not None:
            with open(os.path.join(support, 'keys'), 'w') as f:
                f.write(keys + '\n')
        if odds is not None:
            with open(os.path.join(support, 'hand-odds'), 'w') as f:
                json.dump(odds, f)
        self.stub_log = os.path.join(self.dir, 'hands.jsonl')
        self.keys26 = keys == '26'
        env = {k: v for k, v in os.environ.items() if not k.startswith(('NAIMER_', 'HOMEROW_'))}
        env.update(NAIMER_SUPPORT=support, NAIMER_STATE=state, HOMEROW_LANG='pt', STUB_LOG=self.stub_log)
        if tiny:
            env.update(NAIMER_RT=self.dir, NAIMER_DECODER='tiny', NAIMER_TINY_SERVER=tiny[0], NAIMER_TINY_MODEL=tiny[1])
        else:
            env.update(NAIMER_RT=rt, NAIMER_PYTHON=sys.executable, NAIMER_DECODER='llama')
        super().__init__(CORE, env, 120)
        self.send(t='on')
        self.send(t='front', app='kitty', window='kitty-1', kind=None, terminal=False)
        self.idle(0.2)

    def press(self, code, shift=False, char='', held=0.02):
        """a key down, its answer done on the screen, and its release HELD seconds later, really (a hold is timed)"""
        if shift:
            self.shift(LSHIFT, True)
        self.id += 1
        self.send(t='key', id=self.id, code=code, mods=core_sim.SHIFT_BIT if shift else 0, rep=False,
                  time=time.monotonic())
        while True:
            m = self.read(10)
            if m is None:
                self.fail('no answer to a key in 10 s')
            if m.get('id') == self.id:
                break
            self.take(m)
        if m['way'] == 'pass':
            self.apply(0, char)
        elif m['way'] == 'edit':
            self.apply(m['d'], m['text'] + (char if m.get('then') else ''))
        self.idle(held)
        self.send(t='up', code=code, time=time.monotonic())
        if shift:
            self.shift(LSHIFT, False)
        return m

    def type(self, text, pace=0.03, hold=()):
        """each letter with its column's home key (all 26: its own key), the rest with its own key; the characters in
        HOLD held down a moment"""
        for c in text:
            if c == ' ':
                code, sh = core_sim.MAC[' ']
            elif self.keys26 and c.isalpha():
                code, sh = core_sim.MAC[core_sim.fold(c).lower()][0], c.isupper()
            elif c.isalpha():
                code, sh = core_sim.MAC[core_sim.HOME_KEY[KEY_OF[c]]][0], c.isupper()
            else:
                code, sh = core_sim.MAC[c]
            self.press(code, sh, c, held=0.4 if c in hold else 0.02)
            self.idle(pace)

    def line(self, text, **kw):
        """TEXT typed on a new line, as it stands once the readings came; then Return"""
        self.screen = ''
        self.type(text, **kw)
        self.idle(0.5)
        got = self.screen
        self.press(RETURN, char='\n')
        self.idle(0.1)
        return got

    def stop(self):
        super().stop()
        self.p.stdin.close()
        self.p.stdout.close()

    def logged(self):
        return ''.join(self.log_tail(100000))

    def decoder_got_hands(self):
        return os.path.exists(self.stub_log) and os.path.getsize(self.stub_log) > 0


class Marks(unittest.TestCase):
    """with the stand-in decoder: letters only, so every mark on the screen is one typed"""

    @classmethod
    def setUpClass(cls):
        if not os.access(CORE, os.X_OK):
            raise unittest.SkipTest('build naimer-core first: linux/core/build.sh (or set NAIMER_CORE)')
        cls.tmp = tempfile.mkdtemp(prefix='naimer-marks-')
        cls.rt = stub_rt(cls.tmp)

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp, ignore_errors=True)

    def core(self, **kw):
        c = Screen(self.tmp, rt=self.rt, **kw)
        self.addCleanup(c.stop)
        return c

    def assertMarks(self, c, text, **kw):
        got = c.line(text, **kw)
        self.assertEqual(len(got), len(text), '%r -> %r' % (text, got))
        self.assertEqual(marks(got), marks(text), '%r -> %r' % (text, got))
        for g, w in zip(got, text):
            if w.isalpha():
                self.assertTrue(g.isalpha() and g.isupper() == w.isupper(), '%r -> %r' % (text, got))
        return got

    def test_marks_are_no_hand(self):
        # the right half's words with their marks: read with both hands, the marks as typed
        c = self.core()
        for text in RIGHT:
            self.assertMarks(c, text)
        c.send(t='off')
        c.idle(0.3)
        self.assertNotIn('hand-recognised ', c.logged())
        self.assertFalse(c.decoder_got_hands(), 'the decoder was asked with one hand marked')

    def test_every_mark_and_shift(self):
        c = self.core()
        for text in ['ok, sim. e/ou d\'olho', 'Oi? <oi> "oi"', 'oi,oi.oi/oi\'oi', 'oi?oi>oi<oi"oi', ',./\'<>?"',
                     'oi... sim?? nao,, e//ou', "'oi' /home <x> ,nada .ponto ?quem \"aspas\"", 'Tudo bem? Sim.']:
            self.assertMarks(c, text)

    def test_mark_at_a_line_start_and_after_backspace(self):
        c = self.core()
        self.assertEqual(c.line('/'), '/')
        self.assertEqual(c.line('?'), '?')
        c.screen = ''
        c.type('oi,')
        c.press(BACKSPACE)
        c.type('.')
        c.idle(0.4)
        self.assertEqual(len(c.screen), 3, c.screen)
        self.assertEqual(c.screen[-1], '.')
        c.press(RETURN, char='\n')

    def test_one_hand_still_recognised(self):
        # with the right hand alone, the keys off the home row are its letters and its mirror's: still recognised
        c = self.core()
        for ch in 'a casa dela fica perto da praia e eu vou todo dia ver o mar':
            c.press(core_sim.MAC[core_sim.one_hand(ch, 'right')][0])
        c.idle(0.4)
        c.send(t='off')
        c.idle(0.3)
        self.assertIn('hand-recognised ', c.logged())
        self.assertTrue(c.decoder_got_hands())

    def test_semicolon_held(self):
        # ; is the tenth home key: tapped, its column's letter; held a moment, ; itself (Shift at a word's start: :)
        c = self.core()
        tapped = c.line('oi;')
        self.assertTrue(tapped[-1].isalpha(), tapped)
        for text in ['oi; sim', ';', 'a;b', 'ok;', '; ok', 'bem; mal; e', ': oi']:
            self.assertMarks(c, text, hold=';:')


class MarksTiny(unittest.TestCase):
    """the same lines through the tiny model's decoder: NAIMER_TINY and NAIMER_TINY_MODEL"""

    @classmethod
    def setUpClass(cls):
        cls.tiny = (os.environ.get('NAIMER_TINY', ''), os.environ.get('NAIMER_TINY_MODEL', ''))
        if not (os.access(CORE, os.X_OK) and os.access(cls.tiny[0], os.X_OK) and os.path.isfile(cls.tiny[1])):
            raise unittest.SkipTest('needs naimer-core, NAIMER_TINY (linux/tiny/build.sh) and NAIMER_TINY_MODEL')
        cls.tmp = tempfile.mkdtemp(prefix='naimer-marks-tiny-')

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp, ignore_errors=True)

    def core(self, **kw):
        c = Screen(self.tmp, tiny=self.tiny, **kw)
        self.addCleanup(c.stop)
        return c

    def typed_marks_kept(self, c, text, **kw):
        # the model may read a mark of its own from a column (not in letters only), never lose or move one typed
        got = c.line(text, **kw)
        self.assertEqual(len(got), len(text), '%r -> %r' % (text, got))
        for i, ch in marks(text):
            self.assertEqual(got[i], ch, '%r -> %r' % (text, got))
        return got

    def test_marks_typed(self):
        c = self.core()
        for text in RIGHT + ['olá, você está bem?', 'a caixa d\'água', 'Ele disse "oi" e saiu.', 'e/ou', '<oi>',
                             'oi,oi.oi/oi\'oi', '/home/ela']:
            self.typed_marks_kept(c, text)
        c.send(t='off')
        c.idle(0.3)
        self.assertNotIn('hand-recognised ', c.logged())

    def test_semicolon_held(self):
        c = self.core()
        for text in ['bem; mal', ';', 'ok;', 'tudo bem; e você']:
            self.typed_marks_kept(c, text, hold=';')

    def test_all_26_keys(self):
        # every key its own: ; and : too, at once (the stand-in reads no 26 keys: only here)
        c = self.core(keys='26')
        for text in ['isso: ok; sim', 'Atenção: amanhã;', '"oi" <x> ;:', 'casa, ok. e/ou d\'água?', 'Oi? Sim.']:
            self.typed_marks_kept(c, text)


if __name__ == '__main__':
    unittest.main()
