# How often people write each word (data/words.tsv): a finished word that is no word at all pays for it.
import math
import re
# letters with the accents Portuguese writes, beside ASCII's
_LO, _UP = ('a-záàâãéêíóôõúüç', 'A-ZÁÀÂÃÉÊÍÓÔÕÚÜÇ')
PART = re.compile("[%s]?[%s']+|[%s]+(?![%s])" % (_UP, _LO, _UP, _LO))
ANY = re.compile("[%s%s']+" % (_LO, _UP))

def words_in(text):
    return {x.strip("'").lower() for x in ANY.findall(text)}

class Words:

    def __init__(self, counts, top, d1=4.0, d2=2.0, rare=3, d0=0.0):
        self.d0 = d0
        self.half = 0.0
        self.sm = None
        self.n, self.top, self.d1, self.d2, self.rare, self.memo = (counts, {w: i for i, w in enumerate(top)}, d1, d2, rare, {})
        self.cut = {}
        self.bad = frozenset()
        self.good = frozenset()
        for w in self.top:
            c = counts.get(w, 0)
            if c >= 60:
                for i in range(len(w)):
                    if i == 0 or w[i] != w[i - 1]:
                        self.cut.setdefault(w[:i] + w[i + 1:], []).append((c, w))
        for v in self.cut.values():
            v.sort(reverse=True)

    def most(self, p):
        n, top, cut = (self.n, self.top, self.cut)
        b = cut.get(p, ((0, ''),))[0][0]
        for i in range(len(p)):
            x = p[:i] + p[i + 1:]
            if x in top:
                b = max(b, n.get(x, 0))
            for c, w in cut.get(x, ()):
                if c <= b:
                    break
                if w != p and len(w) == len(p):
                    d = [j for j in range(len(p)) if p[j] != w[j]]
                    if len(d) == 1 or (len(d) == 2 and d[1] == d[0] + 1 and (p[d[0]] == w[d[1]]) and (p[d[1]] == w[d[0]])):
                        b = c
                        break
        return b

    def kind(self, p):
        if p in self.bad:
            return 1
        if p in self.good:
            return 0
        k = self.memo.get(p)
        if k is None:
            if len(self.memo) > 200000:
                self.memo.clear()
            c = self.n.get(p, 0)
            k = 0
            if c < 3000 and p not in self.top or self.top.get(p, 0) > 20000:
                k = 1 if self.most(p) >= max(60, 300 * c) else 2 if c < self.rare else 0
            self.memo[p] = k
        return k

    def smooth(self, p):
        A, r, f, b, bad = self.sm
        if p in self.bad:
            return bad
        if p in self.good:
            return 0.0
        c = self.memo.get(p)
        if c is None:
            if len(self.memo) > 200000:
                self.memo.clear()
            n = self.n.get(p, 0)
            c = self.memo[p] = A * math.log1p((r * (self.most(p) if n < 200000 else 0) + f) / (n + b))
        return c

    def one(self, p):
        return self.smooth(p) if self.sm else (0.0, self.d1, self.d2)[self.kind(p)]

    def cost(self, w, known, part=1.0):
        k, new = (0.0, None)
        for a in ANY.findall(w):
            a = a.strip("'")
            low = a.lower()
            if self.d0 and (not new) and (len(low) > 1):
                new = not known(low)
            c = self.one(low) if len(low) > 2 and (not known(low)) else 0.0
            ps = [x.strip("'").lower() for x in PART.findall(a)] if c else ()
            if len(ps) > 1:
                b = max((self.one(x) for x in ps if len(x) > 2 and (not known(x))), default=0.0)
                c = min(c, b) if self.sm else b
            k = max(k, c)
        return k + (0.0 if new is None else self.d0 * (part if new else part - 1))

def load(path, d1, d2, rare=3, d0=0.0):
    counts, top = ({}, [])
    with open(path, encoding='utf-8') as f:
        for line in f:
            if line.startswith('#'):
                continue
            w, c, r = line.rstrip('\n').split('\t')
            counts[w] = int(c)
            if r:
                top.append((int(r), w))
    return Words(counts, [w for _, w in sorted(top)], d1, d2, rare, d0)
