"""Interpolated Kneser-Ney word n-gram (order 1-3), one discount per order, as sorted numpy tables (research/tiny/lm.py).

Lookups are vectorised (searchsorted), so a beam step scores every (history, candidate) pair at once. The lowest order
is beta * the KN continuation unigram + (1 - beta) * an outside unigram (the 242M-word frequency list), so words the
training text never saw still get their frequency.
"""
import numpy as np


class KN:
    def __init__(self, seq, V, bos, eos, order, base, beta=0.5, prune=0):
        """seq: int64 ids, each sentence as BOS BOS w1 .. wn EOS; base: unigram over the V ids (sums to 1);
        prune: drop top-order n-grams seen this many times or fewer (their mass stays in the backoff)"""
        self.V, self.order = V, order
        seq = np.asarray(seq, dtype=np.int64)
        a, b, c = seq[:-2], seq[1:-1], seq[2:]
        if order == 1:
            cnt = np.bincount(seq[seq != bos], minlength=V).astype(np.float64)
            self.p1 = beta * cnt / max(cnt.sum(), 1) + (1 - beta) * base
            self.tables = []
            return
        if order == 3:
            ok = (c != bos) & (b != eos) & (a != eos)
            u3, n3 = np.unique((a[ok] * V + b[ok]) * V + c[ok], return_counts=True)
            u2, n2 = np.unique(u3 % (V * V), return_counts=True)  # continuation: distinct left words
            top = [(u3, n3, prune), (u2, n2, 0)]
        else:
            ok = (c != bos) & (b != eos)
            u2, n2 = np.unique(b[ok] * V + c[ok], return_counts=True)
            top = [(u2, n2, prune)]
        cont = np.bincount(u2 % V, minlength=V).astype(np.float64)
        self.p1 = beta * cont / cont.sum() + (1 - beta) * base
        # tables[0] is the highest order: (gram keys, discounted probability, context keys, backoff weight)
        self.tables = []
        self.discounts = []
        for keys, cnt, pr in top:
            n1, n2_ = np.sum(cnt == 1), np.sum(cnt == 2)
            D = n1 / (n1 + 2 * n2_) if n1 else 0.75
            ctx = keys // V
            uc, start, types = np.unique(ctx, return_index=True, return_counts=True)
            total = np.add.reduceat(cnt.astype(np.float64), start)
            ptot = np.repeat(total, types)
            val = np.maximum(cnt - D, 0) / ptot
            gamma = D * types / total
            if pr:
                keep = cnt > pr
                keys, val = keys[keep], val[keep]
            self.tables.append((keys, val.astype(np.float32), uc, gamma.astype(np.float32)))
            self.discounts.append(float(D))

    @staticmethod
    def _get(keys, vals, q, default):
        i = np.searchsorted(keys, q)
        i = np.minimum(i, len(keys) - 1)
        hit = keys[i] == q
        return np.where(hit, vals[i], default)

    def prob(self, a, b, w):
        """P(w | a b) for arrays of ids"""
        p = self.p1[w]
        if self.order == 1:
            return p
        V = self.V
        # lowest stored order first: bigram then trigram
        for k, (keys, val, ctx, gam) in enumerate(reversed(self.tables)):
            if k == 0:
                c, g = b, b * V + w
            else:
                c, g = a * V + b, (a * V + b) * V + w
            p = self._get(keys, val, g, 0.0) + self._get(ctx, gam, c, 1.0) * p
        return p

    def nbytes(self):
        return sum(t[0].nbytes + t[1].nbytes + t[2].nbytes + t[3].nbytes for t in self.tables) + self.p1.nbytes

    def entries(self):
        return [len(t[0]) for t in self.tables], [len(t[2]) for t in self.tables]


class Mix:
    """(1 - lam) * pub + lam * personal"""

    def __init__(self, pub, pers, lam):
        self.pub, self.pers, self.lam = pub, pers, lam
        self.order = max(pub.order, pers.order)

    def prob(self, a, b, w):
        return (1 - self.lam) * self.pub.prob(a, b, w) + self.lam * self.pers.prob(a, b, w)

    def nbytes(self):
        return self.pub.nbytes() + self.pers.nbytes()
