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
SPECIAL = {'\b': 'BackSpace', '\n': 'Return', '\t': 'Tab'}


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
    return SPECIAL.get(c) or ('space' if c == ' ' else 'U%04X' % ord(c))


class VirtualKeyboard:
    def __init__(self, chars):
        self.chars = sorted(set(chars) | set(SPECIAL))
        self.code = {c: i + 1 for i, c in enumerate(self.chars)}     # evdev codes: xkb's keycode less 8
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
        n = len(self.chars)
        codes = ''.join('<K%d> = %d;\n' % (i + 1, i + 9) for i in range(n))
        syms = ''.join('key <K%d> {[ %s ]};\n' % (i + 1, keysym(c)) for i, c in enumerate(self.chars))
        return ('xkb_keymap {\nxkb_keycodes "(unnamed)" {\nminimum = 8;\nmaximum = %d;\n%s};\n'
                'xkb_types "(unnamed)" { include "complete" };\nxkb_compatibility "(unnamed)" { include "complete" };\n'
                'xkb_symbols "(unnamed)" {\n%s};\n};\n') % (n + 9, codes, syms)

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

    def type(self, text, backspaces=0):
        for _ in range(backspaces):
            self._key(self.code['\b'], 1)
            self._key(self.code['\b'], 0)
        for c in text:
            k = self.code.get(c)
            if k is not None:
                self._key(k, 1)
                self._key(k, 0)

    def close(self):
        try:
            self._send(self.kb, 3)
            self.s.close()
        except OSError:
            pass
