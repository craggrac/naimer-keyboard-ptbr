# A Wayland virtual keyboard (zwp_virtual_keyboard_v1) spoken over the Wayland socket directly, without a library: it
# types any text, accents included, whatever the layout in use is, through a keymap of its own that holds one key for
# each character it may type.
import array
import mmap
import os
import socket
import struct
import time

DISPLAY = 1
XKB_V1 = 1
SHIFT = 1
# keys at the evdev codes a U.S. keyboard has them on (apps that look at the code see an ordinary key), each with its
# character and the one Shift gives
US = [(2, '1!'), (3, '2@'), (4, '3#'), (5, '4$'), (6, '5%'), (7, '6^'), (8, '7&'), (9, '8*'), (10, '9('), (11, '0)'),
      (12, '-_'), (13, '=+'), (16, 'qQ'), (17, 'wW'), (18, 'eE'), (19, 'rR'), (20, 'tT'), (21, 'yY'), (22, 'uU'),
      (23, 'iI'), (24, 'oO'), (25, 'pP'), (26, '[{'), (27, ']}'), (30, 'aA'), (31, 'sS'), (32, 'dD'), (33, 'fF'),
      (34, 'gG'), (35, 'hH'), (36, 'jJ'), (37, 'kK'), (38, 'lL'), (39, ';:'), (40, "'\""), (41, '`~'), (43, '\\|'),
      (44, 'zZ'), (45, 'xX'), (46, 'cC'), (47, 'vV'), (48, 'bB'), (49, 'nN'), (50, 'mM'), (51, ',<'), (52, '.>'),
      (53, '/?'), (57, '  ')]
SPECIAL = {'\b': (14, 'BackSpace'), '\t': (15, 'Tab'), '\n': (28, 'Return')}
# codes no keyboard sends (195 to 199) and F13 to F20, for the characters beyond: a code a media or brightness key has
# would be taken by the compositor's bindings for that key, whatever the keymap says
SPARE = [195, 196, 197, 198, 199, 183, 184, 185, 186, 187, 188, 189, 190, 191, 192, 193, 194]


def _string(s):
    b = s.encode() + b'\0'
    return struct.pack('<I', len(b)) + b + b'\0' * (-len(b) % 4)


def socket_path():
    run = os.environ.get('XDG_RUNTIME_DIR') or '/run/user/%d' % os.getuid()
    name = os.environ.get('WAYLAND_DISPLAY')
    if name:
        return name if os.path.isabs(name) else os.path.join(run, name)
    # a service started before the session told systemd its environment: the newest Wayland socket of this user
    socks = [os.path.join(run, f) for f in os.listdir(run) if f.startswith('wayland-') and not f.endswith('.lock')]
    socks = [p for p in socks if os.path.exists(p)]
    if not socks:
        raise OSError('no Wayland display')
    return max(socks, key=os.path.getmtime)


def keysym(c):
    return 'space' if c == ' ' else 'U%04X' % ord(c)


class VirtualKeyboard:
    def __init__(self, chars):
        self._layout(chars)
        self._connect()

    def _layout(self, chars):
        # each key: its evdev code (xkb's keycode less 8) and its keysyms without and with Shift
        self.keys = [(code, [keysym(pair[0]), keysym(pair[1])]) for code, pair in US]
        self.keys += [(code, [name]) for code, name in SPECIAL.values()]
        self.code = {c: (code, i) for code, pair in US for i, c in enumerate(pair[:1] if pair[0] == ' ' else pair)}
        self.code.update({c: (code, 0) for c, (code, _) in SPECIAL.items()})
        more = sorted(c for c in set(chars) if c not in self.code and c.isprintable())
        pairs = []
        for c in more:
            if c.islower() and c.upper() in more and len(c.upper()) == 1:
                pairs.append(c + c.upper())
            elif not (c.isupper() and c.lower() in more):
                pairs.append(c)
        if len(pairs) > len(SPARE):
            raise OSError('too many characters for the virtual keyboard: %d' % len(pairs))
        for code, p in zip(SPARE, pairs):
            self.keys.append((code, [keysym(x) for x in p]))
            for i, x in enumerate(p):
                self.code[x] = (code, i)

    def _connect(self):
        self.s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.s.connect(socket_path())
        self.next_id = 2
        self.buf = b''
        registry = self._new()
        self._send(DISPLAY, 1, struct.pack('<I', registry))         # wl_display.get_registry
        self.globals = {}
        self.roundtrip(registry)
        seat = self._bind('wl_seat', 1)
        manager = self._bind('zwp_virtual_keyboard_manager_v1', 1)
        self.kb = self._new()
        self._send(manager, 0, struct.pack('<II', seat, self.kb))   # create_virtual_keyboard
        km = self._keymap().encode() + b'\0'
        fd = os.memfd_create('naimer-keymap', os.MFD_CLOEXEC)
        os.write(fd, km)
        self._send(self.kb, 0, struct.pack('<I', XKB_V1) + struct.pack('<I', len(km)), fds=[fd])   # keymap(format, fd, size)
        os.close(fd)
        self._send(self.kb, 2, struct.pack('<IIII', 0, 0, 0, 0))     # modifiers
        self.roundtrip()

    def _keymap(self):
        codes = ''.join('<K%d> = %d;\n' % (c, c + 8) for c, _ in self.keys)
        syms = ''.join('key <K%d> {[ %s ]};\n' % (c, ', '.join(s)) for c, s in self.keys)
        return ('xkb_keymap {\nxkb_keycodes "(unnamed)" {\nminimum = 8;\nmaximum = 255;\n%s};\n'
                'xkb_types "(unnamed)" { include "complete" };\nxkb_compatibility "(unnamed)" { include "complete" };\n'
                'xkb_symbols "(unnamed)" {\n%s};\n};\n') % (codes, syms)

    def _new(self):
        i = self.next_id
        self.next_id += 1
        return i

    def _send(self, obj, op, args=b'', fds=()):
        msg = struct.pack('<II', obj, (8 + len(args)) << 16 | op) + args
        if fds:
            self.s.sendmsg([msg], [(socket.SOL_SOCKET, socket.SCM_RIGHTS, array.array('i', fds))])
        else:
            self.s.sendall(msg)

    def _bind(self, interface, version):
        name = self.globals.get(interface)
        if name is None:
            raise OSError('the compositor has no %s' % interface)
        i = self._new()
        self._send(self.registry_id, 0, struct.pack('<I', name) + _string(interface) + struct.pack('<II', version, i))
        return i

    def roundtrip(self, registry=None):
        """wl_display.sync: every request sent before has been handled once it answers"""
        if registry is not None:
            self.registry_id = registry
        cb = self._new()
        self._send(DISPLAY, 0, struct.pack('<I', cb))
        while True:
            obj, op, args = self._read()
            if obj == cb and op == 0:
                return
            if obj == DISPLAY and op == 0:
                oid, code, ln = struct.unpack_from('<III', args)
                raise OSError('Wayland error %d on object %d: %s' % (code, oid, args[12:12 + ln - 1].decode(errors='replace')))
            if obj == getattr(self, 'registry_id', None) and op == 0:
                name, ln = struct.unpack_from('<II', args)
                self.globals.setdefault(args[8:8 + ln - 1].decode(), name)

    def _read(self):
        while len(self.buf) < 8 or len(self.buf) < (struct.unpack_from('<I', self.buf, 4)[0] >> 16):
            chunk = self.s.recv(65536)
            if not chunk:
                raise OSError('the Wayland display closed')
            self.buf += chunk
        obj, so = struct.unpack_from('<II', self.buf)
        size = so >> 16
        args, self.buf = self.buf[8:size], self.buf[size:]
        return obj, so & 0xffff, args

    def can_type(self, c):
        return c in self.code

    def _key(self, code, state):
        t = int(time.monotonic() * 1000) & 0xffffffff
        self._send(self.kb, 1, struct.pack('<III', t, code, state))

    def _mods(self, shift):
        self._send(self.kb, 2, struct.pack('<IIII', SHIFT if shift else 0, 0, 0, 0))

    def type(self, text, backspaces=0):
        bs = self.code['\b'][0]
        for _ in range(backspaces):
            self._key(bs, 1)
            self._key(bs, 0)
        shifted = False
        for c in text:
            k = self.code.get(c)
            if k is None:
                continue
            if bool(k[1]) != shifted:
                shifted = bool(k[1])
                self._mods(shifted)
            self._key(k[0], 1)
            self._key(k[0], 0)
        if shifted:
            self._mods(False)

    def close(self):
        try:
            self._send(self.kb, 3)
            self.s.close()
        except OSError:
            pass
