#!/usr/bin/env python3
"""Type lines as the iPhone keyboard does, through the running naimer-keyboard service over Tailscale, and print what
the text field would hold: each key's answer and each later change applied as the phone applies them. Letters go on
their columns (accents left to the PC), digits and marks on the 123 plane: those the PC has a key for as that key, the
others (; : and the rest) typed on the phone, ending the PC's line.

  tools/phone_probe.py "voce vai amanha" "nao sei ainda"   [--host 100.x.y.z] [--pace 0.15]
"""
import argparse
import json
import select
import socket
import subprocess
import time

COLUMNS = {0: "qaz", 1: "wsx", 2: "edc", 3: "rfv", 5: "tgb", 4: "yhn", 38: "ujm", 40: "ik", 37: "ol", 41: "p"}
ACCENT = {"á": "a", "à": "a", "â": "a", "ã": "a", "é": "e", "ê": "e", "í": "i", "ó": "o", "ô": "o", "õ": "o",
          "ú": "u", "ü": "u", "ç": "c"}
# what the phone types for a column's key the PC lets through (ios/Shared/Columns.swift homeLetters)
OWN = {0: "a", 1: "s", 2: "d", 3: "f", 5: "g", 4: "h", 38: "j", 40: "k", 37: "l", 41: "p"}
CODE = {c: k for k, cs in COLUMNS.items() for c in cs}
# the 123 plane's keys the PC has (ios/Keyboard/KeyboardLayout.swift SymbolPlane): character -> (code, Shift)
SYMBOL = {"1": (18, 0), "2": (19, 0), "3": (20, 0), "4": (21, 0), "5": (23, 0), "6": (22, 0), "7": (26, 0), "8": (28, 0),
          "9": (25, 0), "0": (29, 0), ",": (43, 0), ".": (47, 0), "?": (44, 1), "!": (18, 1), "-": (27, 0), "/": (44, 0),
          "(": (25, 1), ")": (29, 1), "@": (19, 1), '"': (39, 1), "'": (39, 0)}


class Field:
    def __init__(self):
        self.text = ""

    def edit(self, d, t):
        self.text = (self.text[:-d] if d else self.text) + t


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('lines', nargs='+')
    ap.add_argument('--host')
    ap.add_argument('--port', type=int, default=47811)
    ap.add_argument('--pace', type=float, default=0.15)
    a = ap.parse_args()
    host = a.host or subprocess.run(['tailscale', 'ip', '-4'], capture_output=True, text=True).stdout.split()[0]
    s = socket.create_connection((host, a.port), timeout=5)
    s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
    buf = [b'']

    def send(m):
        s.sendall((json.dumps(m) + '\n').encode())

    field = Field()
    waits = []

    def next_line(until):
        while b'\n' not in buf[0]:
            left = (until - time.monotonic()) if until else 10
            if left <= 0:
                return None
            r, _, _ = select.select([s], [], [], left)
            if not r:
                return None
            chunk = s.recv(1 << 16)
            if not chunk:
                raise SystemExit('closed')
            buf[0] += chunk
        line, buf[0] = buf[0].split(b'\n', 1)
        return line

    def read_until(want_id=None, until=None):
        while True:
            line = next_line(until)
            if line is None:
                return None
            m = json.loads(line)
            if 'post' in m:
                field.edit(*m['post'])
            elif 'ready' in m:
                if not m['ready']:
                    raise SystemExit('model not loaded')
            elif want_id is not None and m.get('id') == want_id:
                return m

    send(dict(t='hello'))
    nid = 0
    for line in a.lines:
        send(dict(t='above', before=field.text, after=''))
        for ch in line + ' ':
            lower = ch.lower()
            base = ACCENT.get(lower, lower)
            mods = 1 if ch != lower else 0
            if ch == ' ':
                code, own = 49, ' '
            elif base in CODE:
                code = CODE[base]
                own = OWN[code]
            elif ch in SYMBOL:
                (code, mods), own = SYMBOL[ch], ch
            else:
                send(dict(t='break', why='key'))
                field.edit(0, ch)
                send(dict(t='above', before=field.text, after=''))
                continue
            nid += 1
            t0 = time.monotonic()
            send(dict(t='key', id=nid, code=code, mods=mods, time=time.monotonic()))
            r = read_until(want_id=nid)
            waits.append(time.monotonic() - t0)
            send(dict(t='up', code=code, time=time.monotonic()))
            way = (r or {}).get('way', 'pass')
            if way == 'pass':
                field.edit(0, own.upper() if mods else own)
            elif way == 'edit':
                field.edit(r.get('d', 0), r.get('text', ''))
                if r.get('then'):
                    field.edit(0, own)
            read_until(until=time.monotonic() + a.pace)
        read_until(until=time.monotonic() + 0.6)
        print(repr(line), '->', repr(field.text))
        field.edit(0, '\n')
        send(dict(t='break', why='mouse'))
    waits.sort()
    print('answer ms: median %.0f, p90 %.0f, max %.0f' % (1000 * waits[len(waits) // 2],
                                                         1000 * waits[int(len(waits) * 0.9)], 1000 * waits[-1]))
    s.close()


if __name__ == '__main__':
    main()
