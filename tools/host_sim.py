#!/usr/bin/env python3
"""Types sentences through the Linux front end itself (linux/naimer_linux.py's Keyboard: its key queue, the answers it
waits for, its uinput keyboard and its Wayland virtual keyboard) with naimer-core and its decoder, onto stand-ins for the
keyboard device, the uinput device and the compositor: nothing reaches the desktop. Then it replays what the two output
keyboards sent as a compositor may deliver it to the window in front, and checks what that window ends up with.

    tools/host_sim.py SENTENCES [--pace 0.045] [--hold 0.07] [--missing-space P] [--slip P] [--fix P] [--respace P]
                      [--seed N] [--late MS] [--second MODE] [--jitter MS] [--poll MS] [--core PATH]
                      [--tiny-server PATH] [--tiny-model FILE] [--show] [--json]

--pace     seconds between key presses; --hold how long each key stays down (keys overlap when it is longer)
--missing-space P   leaves out a space with probability P (the line typed is then the reference)
--slip P   types a letter with the home-row key next to its own
--fix P    types a wrong key, then Backspace, then the right one
--respace P  at a word's end types the space, Backspace and the space again
--late MS  each uinput key reaches the window up to MS later than the host wrote it (a compositor busy with a frame),
           in order among themselves; the virtual keyboard's requests are read in order as they come, and a
           wl_display.sync (VirtualKeyboard.roundtrip) answers only once all written before it was handled
--second MODE  the keyboard is two devices of the same name (one USB keyboard's 6-key report and its n-key one, as
           some gaming keyboards have) and some keys come on the second: 'space' (the space bar), 'rollover:N' (a key
           pressed while N others are held), 'random:P' (each key with probability P); a key's release comes on the
           device its press came on
--jitter MS  each key goes down up to MS early or late (at most 45% of --pace: the keys stay in order)
--poll MS  the keyboard reports at this interval (8 ms at 125 Hz, 1 ms at 1000 Hz): the keys that changed within one
           come together, on both devices

The model, the core and the decoder are the installed ones unless given; the support folder is a new empty one.
"""
import argparse
import collections
import json
import os
import random
import signal
import sys
import tempfile
import threading
import time
import unicodedata

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
INSTALL = os.path.expanduser('~/.local/share/naimer-keyboard')


def fold(s):
    return ''.join(c for c in unicodedata.normalize('NFD', s) if unicodedata.category(c) != 'Mn')


class Output:
    """what the host's two keyboards sent, in the order it sent it, with the time it did"""

    def __init__(self):
        self.sent = []
        self.lock = threading.Lock()

    def add(self, *what):
        with self.lock:
            self.sent.append((time.monotonic(),) + what)


def replay(sent, vk_keys, us_rev, late, rng):
    """the text a window would hold: each event applied as it arrives. uinput events arrive up to LATE seconds after
    they were written, in order; virtual keyboard requests as written; a sync ('sync') is answered after everything
    written before it (either keyboard) arrived, and what is written after it arrives after that"""
    from evdev import ecodes as E
    arrivals = []
    last = {'u': 0.0, 'v': 0.0}
    floor = 0.0
    for i, (t, src, *rest) in enumerate(sent):
        if src == 'sync':
            floor = max(floor, last['u'], last['v'])
            continue
        a = max(last[src], floor, t + (rng.uniform(0, late) if src == 'u' else 0.0))
        last[src] = a
        arrivals.append((a, i, src, rest))
    arrivals.sort()
    text, shift_u, vmods = [], set(), 0
    for _, _, src, rest in arrivals:
        if src == 'u':
            code, value = rest
            if code in (E.KEY_LEFTSHIFT, E.KEY_RIGHTSHIFT):
                (shift_u.add if value else shift_u.discard)(code)
                continue
            if value != 1:
                continue
            if code == E.KEY_BACKSPACE:
                text and text.pop()
            else:
                c = us_rev.get((code, bool(shift_u)))
                if c is not None:
                    text.append(c)
        elif rest[0] == 'mods':
            vmods = rest[1]
        else:
            _, code, state = rest
            if state != 1:
                continue
            syms = vk_keys[code]
            s = syms[min(vmods, len(syms) - 1)]
            if s == 'BackSpace':
                text and text.pop()
            else:
                text.append({'space': ' ', 'Return': '\n', 'Tab': '\t'}.get(s) or chr(int(s[1:], 16)))
    return ''.join(text)


def plan(lines, key_of, a, rng):
    """the key events of LINES (seconds from the start, evdev code, value) and each line as it was typed"""
    from evdev import ecodes as E
    home = {'a': E.KEY_A, 's': E.KEY_S, 'e': E.KEY_D, 't': E.KEY_F, 'g': E.KEY_G, 'y': E.KEY_H, 'n': E.KEY_J,
            'i': E.KEY_K, 'o': E.KEY_L, 'h': E.KEY_SEMICOLON}
    row = [E.KEY_A, E.KEY_S, E.KEY_D, E.KEY_F, E.KEY_G, E.KEY_H, E.KEY_J, E.KEY_K, E.KEY_L, E.KEY_SEMICOLON]
    own = {'?': (E.KEY_SLASH, True), ',': (E.KEY_COMMA, False), '.': (E.KEY_DOT, False), '!': (E.KEY_1, True)}
    evs, typed, t = [], [], 1.0

    def press(code, shift=False):
        nonlocal t
        # a hand is no metronome: each key a little early or late, never so much it comes before the one before it
        at = t + rng.uniform(-1, 1) * min(a.jitter / 1000, 0.45 * a.pace)
        if shift:
            evs.append((at - 0.03, E.KEY_LEFTSHIFT, 1))
            evs.append((at + a.hold + 0.01, E.KEY_LEFTSHIFT, 0))
        evs.append((at, code, 1))
        evs.append((at + a.hold, code, 0))
        t += a.pace

    for line in lines:
        got = []
        for i, c in enumerate(line):
            if c == ' ':
                if rng.random() < a.missing_space:
                    continue
                press(E.KEY_SPACE)
                if rng.random() < a.respace:
                    press(E.KEY_BACKSPACE)
                    press(E.KEY_SPACE)
                got.append(c)
                continue
            if c in key_of and (c.isalpha() or fold(c) != c):
                code, shift = home[key_of[c]], c.isupper()
            elif c in own:
                code, shift = own[c]
            else:
                continue
            if rng.random() < a.fix:
                press(rng.choice([k for k in row if k != code]))
                press(E.KEY_BACKSPACE)
            if code in row and rng.random() < a.slip:
                j = row.index(code) + rng.choice((-1, 1))
                code = row[min(max(j, 0), len(row) - 1)]
            press(code, shift)
            got.append(c)
        typed.append(''.join(got))
        t += 0.4
        press(E.KEY_ENTER)
        t += 0.6
    return sorted(evs), typed, t


def route(evs, mode, rng):
    """the device (0 or 1) each key event of EVS comes on, as MODE says (see --second)"""
    from evdev import ecodes as E
    if not mode:
        return [0] * len(evs)
    kind, _, arg = mode.partition(':')
    held, on, out = set(), {}, []
    for _, code, value in evs:
        if value == 1:
            if kind == 'space':
                on[code] = int(code == E.KEY_SPACE)
            elif kind == 'rollover':
                on[code] = int(len(held) >= int(arg))
            elif kind == 'random':
                on[code] = int(rng.random() < float(arg))
            else:
                raise SystemExit('--second: space, rollover:N or random:P')
            held.add(code)
        else:
            held.discard(code)
        out.append(on.get(code, 0))
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('sentences')
    ap.add_argument('--pace', type=float, default=0.045)
    ap.add_argument('--hold', type=float, default=0.07)
    ap.add_argument('--missing-space', type=float, default=0.0)
    ap.add_argument('--slip', type=float, default=0.0)
    ap.add_argument('--fix', type=float, default=0.0)
    ap.add_argument('--respace', type=float, default=0.0)
    ap.add_argument('--late', type=float, default=0.0, help='milliseconds')
    ap.add_argument('--seed', type=int, default=1)
    ap.add_argument('--second', default='')
    ap.add_argument('--jitter', type=float, default=0.0, help='milliseconds')
    ap.add_argument('--poll', type=float, default=0.0, help='milliseconds')
    ap.add_argument('--limit', type=int, default=0)
    ap.add_argument('--app', default='com.t3tools.T3Code')
    ap.add_argument('--core', default=os.path.join(INSTALL, 'rt', 'linux', 'naimer-core'))
    ap.add_argument('--tiny-server', default=os.path.join(INSTALL, 'rt', 'linux', 'naimer-tiny'))
    ap.add_argument('--tiny-model', default=os.path.join(INSTALL, 'tiny', 'naimer.bin'))
    ap.add_argument('--rt', default=os.path.join(INSTALL, 'rt'), help='where homerow.keymap is read from')
    ap.add_argument('--show', action='store_true')
    ap.add_argument('--json', action='store_true')
    a = ap.parse_args()
    lines = [x.strip() for x in open(a.sentences, encoding='utf-8') if x.strip() and not x.startswith('#')]
    lines = lines[:a.limit] if a.limit else lines

    # a support folder of its own, empty: nothing typed here is learned into the real one, nothing of it is read
    tmp = tempfile.mkdtemp(prefix='naimer-host-sim-')
    support = os.path.join(tmp, 'support')
    os.makedirs(support)
    with open(os.path.join(support, 'apps.json'), 'w') as f:
        json.dump({'screen': False, 'phone': False}, f)
    os.environ.update(NAIMER_SUPPORT=support, NAIMER_RT=os.path.abspath(a.rt), NAIMER_CORE=os.path.abspath(a.core),
                      NAIMER_STATE=os.path.join(tmp, 'state'), NAIMER_DECODER='tiny',
                      NAIMER_TINY_SERVER=os.path.abspath(a.tiny_server), NAIMER_TINY_MODEL=os.path.abspath(a.tiny_model),
                      NAIMER_DEVICE='sim keyboard', HOMEROW_LAYOUT='qwerty')
    os.environ.pop('HYPRLAND_INSTANCE_SIGNATURE', None)
    sys.path.insert(0, os.path.join(ROOT, 'linux'))
    import evdev
    from evdev import ecodes as E
    import naimer_linux as nl
    import vkbd

    out = Output()

    class Dev:
        name = 'sim keyboard'

        def __init__(self):
            self.pushed = 0
            self.fd, self.w = os.pipe()
            os.set_blocking(self.fd, False)
            self.q = collections.deque()
            self.lock = threading.Lock()

        def fileno(self):
            return self.fd

        def capabilities(self):
            return {E.EV_KEY: list(range(1, 200))}

        def grab(self):
            pass

        def ungrab(self):
            pass

        def push(self, code, value):
            t = time.monotonic()
            self.pushed += value == 1
            with self.lock:
                self.q.append(evdev.InputEvent(int(t), int(t % 1 * 1e6), E.EV_KEY, code, value))
            os.write(self.w, b'.')

        def read(self):
            try:
                os.read(self.fd, 1 << 16)
            except BlockingIOError:
                pass
            with self.lock:
                evs = list(self.q)
                self.q.clear()
            if not evs:
                raise BlockingIOError
            return iter(evs)

    devs = {'sim0': Dev(), 'sim1': Dev()} if a.second else {'sim0': Dev()}

    class UInput:
        def __init__(self, *_, **__):
            pass

        def write(self, _type, code, value):
            out.add('u', code, value)

        def syn(self):
            pass

        def close(self):
            pass

    class VK(vkbd.VirtualKeyboard):
        def __init__(self, chars):
            self._layout(chars)

        def _key(self, code, state):
            out.add('v', 'key', code, state)

        def _mods(self, shift):
            out.add('v', 'mods', vkbd.SHIFT if shift else 0)

        def roundtrip(self, registry=None):
            out.add('sync')

        def close(self):
            pass

    class Hypr:
        sock = None

        def active(self):
            return {'class': a.app, 'address': '0x51a', 'pid': None}

    nl.evdev.list_devices = lambda: list(devs)
    nl.evdev.InputDevice = devs.__getitem__
    nl.UInput = UInput
    vkbd.VirtualKeyboard = VK
    nl.Hypr = Hypr
    nl.Keyboard.notify = staticmethod(lambda _t: None)

    rng = random.Random(a.seed)
    evs, typed, end = plan(lines, nl.KEY_OF, a, rng)
    on = route(evs, a.second, rng)
    kb = nl.Keyboard()
    done = threading.Event()
    # the key presses the host took from its devices (Keyboard.key sees each once, whichever way it came)
    took = collections.Counter()
    key = nl.Keyboard.key

    def counted(self, ev, told=False):
        took[ev.value] += 1
        return key(self, ev, told)

    nl.Keyboard.key = counted

    def feed():
        # on once the model has loaded (SIGUSR1, once run() takes it), then the keys in real time
        while not hasattr(kb, 'sig'):
            time.sleep(0.01)
        os.kill(os.getpid(), signal.SIGUSR1)
        give_up = time.monotonic() + 120
        while not kb.on:
            if time.monotonic() > give_up:
                os.kill(os.getpid(), signal.SIGTERM)
                return
            time.sleep(0.05)
        time.sleep(1.0)
        t0 = time.monotonic()
        poll = a.poll / 1000
        for (at, code, value), d in zip(evs, on):
            if poll:
                # the keyboard reports at its polling interval: what changed within one comes at once, on both devices
                at = -(-at // poll) * poll
            time.sleep(max(0.0, t0 + at - time.monotonic()))
            devs['sim%d' % d].push(code, value)
        time.sleep(max(0.0, t0 + end + 1.0 - time.monotonic()))
        done.set()
        os.kill(os.getpid(), signal.SIGTERM)

    threading.Thread(target=feed, daemon=True).start()
    try:
        kb.run()
    except KeyboardInterrupt:
        pass
    finally:
        kb.close()
    if not done.is_set():
        raise SystemExit('the model did not load (see %s)' % os.path.join(tmp, 'state', 'core.log'))

    vk = VK(set(nl.KEY_OF))
    vk_keys = dict(vk.keys)
    us_rev = {v: k for k, v in nl.US.items()}
    sent = out.sent
    first_key = next((i for i, x in enumerate(sent) if x[1] != 'sync'), 0)
    sent = sent[first_key:]
    host = replay(sent, vk_keys, us_rev, 0.0, rng).split('\n')
    shown = replay(sent, vk_keys, us_rev, a.late / 1000, random.Random(a.seed)).split('\n')
    res = collections.Counter()
    for i, want in enumerate(typed):
        h = host[i] if i < len(host) else ''
        s = shown[i] if i < len(shown) else ''
        res['lines'] += 1
        res['spaces_typed'] += want.count(' ')
        res['spaces_host'] += h.count(' ')
        res['spaces_shown'] += s.count(' ')
        ww, hw = want.split(' '), h.split(' ')
        res['words'] += len(ww)
        res['words_host'] += sum(fold(x).lower() == fold(y).lower() for x, y in zip(ww, hw)) if len(ww) == len(hw) else 0
        res['lines_reordered'] += h != s
        if a.show and (h != s or fold(h).lower() != fold(want).lower()):
            print('  typed %s\n  host  %s' % (want, h) + ('\n  shown %s' % s if s != h else ''), flush=True)
    switches = sum(1 for x, y in zip(sent, sent[1:]) if x[1] == 'u' and y[1] == 'v')
    synced = sum(1 for x, y in zip(sent, sent[1:]) if x[1] == 'u' and y[1] == 'sync')
    res['uinput_then_vk'] = switches
    res['uinput_then_sync'] = synced
    res['uinput_keys'] = sum(1 for x in sent if x[1] == 'u' and x[3] == 1)
    res['presses'] = sum(d.pushed for d in devs.values())
    res['presses_second'] = devs['sim1'].pushed if a.second else 0
    res['presses_lost'] = res['presses'] - took[1]
    res['devices_read'] = len(kb.devs)
    print(json.dumps(dict(res, pace=a.pace, hold=a.hold, late_ms=a.late, second=a.second)) if a.json else
          ' '.join('%s=%s' % kv for kv in dict(res, pace=a.pace, late_ms=a.late, second=a.second).items()))


if __name__ == '__main__':
    main()
