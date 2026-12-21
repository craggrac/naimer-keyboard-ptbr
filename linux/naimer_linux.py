# Naimer Keyboard for Linux: what KeyTap and the window watchers are in the Mac app (app/).
# It grabs the keyboards through evdev and hands every key to naimer-core (linux/core: the Mac app's own typist, decoder
# client, both-Shift gestures and holds), which answers each key (let it through, drop it, or change the text before the
# cursor) and sends the changes that come later. They are typed through a Wayland virtual keyboard, accents included.
# It also tells naimer-core the window in front (Hyprland), clicks, a password asked for in a terminal, and the text
# around the field (screen.py). Double-tap the right Alt key to switch it on or off, tap it a third time to change between
# ten keys and all 26; SIGUSR1 switches it on, SIGUSR2 off.
# While off every key passes through unchanged. The iPhone keyboard (ios/) types through the same naimer-core over
# Tailscale (phone.py): while the phone types, naimer-core's place is the phone and its answers go there.
import collections
import fcntl
import glob
import json
import os
import selectors
import signal
import socket
import struct
import subprocess
import sys
import termios
import time
import unicodedata

import evdev
from evdev import UInput, ecodes as E

ROOT = os.path.dirname(os.path.abspath(__file__))
RT = os.path.expanduser(os.environ.get('NAIMER_RT') or '~/.local/share/naimer-keyboard/rt')
sys.path.insert(0, RT)
os.environ.setdefault('HOMEROW_LAYOUT', 'qwerty')
from homerow.keymap import KEY_OF  # noqa: E402
sys.path.insert(0, ROOT)
import phone  # noqa: E402
import vkbd  # noqa: E402

SUPPORT = os.path.expanduser(os.environ.get('NAIMER_SUPPORT') or '~/.local/share/naimer-keyboard/support')
CORE = os.environ.get('NAIMER_CORE') or os.path.join(ROOT, 'naimer-core')
DOUBLE_TAP = 0.4
DEBUG = os.environ.get('NAIMER_DEBUG', '') not in ('', '0')
KEY_WAIT = 3.0
EVIOCSCLOCKID = 0x400445a0
GUARD_EVERY = 0.3
TERMINALS = {'kitty', 'foot', 'footclient', 'alacritty', 'org.wezfurlong.wezterm', 'com.mitchellh.ghostty', 'ghostty',
             'konsole', 'org.kde.konsole', 'gnome-terminal-server', 'org.gnome.terminal', 'org.gnome.ptyxis', 'xterm',
             'tilix', 'com.raggesilver.blackbox', 'wezterm', 'st', 'urxvt'}
# where you write to a coding agent, as a terminal is: the decoder reads these lines as prompts
ASSISTANTS = {'com.t3tools.T3Code', 'claude-desktop', 'com.anthropic.Claude', 'chatgpt', 'opencode'}

# evdev key codes and the Mac's (what naimer-core reads), U.S. layout
MAC = {E.KEY_A: 0, E.KEY_S: 1, E.KEY_D: 2, E.KEY_F: 3, E.KEY_H: 4, E.KEY_G: 5, E.KEY_Z: 6, E.KEY_X: 7, E.KEY_C: 8,
       E.KEY_V: 9, E.KEY_B: 11, E.KEY_Q: 12, E.KEY_W: 13, E.KEY_E: 14, E.KEY_R: 15, E.KEY_Y: 16, E.KEY_T: 17,
       E.KEY_1: 18, E.KEY_2: 19, E.KEY_3: 20, E.KEY_4: 21, E.KEY_6: 22, E.KEY_5: 23, E.KEY_EQUAL: 24, E.KEY_9: 25,
       E.KEY_7: 26, E.KEY_MINUS: 27, E.KEY_8: 28, E.KEY_0: 29, E.KEY_RIGHTBRACE: 30, E.KEY_O: 31, E.KEY_U: 32,
       E.KEY_LEFTBRACE: 33, E.KEY_I: 34, E.KEY_P: 35, E.KEY_ENTER: 36, E.KEY_L: 37, E.KEY_J: 38, E.KEY_APOSTROPHE: 39,
       E.KEY_K: 40, E.KEY_SEMICOLON: 41, E.KEY_BACKSLASH: 42, E.KEY_COMMA: 43, E.KEY_SLASH: 44, E.KEY_N: 45,
       E.KEY_M: 46, E.KEY_DOT: 47, E.KEY_TAB: 48, E.KEY_SPACE: 49, E.KEY_GRAVE: 50, E.KEY_BACKSPACE: 51,
       E.KEY_ESC: 53, E.KEY_KPENTER: 76, E.KEY_DELETE: 117, E.KEY_HOME: 115, E.KEY_END: 119, E.KEY_PAGEUP: 116,
       E.KEY_PAGEDOWN: 121, E.KEY_LEFT: 123, E.KEY_RIGHT: 124, E.KEY_DOWN: 125, E.KEY_UP: 126}
EV_OF = {v: k for k, v in MAC.items()}
# keys that can move the cursor or change the text other than by typing: the text around the cursor is read again after
# them (and after any key with Ctrl or Alt), so the decoder goes on from what the field really holds
MOVES = {E.KEY_DELETE, E.KEY_HOME, E.KEY_END, E.KEY_PAGEUP, E.KEY_PAGEDOWN, E.KEY_LEFT, E.KEY_RIGHT, E.KEY_DOWN, E.KEY_UP}
SHIFTS = {E.KEY_LEFTSHIFT: 56, E.KEY_RIGHTSHIFT: 60}
# naimer-core's Modifiers bits
M_SHIFT, M_CONTROL, M_OPTION, M_COMMAND, M_CAPS = 1, 2, 4, 8, 16
MODS = {E.KEY_LEFTCTRL: M_CONTROL, E.KEY_RIGHTCTRL: M_CONTROL, E.KEY_LEFTALT: M_OPTION, E.KEY_LEFTMETA: M_COMMAND,
        E.KEY_RIGHTMETA: M_COMMAND}

# the U.S. layout, for typing through uinput when there is no Wayland virtual keyboard: character -> (key code, shift)
US = {}
for _row, _shifted, _codes in (
        ("`1234567890-=", "~!@#$%^&*()_+", [E.KEY_GRAVE] + [getattr(E, 'KEY_%d' % d) for d in (1, 2, 3, 4, 5, 6, 7, 8, 9, 0)] + [E.KEY_MINUS, E.KEY_EQUAL]),
        ("qwertyuiop[]\\", "QWERTYUIOP{}|", [E.KEY_Q, E.KEY_W, E.KEY_E, E.KEY_R, E.KEY_T, E.KEY_Y, E.KEY_U, E.KEY_I, E.KEY_O, E.KEY_P, E.KEY_LEFTBRACE, E.KEY_RIGHTBRACE, E.KEY_BACKSLASH]),
        ("asdfghjkl;'", "ASDFGHJKL:\"", [E.KEY_A, E.KEY_S, E.KEY_D, E.KEY_F, E.KEY_G, E.KEY_H, E.KEY_J, E.KEY_K, E.KEY_L, E.KEY_SEMICOLON, E.KEY_APOSTROPHE]),
        ("zxcvbnm,./", "ZXCVBNM<>?", [E.KEY_Z, E.KEY_X, E.KEY_C, E.KEY_V, E.KEY_B, E.KEY_N, E.KEY_M, E.KEY_COMMA, E.KEY_DOT, E.KEY_SLASH])):
    for _c, _s, _k in zip(_row, _shifted, _codes):
        US[_c] = (_k, False)
        US[_s] = (_k, True)
US[' '] = (E.KEY_SPACE, False)
US['\n'] = (E.KEY_ENTER, False)
US['\t'] = (E.KEY_TAB, False)


def fold(c):
    return unicodedata.normalize('NFD', c)[:1]


def log(*a):
    print(time.strftime('%H:%M:%S'), *a, file=sys.stderr, flush=True)


class Lines:
    """a child process spoken to one JSON object a line"""

    def __init__(self, cmd, env=None, cwd=None, err=None):
        self.p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=err, env=env, cwd=cwd,
                                  start_new_session=True)
        os.set_blocking(self.p.stdout.fileno(), False)
        self.buf = b''

    def fileno(self):
        return self.p.stdout.fileno()

    def write(self, obj):
        self.p.stdin.write((json.dumps(obj) + '\n').encode())
        self.p.stdin.flush()

    def lines(self):
        try:
            chunk = os.read(self.fileno(), 1 << 16)
        except BlockingIOError:
            return []
        if not chunk:
            raise EOFError('stopped (exit %s)' % self.p.poll())
        self.buf += chunk
        *done, self.buf = self.buf.split(b'\n')
        out = []
        for x in done:
            try:
                out.append(json.loads(x))
            except ValueError:
                pass
        return out

    def stop(self):
        try:
            self.p.stdin.close()
        except OSError:
            pass
        try:
            self.p.wait(3)
        except subprocess.TimeoutExpired:
            self.p.terminate()


class Screen(Lines):
    """screen.py, the reader of the text around the field (AT-SPI), under the system Python that has PyGObject"""

    def __init__(self):
        super().__init__(['/usr/bin/python3', os.path.join(ROOT, 'screen.py')], err=subprocess.DEVNULL)
        self.waiting = None

    def ask(self, pid):
        if self.waiting is not None and time.monotonic() - self.waiting < 1:
            return False
        self.waiting = time.monotonic()
        self.p.stdin.write(('read %s\n' % (pid or '')).encode())
        self.p.stdin.flush()
        return True

    def lines(self):
        out = [r for r in super().lines() if not r.get('ready')]
        if out:
            self.waiting = None
        return out


def app_settings():
    try:
        with open(os.path.join(SUPPORT, 'apps.json'), encoding='utf-8') as f:
            s = json.load(f)
        return s if isinstance(s, dict) else {}
    except (OSError, ValueError):
        return {}


def password_wait(root):
    """a terminal under process ROOT asks for a password: one of its ttys reads lines with echo off, as sudo and ssh do
    (the Mac app's PasswordTTY.waits)"""
    if not root:
        return False
    seen, todo, ttys = set(), [root], set()
    while todo:
        p = todo.pop()
        if p in seen:
            continue
        seen.add(p)
        for f in glob.glob('/proc/%d/task/*/children' % p):
            try:
                todo += [int(x) for x in open(f).read().split()]
            except (OSError, ValueError):
                pass
        try:
            t = os.readlink('/proc/%d/fd/0' % p)
        except OSError:
            continue
        if t.startswith('/dev/pts/'):
            ttys.add(t)
    for t in ttys:
        try:
            fd = os.open(t, os.O_RDONLY | os.O_NOCTTY | os.O_NONBLOCK)
        except OSError:
            continue
        try:
            lflag = termios.tcgetattr(fd)[3]
        except termios.error:
            continue
        finally:
            os.close(fd)
        if lflag & termios.ICANON and not lflag & termios.ECHO:
            return True
    return False


class Hypr:
    """the window in front, from Hyprland's event socket (none elsewhere: then every line has the same place)"""

    def __init__(self):
        self.sock = None
        self.sig = None
        self.buf = b''
        base = os.path.join(os.environ.get('XDG_RUNTIME_DIR') or '/run/user/%d' % os.getuid(), 'hypr')
        sig = os.environ.get('HYPRLAND_INSTANCE_SIGNATURE')
        if sig is None:
            # a systemd service may not have the session's environment: the newest Hyprland of this user
            socks = [os.path.join(base, d, '.socket2.sock') for d in os.listdir(base)] if os.path.isdir(base) else []
            socks = sorted((p for p in socks if os.path.exists(p)), key=os.path.getmtime)
            path = socks[-1] if socks else None
        else:
            path = os.path.join(base, sig, '.socket2.sock') if sig else None
        if not path:
            return
        self.sig = os.path.basename(os.path.dirname(path))
        try:
            s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
            s.connect(path)
            s.setblocking(False)
            self.sock = s
        except OSError as e:
            log('no Hyprland events:', e)

    def active(self):
        try:
            env = dict(os.environ, HYPRLAND_INSTANCE_SIGNATURE=self.sig) if self.sig else None
            w = json.loads(subprocess.run(['hyprctl', 'activewindow', '-j'], capture_output=True, timeout=1, env=env).stdout or b'{}')
            return w if isinstance(w, dict) else {}
        except (OSError, ValueError, subprocess.SubprocessError):
            return {}

    def events(self):
        try:
            chunk = self.sock.recv(1 << 16)
        except BlockingIOError:
            return []
        if not chunk:
            self.sock = None
            return []
        self.buf += chunk
        *done, self.buf = self.buf.split(b'\n')
        return [x.decode('utf-8', 'replace').partition('>>')[::2] for x in done]


class Keyboard:
    def __init__(self):
        self.devs = [d for d in map(evdev.InputDevice, evdev.list_devices()) if self.wanted(d)]
        if not self.devs:
            raise SystemExit('no keyboard found under /dev/input (is this user in the input group?)')
        self.seen = set(evdev.list_devices())
        self.mice = [] if os.environ.get('NAIMER_DEVICE') else [
            d for d in map(evdev.InputDevice, evdev.list_devices())
            if d not in self.devs and E.BTN_LEFT in d.capabilities().get(E.EV_KEY, [])]
        keys = set()
        for d in self.devs:
            keys |= set(d.capabilities().get(E.EV_KEY, []))
        self.out = UInput({E.EV_KEY: sorted(keys | {k for k, _ in US.values()})}, name='naimer-keyboard')
        for d in self.devs:
            self.take_device(d)
        log('keyboards:', ', '.join(d.name for d in self.devs))
        env = dict(os.environ, NAIMER_SUPPORT=SUPPORT, NAIMER_RT=RT, PYTHONUNBUFFERED='1')
        if os.path.isdir(os.path.join(RT, 'cuda')):
            env.setdefault('CUDA_HOME', os.path.join(RT, 'cuda'))
        os.makedirs(SUPPORT, mode=0o700, exist_ok=True)
        self.core = Lines([CORE], env=env, cwd=RT)
        self.ready = False
        self.literal = False     # no decoder reads: every key goes through as typed
        self.vk_dirty = False
        try:
            self.vk = vkbd.VirtualKeyboard(set(KEY_OF))
            log('typing through a Wayland virtual keyboard')
        except OSError as e:
            self.vk = None
            log('no Wayland virtual keyboard (%s): typing through uinput, without accents' % e)
        self.hypr = Hypr()
        self.settings = app_settings()
        self.screen = None
        if self.settings.get('screen', True) is not False and os.path.exists('/usr/bin/python3'):
            try:
                self.screen = Screen()
            except OSError as e:
                log('no screen reading:', e)
        self.on = False
        self.want_on = False
        self.down = set()        # keys held on the real keyboards
        self.vdown = set()       # keys held on the uinput keyboard
        self.swallowed = set()   # keys naimer-core took: their release goes nowhere
        self.ralt_tap = 0.0
        self.ralt_taps = 0
        self.ralt_clean = False
        # the PC types with other keys than the ten (26, or one hand for good): the phone's ten keys wait meanwhile
        try:
            self.keys26 = open(os.path.join(SUPPORT, 'keys'), encoding='utf-8').read().strip() in ('26', 'left', 'right')
        except OSError:
            self.keys26 = False
        self.caps = False
        self.window = ''
        self.app = None
        self.pid = None
        self.guarded = False
        self.guard_at = 0.0
        self.screen_for = None
        self.seen_apps = {}
        self.id = 0
        # key events read while waiting for naimer-core's answer to a key, handled after it (releases told at once)
        self.pending = collections.deque()
        self.sent_down = set()   # keys naimer-core was told went down, and not yet that they went up
        # the iPhone keyboard: whom naimer-core types for ('pc' or 'phone'), and the ping that marks the switch (the
        # changes naimer-core sends before its answer still belong to the place before)
        self.route = 'pc'
        self.fence = None
        self.phone = None
        self.phone_ids = {}      # naimer-core's id of a phone key -> the phone's own id
        self.listener = None
        if self.settings.get('phone', True) is not False:
            try:
                self.listener = phone.Listener()
                log('iPhone keyboard: listening on', self.listener.where)
            except OSError as e:
                log('no iPhone keyboard:', e)

    @staticmethod
    def take_device(d):
        # its events stamped with the monotonic clock, naimer-core's: how long a key was held is the keyboard's own time
        try:
            fcntl.ioctl(d.fd, EVIOCSCLOCKID, struct.pack('i', time.CLOCK_MONOTONIC))
        except OSError:
            pass
        d.grab()

    @staticmethod
    def wanted(d):
        keys = d.capabilities().get(E.EV_KEY, [])
        only = os.environ.get('NAIMER_DEVICE')
        if only:
            return d.name == only
        return (d.name != 'naimer-keyboard' and 'virtual' not in d.name.lower() and 'ydotool' not in d.name.lower()
                and E.KEY_A in keys and E.KEY_SPACE in keys and E.EV_REL not in d.capabilities())

    # ---- output
    def emit(self, code, value):
        if self.vk_dirty:
            # what the virtual keyboard typed is handled before any key of the uinput keyboard comes after it
            self.vk_dirty = False
            self.vk.roundtrip()
        self.out.write(E.EV_KEY, code, value)
        self.out.syn()
        (self.vdown.add if value else self.vdown.discard)(code)

    def tap(self, code, shift=False):
        vs = E.KEY_LEFTSHIFT in self.vdown or E.KEY_RIGHTSHIFT in self.vdown
        if shift != vs:
            if shift:
                self.emit(E.KEY_LEFTSHIFT, 1)
            else:
                for s in SHIFTS:
                    if s in self.vdown:
                        self.emit(s, 0)
        self.emit(code, 1)
        self.emit(code, 0)
        if shift:
            self.emit(E.KEY_LEFTSHIFT, 0)

    def change(self, d, text):
        """Backspace d times, then type text"""
        if not d and not text:
            return
        if self.vk is not None:
            try:
                # Shift held on the uinput keyboard would capitalize the virtual keyboard's letters
                for s in SHIFTS:
                    if s in self.vdown:
                        self.emit(s, 0)
                self.vk.type(text, backspaces=d)
                self.vk_dirty = True
                return
            except OSError as e:
                log('the virtual keyboard failed (%s): typing through uinput, without accents' % e)
                self.vk = None
        for _ in range(d):
            self.tap(E.KEY_BACKSPACE)
        for c in text:
            k = US.get(c) or US.get(fold(c)) or US.get({'\u2019': "'", '\u2018': "'", '\u201c': '"', '\u201d': '"'}.get(c, '?'))
            self.tap(*k)

    def through(self, ev):
        # a key let through: the real Shift keys held go with it
        if ev.value == 1:
            for s in SHIFTS:
                if s in self.down and s not in self.vdown:
                    self.emit(s, 1)
        if ev.value == 0 and ev.code not in self.vdown:
            return
        self.emit(ev.code, ev.value)

    # ---- naimer-core
    def mods(self):
        m = 0
        if E.KEY_LEFTSHIFT in self.down or E.KEY_RIGHTSHIFT in self.down:
            m |= M_SHIFT
        for k, bit in MODS.items():
            if k in self.down:
                m |= bit
        if self.caps:
            m |= M_CAPS
        return m

    def take(self, m):
        if DEBUG:
            log('core', json.dumps(m, ensure_ascii=False)[:200])
        i = m.get('id')
        if i is not None and i in self.phone_ids:
            pid = self.phone_ids.pop(i)
            if self.phone is not None:
                self.phone.write(dict(m, id=pid))
        elif i is not None and i == self.fence:
            self.fence = None
        elif 'post' in m:
            # naimer-core sends changes only while on (the last one as it switches off)
            d, t = m['post']
            to = self.route if self.fence is None else ('pc' if self.route == 'phone' else 'phone')
            if to == 'phone':
                if self.phone is not None:
                    self.phone.write(m)
            else:
                self.change(d, t)
        elif 'ready' in m:
            self.ready = bool(m['ready'])
            self.literal = not self.ready
            self.tell_phone()
            if not self.ready:
                # no decoder can read (none installed for this language or layout, or it did not load, or kept failing):
                # the keyboard stays off and every key goes through as typed until the service starts again
                self.want_on = False
                if self.on:
                    self.switch(False)
                log('no decoder reads the keys (see ~/.local/state/naimer-keyboard/core.log): every key goes through as typed')
                self.notify('Naimer Keyboard: sem modelo, as teclas saem como digitadas')
                return
            log('model loaded')
            if self.want_on:
                self.want_on = False
                self.switch(True)
        elif 'keys' in m:
            # naimer-core changed between ten keys and 26 and switched on (its decoder loads again for the other keys)
            self.keys26 = m['keys'] == 26
            self.on = True
            self.tell_front()
            self.tell_phone()
            log('keys:', m['keys'])
            self.notify('26 teclas' if self.keys26 else '10 teclas')
        elif m.get('off'):
            # naimer-core switched itself off (the left Alt key tapped twice while the left hand types alone)
            self.on = False
            log('off')
            self.notify('Naimer Keyboard off')

    def pc(self, msg):
        """a message about the PC's own place, told only while naimer-core types for the PC"""
        if self.route == 'pc':
            self.core.write(msg)

    # ---- the iPhone keyboard
    def mark(self):
        self.id += 1
        self.fence = self.id
        self.core.write(dict(t='ping', id=self.id))

    def to_phone(self):
        if self.route == 'phone':
            return
        self.route = 'phone'
        self.core.write(dict(t='front', app='iphone', window='iphone', kind=None, terminal=False))
        if self.guarded:
            self.core.write(dict(t='guard', on=False))
        if not self.on:
            self.core.write(dict(t='on'))
        self.mark()

    def to_pc(self):
        if self.route == 'pc':
            return
        self.route = 'pc'
        self.tell_front()
        if not self.on:
            self.core.write(dict(t='off'))
        if self.guarded:
            self.core.write(dict(t='guard', on=True))
        self.mark()

    def tell_phone(self):
        """the phone types with ten keys: while this PC types with all 26 its keys would read as their own letters"""
        if self.phone is not None:
            self.phone.write(dict(ready=self.ready and not self.keys26, keys=26 if self.keys26 else 10))

    def phone_came(self, p, sel):
        if self.phone is not None:
            self.phone_gone(sel)
        self.phone = p
        sel.register(p, selectors.EVENT_READ, 'phone')
        self.saw('iphone', p.name)
        log('iPhone keyboard connected:', p.name)

    def phone_gone(self, sel):
        p, self.phone = self.phone, None
        if p is None:
            return
        try:
            sel.unregister(p)
        except (KeyError, ValueError):
            pass
        p.close()
        self.to_pc()
        log('iPhone keyboard disconnected')

    def phone_msg(self, m):
        t = m.get('t')
        p = self.phone
        if t == 'ping':
            p.write(dict(pong=m.get('id')))
            return
        if t == 'hello':
            self.tell_phone()
            return
        if not self.ready or self.keys26:
            if t == 'key':
                p.write(dict(id=m.get('id'), way='pass'))
            return
        try:
            if t == 'key':
                self.to_phone()
                self.id += 1
                self.phone_ids[self.id] = m.get('id')
                self.core.write(dict(t='key', id=self.id, code=int(m['code']), mods=int(m.get('mods') or 0),
                                     rep=bool(m.get('rep')),
                                     time=p.time(m.get('time'))))
            elif t == 'up':
                self.core.write(dict(t='up', code=int(m['code']), time=p.time(m.get('time'))))
            elif t == 'shift':
                self.to_phone()
                self.core.write(dict(t='shift', code=int(m['code']), down=bool(m.get('down')), time=p.time(m.get('time'))))
            elif t == 'above':
                self.to_phone()
                self.core.write(dict(t='above', text='', before=str(m.get('before') or ''), after=str(m.get('after') or '')))
            elif t == 'break':
                if self.route == 'phone':
                    self.core.write(dict(t='break', why=str(m.get('why') or 'mouse')))
        except (KeyError, TypeError, ValueError):
            if t == 'key':
                p.write(dict(id=m.get('id'), way='pass'))

    def ask_key(self, code, rep, at):
        """naimer-core's answer to a key going down; the changes it sends meanwhile are typed first. The keys pressed and
        released meanwhile wait their turn, but each release is told at once: the hold timer must see it"""
        self.id += 1
        self.core.write(dict(t='key', id=self.id, code=code, mods=self.mods(), rep=rep, time=at))
        self.sent_down.add(code)
        end = time.monotonic() + KEY_WAIT
        sel = selectors.DefaultSelector()
        sel.register(self.core, selectors.EVENT_READ, None)
        for d in self.devs:
            sel.register(d, selectors.EVENT_READ, d)
        try:
            while time.monotonic() < end:
                for m in self.core.lines():
                    if m.get('id') == self.id:
                        return m
                    self.take(m)
                if any(k.data is not None for k, _ in sel.select(max(0.0, end - time.monotonic()))):
                    for ev in self.read_keys(sel):
                        told = ev.value == 0 and MAC.get(ev.code) in self.sent_down
                        if told:
                            self.sent_down.discard(MAC[ev.code])
                            self.core.write(dict(t='up', code=MAC[ev.code], time=ev.timestamp()))
                        self.pending.append((ev, told))
        finally:
            sel.close()
        log('naimer-core did not answer a key: letting it through')
        return dict(way='pass')

    def read_keys(self, sel=None):
        """the key events waiting on every keyboard, in the order they happened. One keyboard may be several devices
        (a USB keyboard's 6-key report and its n-key one), read one by one: their events interleave by time. A device
        with nothing waiting (its events read already, while an answer was awaited) is still there; one that fails
        otherwise was unplugged, and is left (and taken out of SEL; run() takes it out of its own)"""
        evs = []
        for d in list(self.devs):
            try:
                evs += [ev for ev in d.read() if ev.type == E.EV_KEY]
            except BlockingIOError:
                continue
            except OSError:
                self.devs.remove(d)
                if sel is not None:
                    sel.unregister(d)
        # stable: each device's own order stays as it is
        evs.sort(key=lambda ev: (ev.sec, ev.usec))
        return evs

    # ---- switching
    def switch(self, on):
        if on == self.on:
            return
        if on and self.literal:
            self.notify('Naimer Keyboard: sem modelo, as teclas saem como digitadas')
            return
        if on and not self.ready:
            self.want_on = True
            log('switching on once the model has loaded')
            return
        self.pc(dict(t='on' if on else 'off'))
        self.on = on
        if on:
            self.tell_front()
        log('on' if on else 'off')
        self.notify('Naimer Keyboard ' + ('on' if on else 'off'))

    @staticmethod
    def notify(text):
        try:
            subprocess.Popen(['notify-send', '-t', '1200', '-a', 'Naimer Keyboard', text],
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except OSError:
            pass

    def change_keys(self):
        """three taps of the right Alt key: naimer-core changes between ten keys and 26 and switches on"""
        if not self.ready:
            return
        self.to_pc()
        self.core.write(dict(t='keys'))
        log('changing keys')

    # ---- events
    def key(self, ev, told=False):
        code, v = ev.code, ev.value
        if v == 1:
            self.down.add(code)
        elif v == 0:
            self.down.discard(code)
        if code == E.KEY_RIGHTALT:
            if v == 1:
                # two quick taps switch on or off, a third changes between ten keys and 26 (as the Mac app's DoubleTap)
                now = time.monotonic()
                quick = self.ralt_clean and now - self.ralt_tap < DOUBLE_TAP
                self.ralt_taps = self.ralt_taps + 1 if quick else 1
                self.ralt_tap = now
                if self.ralt_taps == 2:
                    self.switch(not self.on)
                elif self.ralt_taps == 3:
                    self.ralt_taps = 0
                    self.change_keys()
                self.ralt_clean = True
            self.through(ev)
            return
        if v == 1:
            self.ralt_clean = False
        if not self.on or self.guarded:
            self.through(ev)
            return
        self.to_pc()
        if code in SHIFTS:
            if v != 2:
                self.core.write(dict(t='shift', code=SHIFTS[code], down=v == 1, time=ev.timestamp(),
                                     mods=self.mods() & ~(M_SHIFT | M_CAPS)))
            if v == 0 and code in self.vdown:
                self.emit(code, 0)
            return
        if code in MODS:
            if code == E.KEY_LEFTALT and v != 2:
                self.core.write(dict(t='mod', code=58, down=v == 1, time=ev.timestamp()))
            self.through(ev)
            return
        if code == E.KEY_CAPSLOCK:
            if v == 1:
                self.caps = not self.caps
            return
        mac = MAC.get(code)
        if mac is None:
            # a key naimer-core has no name for (F keys, media keys): the line ends there, as at any other key it lets by
            if v == 1:
                self.core.write(dict(t='break', why='key'))
            self.through(ev)
            return
        if v == 0:
            if not told:
                self.sent_down.discard(mac)
                self.core.write(dict(t='up', code=mac, time=ev.timestamp()))
            if code in self.swallowed:
                self.swallowed.discard(code)
                return
            self.through(ev)
            return
        held = self.mods()
        r = self.ask_key(mac, v == 2, ev.timestamp())
        way = r.get('way')
        # a key let through as another (with the left hand alone, Tab goes as Return and the key left of 1 as Tab): its
        # release goes as that key too
        sent = ev if r.get('as') not in EV_OF else evdev.InputEvent(ev.sec, ev.usec, ev.type, EV_OF[r['as']], ev.value)
        if sent is not ev:
            self.swallowed.add(code)
        if way == 'swallow':
            self.swallowed.add(code)
        elif way == 'edit':
            self.change(r.get('d', 0), r.get('text', ''))
            if r.get('then'):
                self.through(sent)
                if sent is not ev:
                    self.emit(sent.code, 0)
            else:
                self.swallowed.add(code)
        else:
            self.through(sent)
            if sent is not ev:
                self.emit(sent.code, 0)
        if v == 1 and (sent.code in (E.KEY_ENTER, E.KEY_KPENTER, E.KEY_ESC, E.KEY_TAB) or way == 'pass' and (
                code in MOVES or code == E.KEY_BACKSPACE or held & (M_CONTROL | M_OPTION | M_COMMAND))):
            self.read_screen()

    def tell_front(self):
        cls = self.app or ''
        terminal = cls.lower() in TERMINALS
        kind = 'prompt' if terminal or cls in ASSISTANTS else None
        self.pc(dict(t='front', app=cls or None, window=self.window or None, kind=kind, terminal=terminal))

    def place(self, name, data):
        if name == 'activewindow':
            cls, _, title = data.partition(',')
            if cls != self.app:
                self.pid = None
            self.app = cls or None
            if cls:
                self.saw(cls, title)
        elif name == 'activewindowv2':
            if data != self.window:
                self.window = data
                self.pid = None
                self.guarded = False
                self.tell_front()
                self.check_guard(force=True)
                self.read_screen()

    def front_pid(self):
        if self.pid is None:
            self.pid = self.hypr.active().get('pid')
        return self.pid

    # ---- a password asked for in the terminal in front: its keys pass untouched
    def check_guard(self, force=False):
        now = time.monotonic()
        if not self.on or not force and now - self.guard_at < GUARD_EVERY:
            return
        self.guard_at = now
        g = (self.app or '').lower() in TERMINALS and password_wait(self.front_pid())
        if g != self.guarded:
            self.guarded = g
            self.pc(dict(t='guard', on=g))
            log('password asked for: keys pass untouched' if g else 'password prompt over')

    # ---- the text on screen around the field (screen.py)
    def read_screen(self):
        if self.screen is None or not self.on or self.route != 'pc' or not self.app or self.guarded \
                or (self.app or '').lower() in TERMINALS:
            return
        c = (self.settings.get('apps') or {}).get(self.app) or {}
        if c.get('screen') is False:
            return
        pid = self.front_pid()
        if pid and self.screen.ask(pid):
            self.screen_for = (self.window, pid)

    def screen_read(self, r):
        if DEBUG:
            log('screen', json.dumps(r, ensure_ascii=False)[:300])
        if not r.get('ok') or self.screen_for != (self.window, self.pid) or r.get('pid') != self.pid:
            return
        self.pc(dict(t='above', text=r.get('above') or '', before=r.get('before') or '', after=r.get('after') or ''))

    def saw(self, cls, title):
        # the apps you typed in, for naimer-keyboard config to list (class and the last title seen, nothing typed)
        if cls in self.seen_apps:
            return
        self.seen_apps[cls] = title
        path = os.path.join(SUPPORT, 'seen-apps.json')
        try:
            with open(path, encoding='utf-8') as f:
                seen = json.load(f)
        except (OSError, ValueError):
            seen = {}
        seen[cls] = dict(title=title[:120], last=int(time.time()))
        try:
            with open(path + '.tmp', 'w', encoding='utf-8') as f:
                json.dump(seen, f, ensure_ascii=False)
            os.replace(path + '.tmp', path)
        except OSError:
            pass

    def rescan(self, sel):
        # keyboards plugged in since: grabbed like the first ones (their keys must be among the uinput keyboard's)
        now = set(evdev.list_devices())
        for path in now - self.seen:
            try:
                d = evdev.InputDevice(path)
                if not self.wanted(d):
                    continue
                self.take_device(d)
            except OSError:
                continue
            self.devs.append(d)
            sel.register(d, selectors.EVENT_READ, 'key')
            log('keyboard added:', d.name)
        self.seen = now

    def run(self):
        sel = selectors.DefaultSelector()
        for d in self.devs:
            sel.register(d, selectors.EVENT_READ, 'key')
        for m in self.mice:
            sel.register(m, selectors.EVENT_READ, 'mouse')
        sel.register(self.core, selectors.EVENT_READ, 'core')
        if self.listener is not None:
            sel.register(self.listener, selectors.EVENT_READ, 'phone-listen')
        if self.screen is not None:
            sel.register(self.screen, selectors.EVENT_READ, 'screen')
        if self.hypr.sock:
            sel.register(self.hypr.sock, selectors.EVENT_READ, 'hypr')
        r, w = os.pipe()
        os.set_blocking(w, False)
        signal.set_wakeup_fd(w)
        sel.register(r, selectors.EVENT_READ, 'sig')
        signal.signal(signal.SIGUSR1, lambda *_: setattr(self, 'sig', True))
        signal.signal(signal.SIGUSR2, lambda *_: setattr(self, 'sig', False))
        signal.signal(signal.SIGTERM, lambda *_: (_ for _ in ()).throw(KeyboardInterrupt))
        self.sig = None
        # the window in front already: Hyprland tells only of the next ones
        w0 = self.hypr.active()
        if w0.get('class'):
            self.app = w0['class']
            self.window = w0.get('address', '').removeprefix('0x')
            self.pid = w0.get('pid')
        log('loading the model; double-tap the right Alt key to switch on')
        scanned = time.monotonic()
        while True:
            ready = sel.select(timeout=GUARD_EVERY if self.on and (self.app or '').lower() in TERMINALS else 3)
            # mouse and window events keep select busy: keyboards plugged in are looked for every 3 s regardless
            if time.monotonic() - scanned >= 3:
                self.rescan(sel)
                scanned = time.monotonic()
            self.check_guard()
            if self.phone is not None and self.phone.stale():
                self.phone_gone(sel)
            keys_read = False
            for k, _ in ready:
                what = k.data
                if what == 'key':
                    if k.fileobj not in self.devs:
                        sel.unregister(k.fileobj)   # unplugged
                        continue
                    if keys_read:
                        continue
                    keys_read = True
                    # every keyboard at once, the others' keys being as early as this one's
                    for ev in self.read_keys():
                        self.key(ev)
                    # the keys read while an answer was awaited came after this batch
                    while self.pending:
                        self.key(*self.pending.popleft())
                elif what == 'mouse':
                    try:
                        evs = list(k.fileobj.read())
                    except OSError:
                        sel.unregister(k.fileobj)
                        continue
                    if self.on and any(ev.type == E.EV_KEY and ev.value == 1 for ev in evs):
                        # a click can move the cursor: the line is over, and the text around it is read again
                        self.pc(dict(t='break', why='mouse'))
                        self.read_screen()
                elif what == 'phone-listen':
                    p = self.listener.accept()
                    if p is not None:
                        self.phone_came(p, sel)
                        p.write(dict(ready=self.ready))
                elif what == 'phone':
                    if k.fileobj is not self.phone:
                        continue
                    try:
                        for m in self.phone.lines():
                            if DEBUG:
                                log('phone', json.dumps(m, ensure_ascii=False)[:200])
                            self.phone_msg(m)
                    except EOFError:
                        self.phone_gone(sel)
                elif what == 'core':
                    try:
                        for m in self.core.lines():
                            self.take(m)
                    except EOFError as e:
                        raise SystemExit('naimer-core %s' % e)
                elif what == 'screen':
                    try:
                        for x in self.screen.lines():
                            self.screen_read(x)
                    except EOFError:
                        log('screen reading stopped')
                        sel.unregister(k.fileobj)
                        self.screen = None
                elif what == 'hypr':
                    for name, data in self.hypr.events():
                        self.place(name, data)
                    if self.hypr.sock is None:
                        sel.unregister(k.fileobj)
                elif what == 'sig':
                    os.read(r, 64)
                    if self.sig is not None:
                        self.switch(self.sig)
                        self.sig = None

    def close(self):
        for code in list(self.vdown):
            self.emit(code, 0)
        for d in self.devs:
            try:
                d.ungrab()
            except OSError:
                pass
        self.out.close()
        if self.phone is not None:
            self.phone.close()
        if self.listener is not None:
            self.listener.close()
        self.core.stop()
        if self.screen is not None:
            self.screen.stop()


def main():
    kb = Keyboard()
    try:
        kb.run()
    except KeyboardInterrupt:
        pass
    finally:
        kb.close()


if __name__ == '__main__':
    main()
