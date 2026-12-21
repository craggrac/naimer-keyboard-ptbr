#!/usr/bin/env python3
"""linux/naimer_linux.py reading a keyboard that is several devices, as a USB keyboard with a 6-key report and an n-key
one is (two event devices of the same name, a key coming on either): every key reaches naimer-core, in the order it
was pressed, also when one device's keys were read while an answer was awaited, and when one of them is unplugged.

It runs the real Keyboard.run, key and ask_key on stand-ins for the devices and for naimer-core (each key answered a
little later, as the real one does): no keyboard is grabbed, nothing is typed, nothing of yours is read.

    linux/tests/keys_test.py [-v]
"""
import collections
import errno
import os
import signal
import sys
import threading
import time
import unittest

sys.dont_write_bytecode = True  # importing linux/ and decoder/ leaves no __pycache__ behind

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
os.environ.setdefault('NAIMER_RT', os.path.join(REPO, 'decoder'))
sys.path.insert(0, os.path.join(REPO, 'linux'))
import evdev  # noqa: E402
from evdev import ecodes as E  # noqa: E402
import naimer_linux as nl  # noqa: E402

ANSWER_AFTER = 0.02   # seconds naimer-core takes to answer a key


class Dev:
    """an event device: a pipe to wake select, the events waiting, read all at once as evdev does"""

    def __init__(self, name='kb'):
        self.name = name
        self.fd, self.w = os.pipe()
        os.set_blocking(self.fd, False)
        self.q = collections.deque()
        self.lock = threading.Lock()
        self.unplugged = False

    def fileno(self):
        return self.fd

    def push(self, t, code, value):
        with self.lock:
            self.q.append(evdev.InputEvent(int(t), round(t % 1 * 1e6), E.EV_KEY, code, value))
        os.write(self.w, b'.')

    def unplug(self):
        self.unplugged = True
        os.write(self.w, b'.')

    def read(self):
        if self.unplugged:
            raise OSError(errno.ENODEV, 'No such device')
        try:
            os.read(self.fd, 1 << 16)
        except BlockingIOError:
            pass
        with self.lock:
            evs, self.q = list(self.q), collections.deque()
        if not evs:
            raise BlockingIOError(errno.EAGAIN, 'Resource temporarily unavailable')
        return iter(evs)

    def close(self):
        os.close(self.fd)
        os.close(self.w)


class Core:
    """naimer-core: each key answered (swallowed) ANSWER_AFTER later; what it was told, in order"""

    def __init__(self, stop_after):
        self.fd, self.w = os.pipe()
        os.set_blocking(self.fd, False)
        self.told = []
        self.answers = []
        self.lock = threading.Lock()
        self.stop_after = stop_after

    def fileno(self):
        return self.fd

    def write(self, m):
        if m['t'] in ('key', 'up'):
            self.told.append((m['t'], m['code']))
        if m['t'] == 'key':
            def answer():
                with self.lock:
                    self.answers.append(dict(id=m['id'], way='swallow'))
                os.write(self.w, b'.')
            threading.Timer(ANSWER_AFTER, answer).start()
        if sum(t == 'up' for t, _ in self.told) == self.stop_after:
            raise KeyboardInterrupt

    def lines(self):
        try:
            os.read(self.fd, 1 << 16)
        except BlockingIOError:
            pass
        with self.lock:
            out, self.answers = self.answers, []
        return out

    def close(self):
        os.close(self.fd)
        os.close(self.w)


class Hypr:
    sock = None

    @staticmethod
    def active():
        return {}


def keyboard(devs, core):
    """a naimer_linux.Keyboard switched on, typing for the PC, with only what reading keys needs"""
    kb = object.__new__(nl.Keyboard)
    kb.__dict__.update(
        devs=list(devs), seen=set(), mice=[], core=core, listener=None, screen=None, hypr=Hypr(), on=True,
        guarded=False, guard_at=0.0, app=None, window='', pid=None, phone=None, route='pc', fence=None, caps=False,
        down=set(), vdown=set(), swallowed=set(), sent_down=set(), pending=collections.deque(), id=0,
        ralt_tap=0.0, ralt_taps=0, ralt_clean=False, ready=True, literal=False, keys26=False)
    return kb


class KeysTest(unittest.TestCase):
    def setUp(self):
        self.list_devices = nl.evdev.list_devices
        nl.evdev.list_devices = lambda: []
        self.handlers = {s: signal.getsignal(s) for s in (signal.SIGTERM, signal.SIGUSR1, signal.SIGUSR2)}
        self.closing = []

    def tearDown(self):
        nl.evdev.list_devices = self.list_devices
        signal.set_wakeup_fd(-1)
        for s, h in self.handlers.items():
            signal.signal(s, h)
        for x in self.closing:
            x.close()

    def run_keys(self, devs, core, later=()):
        """Keyboard.run until naimer-core was told the last release; LATER: (seconds, function) done meanwhile"""
        self.closing += list(devs) + [core]
        kb = keyboard(devs, core)
        timers = [threading.Timer(at, f) for at, f in later]
        # a key that never comes would leave run() waiting: SIGTERM ends it (its handler raises KeyboardInterrupt)
        timers.append(threading.Timer(3.0, os.kill, (os.getpid(), signal.SIGTERM)))
        for x in timers:
            x.start()
        start = time.monotonic()
        try:
            kb.run()
        except KeyboardInterrupt:
            pass
        finally:
            for x in timers:
                x.cancel()
        return kb, time.monotonic() - start

    def test_device_read_during_a_wait_is_still_read(self):
        # a letter on one device and the space on the other, both waiting as run() looks: the letter's answer is
        # awaited, the space read meanwhile; that device must still be read after, and its next space reach the core
        a, b = Dev(), Dev()
        t = time.monotonic()
        a.push(t, E.KEY_A, 1)
        b.push(t + 0.001, E.KEY_SPACE, 1)
        a.push(t + 0.002, E.KEY_A, 0)
        b.push(t + 0.003, E.KEY_SPACE, 0)

        def word():
            t = time.monotonic()
            a.push(t, E.KEY_S, 1)
            a.push(t + 0.01, E.KEY_S, 0)
            b.push(t + 0.02, E.KEY_SPACE, 1)
            b.push(t + 0.03, E.KEY_SPACE, 0)

        core = Core(stop_after=4)
        kb, took = self.run_keys([a, b], core, later=[(0.3, word)])
        A, S, SP = nl.MAC[E.KEY_A], nl.MAC[E.KEY_S], nl.MAC[E.KEY_SPACE]
        self.assertEqual([c for t, c in core.told if t == 'key'], [A, SP, S, SP])
        self.assertLess(took, 2.5)
        self.assertEqual(len(kb.devs), 2)

    def test_keys_of_two_devices_go_in_the_order_pressed(self):
        # read in one go, a device's keys before the other's: a space pressed between two letters stays between them
        a, b = Dev(), Dev()
        t = time.monotonic()
        a.push(t, E.KEY_A, 1)
        a.push(t + 0.005, E.KEY_A, 0)
        a.push(t + 0.020, E.KEY_S, 1)
        a.push(t + 0.025, E.KEY_S, 0)
        b.push(t + 0.010, E.KEY_SPACE, 1)
        b.push(t + 0.015, E.KEY_SPACE, 0)
        core = Core(stop_after=3)
        self.run_keys([b, a], core)
        A, S, SP = nl.MAC[E.KEY_A], nl.MAC[E.KEY_S], nl.MAC[E.KEY_SPACE]
        self.assertEqual(core.told, [('key', A), ('up', A), ('key', SP), ('up', SP), ('key', S), ('up', S)])

    def test_unplugged_device_is_left_and_the_other_still_types(self):
        a, b = Dev(), Dev()

        def later_keys():
            t = time.monotonic()
            a.push(t, E.KEY_A, 1)
            a.push(t + 0.01, E.KEY_A, 0)

        core = Core(stop_after=1)
        kb, took = self.run_keys([a, b], core, later=[(0.05, b.unplug), (0.3, later_keys)])
        self.assertEqual(core.told, [('key', nl.MAC[E.KEY_A]), ('up', nl.MAC[E.KEY_A])])
        self.assertEqual(kb.devs, [a])
        self.assertLess(took, 2.5)


if __name__ == '__main__':
    unittest.main()
