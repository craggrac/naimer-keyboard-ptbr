# Common website addresses as a second source of predictions beside the model, in a browser's address bar.
import bisect
import os
import re
from homerow.sentence import search as SD
SHARE = 0.5
NEW = 25
WWW = 0.03
HERE = os.path.dirname(os.path.abspath(__file__))
HOST = re.compile('[a-z0-9-]+([.][a-z0-9-]+)+|localhost')
DOT = SD.code_of('.')[0]

class Words:

    def __init__(self, words):
        rows = sorted(((SD.code_of(x), x, w) for x, w in words.items() if w > 0))
        self.keys, self.rows = ([r[0] for r in rows], [r[1:] for r in rows])

    def whole(self, code):
        i = j = bisect.bisect_left(self.keys, code)
        while j < len(self.keys) and self.keys[j] == code:
            j += 1
        return self.rows[i:j]

    def begin(self, code):
        return self.rows[bisect.bisect_left(self.keys, code):bisect.bisect_left(self.keys, code + b'\xff')]

def bare(host):
    h = re.sub(':\\d+$', '', host.strip().lower()).rstrip('.')
    h = h[4:] if h.startswith('www.') else h
    return h if HOST.fullmatch(h) and len(h) <= 60 and (not h.startswith('xn--')) else None

def address(line):
    return ' ' not in line and bare(re.split('[/:?#]', line)[0]) is not None

def counted(sites):
    out = {}
    for host, c in sites.items() if isinstance(sites, dict) else ():
        h = bare(host) if isinstance(host, str) else None
        if h:
            n = c.get('typed') if isinstance(c, dict) else None
            out[h] = out.get(h, 0.0) + (float(n) if isinstance(n, (int, float)) and (not isinstance(n, bool)) and (n > 0) else 0.0)
    return out

def listed(path):
    col, out = (2, {})
    with open(path, encoding='utf-8') as f:
        for line in f:
            x = line.rstrip('\n').split('\t')
            if x[0].startswith('#') or len(x) < 2:
                continue
            if 'typed' in x[1:]:
                col = x.index('typed', 1)
                continue
            h = bare(x[0])
            try:
                out[h] = out.get(h, 0.0) + max(float(x[col]), 0.0)
            except (IndexError, ValueError):
                pass
    out.pop(None, None)
    return out

class Sites:
    AFTER = '/:?#'

    def __init__(self, public, first, before=None, share=SHARE):
        self.share, self.before, self.told = (share, before or {}, {})
        first = dict(first, www=WWW)
        self.front = sum(first.values())
        self.first = Words({x + '.': w for x, w in first.items()})
        z = sum((1 / (i + 1) for i in range(len(public))))
        self.public = Words({h: 1 / (i + 1) / z for i, h in enumerate(public)})
        self.make()

    def make(self):
        own = {}
        for d in (self.before, self.told):
            n, s = (sum((w > 0 for w in d.values())), sum(d.values()))
            for h, w in d.items():
                own[h] = own.get(h, 0.0) + (w * n / s if s else 0.0)
        s = sum(own.values())
        self.typed = sum((w > 0 for w in own.values()))
        self.seen = len(own) - self.typed
        left = NEW / (self.typed + NEW)
        a = left / 2 if self.seen else 0.0
        own = {h: w / s * (1 - left) if w > 0 else a / self.seen for h, w in own.items()}
        self.lists = ((Words(own), 1.0), (self.public, left - a))
        self.memo = {}

    def take(self, sites):
        if sites is None:
            return
        told = counted(sites)
        if told != self.told:
            self.told = told
            self.make()

    def report(self):
        return {'sites_typed': self.typed, 'sites_seen': self.seen}

    def _known(self, code, out):
        at = [(i, SD.known_char(b)) for i, b in enumerate(code) if b >= SD.KNOWN]
        return {x: v for x, v in out.items() if all((x[i] == c for i, c in at))}

    def whole(self, code, front=True):
        if max(code) >= SD.KNOWN:
            return self._known(code, self.whole(code.translate(SD.UNKNOWN), front))
        out = {}
        for W, p in self.lists:
            for x, w in W.whole(code):
                out[x] = out.get(x, 0.0) + p * w * (1 - self.front if front else 1)
        for f, w, rest in self._fronts(code) if front else ():
            for x, p in self.whole(rest, False).items():
                out[f + x] = out.get(f + x, 0.0) + w * p
        return out

    def letters(self, code, front=True):
        if max(code) >= SD.KNOWN:
            return self._known(code, self.letters(code.translate(SD.UNKNOWN), front))
        out = self.memo.get((code, front))
        if out is None:
            if len(self.memo) > 5000:
                self.memo.clear()
            n, out = (len(code), {})
            for W, p in self.lists:
                for x, w in W.begin(code):
                    out.setdefault(x[:n], [0.0, 0.0])[len(x) == n] += p * w * (1 - self.front if front else 1)
            if front:
                for x, w in self.first.begin(code):
                    out.setdefault(x[:n], [0.0, 0.0])[0] += w
                for f, w, rest in self._fronts(code):
                    for x, p in self.letters(rest, False).items():
                        o = out.setdefault(f + x, [0.0, 0.0])
                        o[0] += w * p[0]
                        o[1] += w * p[1]
            self.memo[code, front] = out
        return out

    def _fronts(self, code):
        return [(f, w, code[i:]) for i in range(1, len(code)) if code[i - 1] == DOT for f, w in self.first.whole(code[:i])]

def lines(name):
    with open(os.path.join(HERE, name), encoding='utf-8') as f:
        return [x for x in f.read().split('\n') if x and x[0] != '#']

def load(before=None, share=SHARE):
    n, *parts = lines('first_parts.txt')
    return Sites(lines('sites.txt'), {x: int(c) / int(n) for x, c in map(str.split, parts)}, before, share)
