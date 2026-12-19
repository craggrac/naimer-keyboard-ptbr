# The iPhone keyboard (ios/) reaches naimer-core through this PC over Tailscale: one JSON object a line both ways.
# Only devices of this PC's own Tailscale user may connect (tailscale whois), on this PC's Tailscale address alone.
#
# From the phone:
#   {"t":"hello"}                                   -> {"ready":B}: whether the model has loaded
#   {"t":"key","id":N,"code":C,"mods":M,"time":T}   a key went down (Mac key code, naimer-core's Modifiers bits)
#       -> {"id":N,"way":"pass"|"swallow"|"edit","d":D,"text":S,"then":B}, as naimer-core answers it
#   {"t":"up","code":C,"time":T}                    a key went up
#   {"t":"shift","code":56|60,"down":B,"time":T}    a Shift key (56 left, 60 right)
#   {"t":"above","before":S,"after":S}              the text around the cursor
#   {"t":"break","why":S}                           the line is over (the cursor moved, a key the PC has no name for)
#   {"t":"ping","id":N}                             -> {"pong":N}
# To the phone, besides the answers: {"post":[D,S]}, a later change (delete D characters before the cursor, type S).
# T is the phone's own clock (seconds since it booted); the gaps between its events are kept, on this PC's clock.
import json
import os
import socket
import subprocess
import time

PORT = int(os.environ.get('NAIMER_PHONE_PORT') or 47811)
IDLE = 30.0


def tailscale(*args):
    try:
        r = subprocess.run(['tailscale', *args], capture_output=True, text=True, timeout=5)
    except (OSError, subprocess.TimeoutExpired):
        return None
    return r.stdout if r.returncode == 0 else None


def owner(ip):
    out = tailscale('whois', '--json', ip)
    try:
        w = json.loads(out or '')
        return w['UserProfile']['LoginName'], w['Node']['Name'].split('.')[0]
    except (ValueError, KeyError, TypeError, AttributeError):
        return None, None


class Listener:
    def __init__(self):
        out = tailscale('ip', '-4')
        ip = out.split()[0] if out and out.split() else None
        if not ip:
            raise OSError('Tailscale is not up')
        self.user, _ = owner(ip)
        if not self.user:
            raise OSError('tailscale whois failed for this PC')
        self.sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self.sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self.sock.bind((ip, PORT))
        self.sock.listen(4)
        self.sock.setblocking(False)
        self.where = '%s:%d' % (ip, PORT)

    def fileno(self):
        return self.sock.fileno()

    def accept(self):
        """the phone that connected, or None (not this user's device)"""
        try:
            c, (ip, _) = self.sock.accept()
        except BlockingIOError:
            return None
        user, name = owner(ip)
        if user != self.user:
            c.close()
            return None
        return Phone(c, name or ip)

    def close(self):
        self.sock.close()


class Phone:
    def __init__(self, sock, name):
        self.sock = sock
        self.name = name
        sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        sock.setsockopt(socket.SOL_SOCKET, socket.SO_KEEPALIVE, 1)
        sock.settimeout(2.0)
        self.buf = b''
        self.offset = None
        self.seen = time.monotonic()

    def fileno(self):
        return self.sock.fileno()

    def write(self, obj):
        try:
            self.sock.sendall((json.dumps(obj, ensure_ascii=False) + '\n').encode())
        except OSError:
            pass

    def lines(self):
        try:
            chunk = self.sock.recv(1 << 16)
        except (BlockingIOError, socket.timeout):
            return []
        except OSError as e:
            raise EOFError(str(e))
        if not chunk:
            raise EOFError('closed')
        self.seen = time.monotonic()
        self.buf += chunk
        *done, self.buf = self.buf.split(b'\n')
        out = []
        for x in done:
            try:
                m = json.loads(x)
            except ValueError:
                continue
            if isinstance(m, dict):
                out.append(m)
        return out

    def stale(self):
        return time.monotonic() - self.seen > IDLE

    def time(self, t):
        """the phone's time T on this PC's monotonic clock: the smallest gap seen between the two is taken as the
        clocks' difference, so what the network delays shows as late and not as a key held longer"""
        now = time.monotonic()
        try:
            t = float(t)
        except (TypeError, ValueError):
            return now
        gap = now - t
        if self.offset is None or gap < self.offset:
            self.offset = gap
        return t + self.offset

    def close(self):
        try:
            self.sock.close()
        except OSError:
            pass
