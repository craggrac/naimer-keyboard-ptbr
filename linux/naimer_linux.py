# Naimer Keyboard for Linux: the front end that the macOS app (app/) is on the Mac.
# It grabs the keyboards through evdev, turns the home-row keys into the decoder's key names, asks the decoder
# (homerow.server, the same process the Mac app starts) for the reading of the line, and types the reading through a
# uinput keyboard, rewriting what changed with Backspace. Double-tap the right Alt key to switch it on or off;
# SIGUSR1 switches it on, SIGUSR2 off. While off every key passes through unchanged.
import json
import os
import select
import selectors
import signal
import socket
import subprocess
import sys
import time
import unicodedata

import evdev
from evdev import UInput, ecodes as E

ROOT = os.path.dirname(os.path.abspath(__file__))
RT = os.path.expanduser(os.environ.get('NAIMER_RT') or '~/.local/share/naimer-keyboard/rt')
sys.path.insert(0, RT)
os.environ.setdefault('HOMEROW_LAYOUT', 'qwerty')
from homerow.keymap import COLUMNS, KEY_OF, SHIFTED  # noqa: E402
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import vkbd  # noqa: E402

SUPPORT = os.path.expanduser(os.environ.get('NAIMER_SUPPORT') or '~/.local/share/naimer-keyboard/support')
DOUBLE_TAP = 0.4
HOLD = float(os.environ.get('NAIMER_HOLD') or 0.2)
DEBUG = os.environ.get('NAIMER_DEBUG', '') not in ('', '0')
ENTER_WAIT = 2.0
CONTEXT_CHARS = 1500
TERMINALS = {'kitty', 'foot', 'footclient', 'alacritty', 'org.wezfurlong.wezterm', 'com.mitchellh.ghostty', 'ghostty',
             'konsole', 'org.kde.konsole', 'gnome-terminal-server', 'org.gnome.terminal', 'org.gnome.ptyxis', 'xterm',
             'tilix', 'com.raggesilver.blackbox', 'wezterm', 'st', 'urxvt'}

# the U.S. layout: character -> (key code, shift)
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
CHAR = {k: c for c, (k, s) in US.items() if not s}      # key code -> its unshifted character
SHIFT_CHAR = {k: c for c, (k, s) in US.items() if s}
HOME = {E.KEY_A, E.KEY_S, E.KEY_D, E.KEY_F, E.KEY_G, E.KEY_H, E.KEY_J, E.KEY_K, E.KEY_L, E.KEY_SEMICOLON}
SHIFTS = {E.KEY_LEFTSHIFT: 'L', E.KEY_RIGHTSHIFT: 'R'}
MODS = {E.KEY_LEFTCTRL, E.KEY_RIGHTCTRL, E.KEY_LEFTALT, E.KEY_LEFTMETA, E.KEY_RIGHTMETA}
SHIFT_OF = {b: s for s, b in SHIFTED.items()}


def fold(c):
    return unicodedata.normalize('NFD', c)[:1]


def shifted(c):
    return SHIFT_OF.get(c) or c.upper()


def log(*a):
    print(time.strftime('%H:%M:%S'), *a, file=sys.stderr, flush=True)


class Decoder:
    """homerow.server as a child process: one JSON request a line on its stdin, answers on its stdout"""

    def __init__(self):
        env = dict(os.environ, PYTHONUNBUFFERED='1', NAIMER_SUPPORT=SUPPORT)
        cuda = os.path.join(RT, 'cuda')
        if os.path.isdir(cuda):
            env.setdefault('CUDA_HOME', cuda)
        os.makedirs(SUPPORT, mode=0o700, exist_ok=True)
        self.p = subprocess.Popen([sys.executable, '-m', 'homerow.server', '--decoder', 'sent'], cwd=RT, env=env,
                                  stdin=subprocess.PIPE, stdout=subprocess.PIPE, start_new_session=True)
        os.set_blocking(self.p.stdout.fileno(), False)
        self.buf = b''
        self.ready = False
        self.id = 0

    def fileno(self):
        return self.p.stdout.fileno()

    def send(self, **q):
        self.id += 1
        q['id'] = self.id
        self.p.stdin.write((json.dumps(q) + '\n').encode())
        self.p.stdin.flush()
        return self.id

    def lines(self):
        try:
            chunk = os.read(self.fileno(), 1 << 16)
        except BlockingIOError:
            return []
        if not chunk:
            raise EOFError('the decoder stopped (exit %s)' % self.p.poll())
        self.buf += chunk
        *done, self.buf = self.buf.split(b'\n')
        return [json.loads(x) for x in done if x.strip()]

    def stop(self):
        self.p.terminate()


class Screen:
    """screen.py, the reader of the text around the field (AT-SPI), under the system Python that has PyGObject"""

    def __init__(self):
        self.p = subprocess.Popen(['/usr/bin/python3', os.path.join(ROOT, 'screen.py')], stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, start_new_session=True)
        os.set_blocking(self.p.stdout.fileno(), False)
        self.buf = b''
        self.waiting = None

    def fileno(self):
        return self.p.stdout.fileno()

    def ask(self, pid):
        if self.waiting is not None and time.monotonic() - self.waiting < 1:
            return False
        self.waiting = time.monotonic()
        self.p.stdin.write(('read %s\n' % (pid or '')).encode())
        self.p.stdin.flush()
        return True

    def lines(self):
        try:
            chunk = os.read(self.fileno(), 1 << 16)
        except BlockingIOError:
            return []
        if not chunk:
            raise EOFError
        self.buf += chunk
        *done, self.buf = self.buf.split(b'\n')
        out = []
        for x in done:
            try:
                r = json.loads(x)
            except ValueError:
                continue
            if not r.get('ready'):
                self.waiting = None
                out.append(r)
        return out

    def stop(self):
        self.p.terminate()


def app_settings():
    try:
        with open(os.path.join(SUPPORT, 'apps.json'), encoding='utf-8') as f:
            s = json.load(f)
        return s if isinstance(s, dict) else {}
    except (OSError, ValueError):
        return {}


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
            d.grab()
        log('keyboards:', ', '.join(d.name for d in self.devs))
        self.dec = Decoder()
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
        self.pid = None
        self.screen_for = None
        self.on = False
        self.want_on = False
        self.down = set()        # keys held on the real keyboards
        self.vdown = set()       # keys held on the uinput keyboard
        self.ralt_tap = 0.0
        self.ralt_clean = False
        self.caps = False
        self.window = ''
        self.kind = None
        self.app = None
        self.seen_apps = {}
        self.context = {}
        self.runs = 0
        self.shift_order = []
        self.shift_clean = False
        self.alt = None
        self.reset()

    @staticmethod
    def wanted(d):
        keys = d.capabilities().get(E.EV_KEY, [])
        only = os.environ.get('NAIMER_DEVICE')
        if only:
            return d.name == only
        return (d.name != 'naimer-keyboard' and 'virtual' not in d.name.lower() and 'ydotool' not in d.name.lower()
                and E.KEY_A in keys and E.KEY_SPACE in keys and E.EV_REL not in d.capabilities())

    # ---- the line being typed
    def reset(self):
        self.typed = []
        self.fixed = {}
        self.capspos = []
        self.shown = ''
        self.asked = 0
        self.alt = None
        self.press_at = {}
        # answers to requests sent before this line began are for another line
        self.applied = self.dec.id

    def commit(self):
        if self.shown:
            ctx = self.context.get(self.window, '') + self.shown
            self.context[self.window] = ctx[-CONTEXT_CHARS:]
        self.reset()

    def request(self, op='decode', typed=None, **more):
        typed = ''.join(self.typed) if typed is None else typed
        q = dict(op=op, typed=typed, fixed={str(i): v for i, v in self.fixed.items() if i < len(typed)}, live=True,
                 slips=True, exact_shift=True, shift_slips=True, mark_slips=True, run=self.runs,
                 context=self.context.get(self.window, ''), run_offset=0)
        if self.capspos:
            q['caps'] = [i for i in self.capspos if i < len(typed)]
            q['caps_slips'] = True
        if self.kind:
            q['context_kind'] = self.kind
        if self.app:
            q['context_app'] = self.app
        q.update(more)
        return self.dec.send(**q)

    def ask(self):
        if self.typed:
            self.asked = self.request()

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
                for s in (E.KEY_LEFTSHIFT, E.KEY_RIGHTSHIFT):
                    if s in self.vdown:
                        self.emit(s, 0)
        self.emit(code, 1)
        self.emit(code, 0)
        if shift:
            self.emit(E.KEY_LEFTSHIFT, 0)

    def show(self, text):
        n = 0
        while n < min(len(text), len(self.shown)) and text[n] == self.shown[n]:
            n += 1
        if self.vk is not None:
            try:
                self.vk.type(text[n:], backspaces=len(self.shown) - n)
                self.vk_dirty = True
                self.shown = text
                return
            except OSError as e:
                log('the virtual keyboard failed (%s): typing through uinput, without accents' % e)
                self.vk = None
        for _ in range(len(self.shown) - n):
            self.tap(E.KEY_BACKSPACE)
        for c in text[n:]:
            k = US.get(c) or US.get(fold(c)) or US.get({'\u2019': "'", '\u2018': "'", '\u201c': '"', '\u201d': '"'}.get(c, '?'))
            self.tap(*k)
        self.shown = text

    def through(self, ev):
        # a key the keyboard does not read: the real Shift keys held go with it
        if ev.value == 1:
            for s in SHIFTS:
                if s in self.down and s not in self.vdown:
                    self.emit(s, 1)
        if ev.value == 0 and ev.code not in self.vdown:
            return
        if self.vk_dirty:
            self.vk_dirty = False
            self.vk.roundtrip()
        self.out.write(E.EV_KEY, ev.code, ev.value)
        self.out.syn()
        if ev.value == 1:
            self.vdown.add(ev.code)
        elif ev.value == 0:
            self.vdown.discard(ev.code)

    # ---- switching
    def switch(self, on):
        if on == self.on:
            return
        if on and not self.dec.ready:
            self.want_on = True
            log('switching on once the model has loaded')
            return
        self.commit()
        self.on = on
        log('on' if on else 'off')
        try:
            subprocess.Popen(['notify-send', '-t', '1200', '-a', 'Naimer Keyboard', 'Naimer Keyboard ' + ('on' if on else 'off')],
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except OSError:
            pass

    # ---- events
    def key(self, ev):
        code, v = ev.code, ev.value
        if v == 1:
            self.down.add(code)
        elif v == 0:
            self.down.discard(code)
        if code == E.KEY_RIGHTALT:
            if v == 1:
                now = time.monotonic()
                if now - self.ralt_tap < DOUBLE_TAP and self.ralt_clean:
                    self.ralt_tap = 0.0
                    self.switch(not self.on)
                else:
                    self.ralt_tap = now
                self.ralt_clean = True
            self.through(ev)
            return
        if v == 1:
            self.ralt_clean = False
        if not self.on:
            self.through(ev)
            return
        if code in SHIFTS:
            self.shift_key(ev)
            return
        if v == 1:
            self.shift_clean = False
        if any(m in self.down for m in MODS):
            if v == 1:
                self.commit()
            self.through(ev)
            return
        if code == E.KEY_CAPSLOCK:
            if v == 1:
                self.caps = not self.caps
                log('caps lock', self.caps)
            return
        shift = E.KEY_LEFTSHIFT in self.down or E.KEY_RIGHTSHIFT in self.down
        c = CHAR.get(code)
        if code == E.KEY_BACKSPACE and v in (1, 2):
            self.backspace()
            return
        if code == E.KEY_ENTER and v == 1:
            self.enter()
            return
        if c is not None and c not in '\n\t' and code != E.KEY_ENTER:
            if v == 1:
                self.press(code, c, shift)
            elif v == 0:
                self.release(code, shift)
            return
        if v == 1:
            self.commit()
        self.through(ev)

    def press(self, code, c, shift):
        i = len(self.typed)
        self.alt = None
        if i == 0:
            self.read_screen()
        if c == ' ':
            self.typed.append(' ')
        elif c in KEY_OF:
            name = KEY_OF[c]
            self.typed.append(name)
            if code in HOME:
                if shift:
                    self.fixed[i] = ''.join(shifted(x) for x in COLUMNS[name])
                self.press_at[code] = (time.monotonic(), i, shifted(c) if shift else c)
            else:
                self.fixed[i] = shifted(c) if shift else c
        else:
            ch = (SHIFT_CHAR.get(code) if shift else c) or c
            self.typed.append(ch)
            self.fixed[i] = ch
        if self.caps:
            self.capspos.append(i)
        self.ask()

    def release(self, code, shift):
        p = self.press_at.pop(code, None)
        if p is None:
            return
        t, i, c = p
        if time.monotonic() - t >= HOLD and i < len(self.typed):
            self.fixed[i] = c.upper() if self.caps and c.isalpha() else c
            self.ask()

    def backspace(self):
        self.alt = None
        if not self.typed:
            self.tap(E.KEY_BACKSPACE)
            ctx = self.context.get(self.window, '')
            if ctx:
                self.context[self.window] = ctx[:-1]
            return
        n = len(self.typed) - 1
        del self.typed[n]
        self.fixed.pop(n, None)
        self.capspos = [i for i in self.capspos if i < n]
        self.show(self.shown[:n])
        self.ask()

    def enter(self):
        # Return keeps what is shown (HOMEROW_ENTER_AS_SHOWN), once the reading of every key typed is shown; the decoder
        # still sees the line end, for what it learns
        end = time.monotonic() + ENTER_WAIT
        while self.applied < self.asked and time.monotonic() < end:
            if select.select([self.dec], [], [], end - time.monotonic())[0]:
                for x in self.dec.lines():
                    self.answer(x)
        line = self.shown
        if self.typed:
            typed = ''.join(self.typed) + '\n'
            self.fixed[len(self.typed)] = '\n'
            self.request(typed=typed)
            if line.strip() and '\n' not in line:
                self.dec.send(op='learn', text=line, corrected=[], ended=True)
            self.runs += 1
        self.tap(E.KEY_ENTER)
        self.shown = line + '\n'
        self.commit()

    def shift_key(self, ev):
        if ev.value == 1:
            if not any(s in self.down - {ev.code} for s in SHIFTS):
                self.shift_order = [SHIFTS[ev.code]]
                self.shift_clean = True
            elif self.shift_clean:
                self.shift_order.append(SHIFTS[ev.code])
        elif ev.value == 0:
            if ev.code in self.vdown:
                self.emit(ev.code, 0)
            if not any(s in self.down for s in SHIFTS):
                if self.shift_clean and len(self.shift_order) >= 2:
                    self.next_reading(self.shift_order[0] == 'L')
                self.shift_order = []
                self.shift_clean = False

    def next_reading(self, word):
        if not self.typed:
            return
        t = ''.join(self.typed)
        if word:
            b = len(t.rstrip(' '))
            a = max(t.rfind(' ', 0, b), t.rfind('\n', 0, b)) + 1
        else:
            a, b = 0, len(t)
        if b <= a:
            return
        if self.alt and self.alt['range'] == (a, b) and self.alt['list'] is not None:
            self.pick_alt()
            return
        self.alt = dict(range=(a, b), list=None, at=0)
        self.alt['id'] = self.request(op='alternatives', start=a, end=b, n=12)

    def pick_alt(self):
        al = self.alt
        if not al['list']:
            return
        al['at'] = (al['at'] + 1) % len(al['list'])
        a, b = al['range']
        x = al['list'][al['at']]
        if len(x) != b - a:
            return
        for j, c in enumerate(x):
            if self.typed[a + j] not in ' \n':
                self.fixed[a + j] = c
        self.show(self.shown[:a] + x + self.shown[b:])
        self.ask()

    def answer(self, r):
        rid = r.get('id')
        if DEBUG:
            log('<-', json.dumps(r)[:300], 'asked', self.asked, 'applied', self.applied, 'shown', repr(self.shown))
        if 'ready' in r:
            if not r['ready']:
                raise SystemExit('the decoder did not load: %s' % r.get('error'))
            self.dec.ready = True
            log('model loaded in %.1f s' % (r.get('load_ms', 0) / 1000))
            if self.want_on:
                self.want_on = False
                self.switch(True)
            return
        if not self.on:
            return
        if 'text' in r and self.applied < rid <= self.asked:
            if isinstance(r['text'], str):
                self.applied = rid
                self.show(r['text'][:len(self.typed)])
        elif r.get('pause') and rid == self.asked and r.get('words'):
            for a, b, x in r['words']:
                if 0 <= a < b <= len(self.shown) and len(x) == b - a:
                    self.show(self.shown[:a] + x + self.shown[b:])
        elif 'alternatives' in r and self.alt and self.alt.get('id') == rid:
            a, b = self.alt['range']
            cur = self.shown[a:b]
            alts = [x for x in r['alternatives'] if isinstance(x, str)]
            self.alt['list'] = [cur] + [x for x in alts if x != cur]
            self.pick_alt()

    def place(self, name, data):
        if name == 'activewindow':
            cls, _, title = data.partition(',')
            self.kind = 'prompt' if cls.lower() in TERMINALS else None
            if cls != self.app:
                self.pid = None
            self.app = cls or None
            if cls:
                self.saw(cls, title)
        elif name == 'activewindowv2':
            if data != self.window:
                self.commit()
                self.window = data
                self.pid = None

    # ---- the text on screen around the field (screen.py)
    def read_screen(self):
        if self.screen is None or not self.app or self.kind == 'prompt':
            return
        c = (self.settings.get('apps') or {}).get(self.app) or {}
        if c.get('screen') is False:
            return
        if self.pid is None:
            try:
                env = dict(os.environ, HYPRLAND_INSTANCE_SIGNATURE=self.hypr.sig) if self.hypr.sig else None
                w = json.loads(subprocess.run(['hyprctl', 'activewindow', '-j'], capture_output=True, timeout=1, env=env).stdout or b'{}')
                self.pid = w.get('pid') if isinstance(w, dict) else None
            except (OSError, ValueError, subprocess.SubprocessError):
                return
        if self.screen.ask(self.pid):
            self.screen_for = (self.window, self.pid)

    def screen_read(self, r):
        if DEBUG:
            log('screen', json.dumps(r, ensure_ascii=False)[:300])
        if not r.get('ok') or self.screen_for != (self.window, self.pid) or r.get('pid') != self.pid:
            return
        before, after, above = r.get('before'), r.get('after') or '', r.get('above') or ''
        if before is not None:
            # the reading may already hold the first keys of the line: the text before them only
            for k in range(len(self.shown), 0, -1):
                if before.endswith(self.shown[:k]):
                    before = before[:-k]
                    break
            self.context[self.window] = before[-CONTEXT_CHARS:]
        self.dec.send(op='above', text=above, before=before or '', after=after, app=self.app,
                      **({'context_kind': self.kind} if self.kind else {}))
        if self.typed:
            self.ask()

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
                d.grab()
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
        sel.register(self.dec, selectors.EVENT_READ, 'dec')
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
        try:
            # the window in front already: Hyprland tells only of the next ones
            env = dict(os.environ, HYPRLAND_INSTANCE_SIGNATURE=self.hypr.sig) if self.hypr.sig else None
            w = json.loads(subprocess.run(['hyprctl', 'activewindow', '-j'], capture_output=True, timeout=2, env=env).stdout or b'{}')
            if isinstance(w, dict) and w.get('class'):
                self.place('activewindow', '%s,%s' % (w['class'], w.get('title', '')))
                self.window = w.get('address', '').removeprefix('0x')
        except (OSError, ValueError, subprocess.SubprocessError):
            pass
        log('loading the model; double-tap the right Alt key to switch on')
        scanned = time.monotonic()
        while True:
            ready = sel.select(timeout=3)
            # mouse and window events keep select busy: keyboards plugged in are looked for every 3 s regardless
            if time.monotonic() - scanned >= 3:
                self.rescan(sel)
                scanned = time.monotonic()
            for k, _ in ready:
                what = k.data
                if what == 'key':
                    try:
                        evs = list(k.fileobj.read())
                    except OSError:
                        sel.unregister(k.fileobj)
                        self.devs.remove(k.fileobj)
                        continue
                    for ev in evs:
                        if ev.type == E.EV_KEY:
                            self.key(ev)
                elif what == 'mouse':
                    try:
                        evs = list(k.fileobj.read())
                    except OSError:
                        sel.unregister(k.fileobj)
                        continue
                    if any(ev.type == E.EV_KEY and ev.value == 1 for ev in evs):
                        # a click can move the cursor: the text before it is no longer known
                        self.commit()
                        self.context.pop(self.window, None)
                elif what == 'dec':
                    for x in self.dec.lines():
                        self.answer(x)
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
        self.dec.stop()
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
