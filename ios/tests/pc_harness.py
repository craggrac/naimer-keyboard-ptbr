#!/usr/bin/env python3
"""The PC side of the iPhone keyboard's protocol, for ios/tests/main.swift: the real linux/naimer_linux.py
(Keyboard.phone_msg, take, tell_phone, to_phone, mark) and the real linux/phone.py (Phone over a real TCP socket on
127.0.0.1), with a small fake naimer-core behind them instead of the decoder.

The Swift test is the phone. Through this process's stdin and stdout:
  stdin  a JSON line          -> sent to the PC as the phone's bytes (through the TCP socket, into phone.Phone)
         "#post D TEXT"       -> the core sends {"post":[D,TEXT]} (a late change), routed by Keyboard.take
         "#keys 26" / "#keys 10" -> the PC changes keys and tells the phone (Keyboard.tell_phone)
         "#close"             -> the PC closes the phone's connection
  stdout "P <json>"           -> a line the PC sent the phone
         "#core <json>"       -> a message naimer_linux.py sent to naimer-core
         "#closed"            -> the connection is over
The fake core: letters (the ten home-row codes) answer an edit that retypes the word so far, guessing one letter per
column; space answers the dictionary's word for the column signature and lets the space through; delete takes the last
key back; any other key is let through and ends the word, as "above", "break" and "front" do.
"""
import json
import os
import selectors
import socket
import sys
import types

sys.dont_write_bytecode = True  # importing linux/ and decoder/ leaves no __pycache__ behind

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
os.environ.setdefault('NAIMER_RT', os.path.join(REPO, 'decoder'))
os.environ.pop('NAIMER_DEBUG', None)
sys.path.insert(0, os.path.join(REPO, 'linux'))

try:
    import evdev  # noqa: F401
except ImportError:
    # evdev is Linux only (the macOS CI runner has none): naimer_linux needs only key code names at import time
    class _Codes(types.ModuleType):
        def __init__(self, name):
            super().__init__(name)
            self._seen = {}

        def __getattr__(self, name):
            if name.startswith('__'):
                raise AttributeError(name)
            return self._seen.setdefault(name, 10_000 + len(self._seen))

    _ev = types.ModuleType('evdev')
    _ev.ecodes = _Codes('evdev.ecodes')
    _ev.UInput = object
    _ev.InputDevice = object
    _ev.list_devices = lambda: []
    sys.modules['evdev'] = _ev
    sys.modules['evdev.ecodes'] = _ev.ecodes

import naimer_linux  # noqa: E402
import phone  # noqa: E402

HOME = [0, 1, 2, 3, 5, 4, 38, 40, 37, 41]
GUESS = 'asertnuiop'
WORDS = {'370208': 'viação', '0208': 'casa'}
SPACE, DELETE = 49, 51


def out(line):
    sys.stdout.write(line + '\n')
    sys.stdout.flush()


class FakeCore:
    """naimer-core's answers, simplified: what Keyboard.take receives back"""

    def __init__(self):
        self.outbox = []
        self.run = []
        self.shown = 0

    def end_word(self):
        self.run = []
        self.shown = 0

    def write(self, m):
        out('#core ' + json.dumps(m, ensure_ascii=False))
        t = m.get('t')
        if t == 'ping':
            self.outbox.append({'id': m['id']})
        elif t in ('above', 'break', 'front'):
            self.end_word()
        elif t == 'key':
            self.outbox.append(dict(self.answer(m['code']), id=m['id']))

    def answer(self, code):
        if code in HOME:
            self.run.append(HOME.index(code))
            word = ''.join(GUESS[c] for c in self.run)
            d, self.shown = self.shown, len(word)
            return {'way': 'edit', 'd': d, 'text': word, 'then': False}
        if code == SPACE and self.run:
            signature = ''.join(str(c) for c in self.run)
            word = WORDS.get(signature, ''.join(GUESS[c] for c in self.run))
            d = self.shown
            self.end_word()
            return {'way': 'edit', 'd': d, 'text': word, 'then': True}
        if code == DELETE and self.run:
            self.run.pop()
            word = ''.join(GUESS[c] for c in self.run)
            d, self.shown = self.shown, len(word)
            return {'way': 'edit', 'd': d, 'text': word, 'then': False}
        # a digit or a mark: let through, the word before it over
        self.end_word()
        return {'way': 'pass'}


def keyboard(ready, keys26):
    """a naimer_linux.Keyboard with only the state its phone side reads (no keyboards, uinput or Hyprland)"""
    kb = object.__new__(naimer_linux.Keyboard)
    kb.core = FakeCore()
    kb.ready = ready
    kb.keys26 = keys26
    kb.on = False
    kb.guarded = False
    kb.id = 0
    kb.route = 'pc'
    kb.fence = None
    kb.phone = None
    kb.phone_ids = {}
    kb.app = None
    kb.window = ''
    return kb


def main():
    ready = '--not-ready' not in sys.argv
    kb = keyboard(ready, '--keys26' in sys.argv)

    server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    server.bind(('127.0.0.1', 0))
    server.listen(1)
    client = socket.create_connection(server.getsockname())
    conn, _ = server.accept()
    server.close()
    kb.phone = phone.Phone(conn, 'test-phone')
    # what Keyboard.run does as a phone connects: it greets it before reading anything from it
    kb.phone.write(dict(ready=kb.ready))

    sel = selectors.DefaultSelector()
    sel.register(sys.stdin.fileno(), selectors.EVENT_READ, 'in')
    sel.register(client, selectors.EVENT_READ, 'client')
    sel.register(conn, selectors.EVENT_READ, 'pc')
    stdin = b''
    from_pc = b''

    def drain_core():
        while kb.core.outbox:
            kb.take(kb.core.outbox.pop(0))

    while True:
        for key, _ in sel.select(timeout=5):
            if key.data == 'in':
                chunk = os.read(0, 1 << 16)
                if not chunk:
                    return
                stdin += chunk
                *lines, stdin = stdin.split(b'\n')
                for line in lines:
                    text = line.decode()
                    if not text:
                        continue
                    if text.startswith('#post '):
                        _, d, rest = text.split(' ', 2)
                        kb.core.outbox.append({'post': [int(d), rest]})
                    elif text.startswith('#keys '):
                        kb.keys26 = text.split()[1] == '26'
                        kb.tell_phone()
                    elif text == '#close':
                        conn.close()
                        client.close()
                        out('#closed')
                        return
                    else:
                        client.sendall(line + b'\n')
                    drain_core()
            elif key.data == 'client':
                chunk = client.recv(1 << 16)
                if not chunk:
                    out('#closed')
                    return
                from_pc += chunk
                *lines, from_pc = from_pc.split(b'\n')
                for line in lines:
                    out('P ' + line.decode())
            elif key.data == 'pc':
                try:
                    for m in kb.phone.lines():
                        kb.phone_msg(m)
                        drain_core()
                except EOFError:
                    out('#closed')
                    return


if __name__ == '__main__':
    main()
