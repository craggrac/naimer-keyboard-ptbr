"""Reference reader of naimer.bin in numpy: the same decoding as tiny/*.swift, step by step, for the parity tests.

    decode(model, keys, context, personal) -> text

keys is the compact column form (cols.compact: a key is its home letter, upper case when shifted; spaces and literal
characters as they are). context is clear text right before; personal a list of phrases the n-gram learns from.

1. The encoder reads context tail + keys (net_logp: windows, see runs()) and gives each key's readings a log-probability.
2. Each space-separated piece gets its readings: lexicon words of its column code (personal words first), punctuation,
   literals, and the encoder's 4 best spellings (words the lexicon lacks cost `oov`).
3. A beam over the pieces scores alpha * encoder + log P(token | two before) under (1 - lam) public + lam personal KN,
   the history starting from the context's last two tokens.

    decode_edits(model, keys, context, personal, closed) -> (text, edits, open)

A model with the edits heads (tiny/noisy) also reads slips of the thumb: each closed word of edit_min..edit_max keys
gets, besides its readings, the lexicon's words whose keys are one slip away (a key beside, missed, typed twice, two
swapped), every reading of it scored by its best alignment with the heads (align) times alpha_e, the words one slip
away paying kappa more (and what the place of the touches says of a key beside); a second beam over the pieces says
which words were typed with a slip, and a third, without the words a slip away, how much likelier that is. The text is
decode's.
"""
import os
import struct
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from kn import KN  # noqa: E402
from pub import TOKEN, lm_tokens, mark  # noqa: E402

BOS, EOS, UNK, NUM = 0, 1, 2, 3
M = 1 << 21  # id multiplier of the n-gram keys here (above any vocabulary + personal words)
ERF_A = [-2.72614225801306e-10, 2.77068142495902e-08, -2.10102402082508e-06, -5.69250639462346e-05,
         -7.34990630326855e-04, -2.95459980854025e-03, -1.60960333262415e-02]
ERF_B = [-1.45660718464996e-05, -2.13374055278905e-04, -1.68282697438203e-03, -7.37332916720468e-03,
         -1.42647390514189e-02]


def fast_erf(x):
    x = np.clip(x, np.float32(-4), np.float32(4)).astype(np.float32)
    x2 = x * x
    p = np.full_like(x, ERF_A[0])
    for c in ERF_A[1:]:
        p = p * x2 + np.float32(c)
    p = p * x
    q = np.full_like(x, ERF_B[0])
    for c in ERF_B[1:]:
        q = q * x2 + np.float32(c)
    return p / q


class Model:
    def __init__(self, path):
        raw = open(path, 'rb').read()
        assert raw[:8] == b'NAIMRTNY'
        ver, n = struct.unpack_from('<II', raw, 8)
        self.sec = {}
        for i in range(n):
            tag, off, size = struct.unpack_from('<8sQQ', raw, 16 + 24 * i)
            self.sec[tag.rstrip(b'\0').decode()] = raw[off:off + size]
        import json
        m = self.meta = json.loads(self.sec['meta'])
        self.dec = m['decode']
        self.V = m['vocab']
        a = lambda t, dt: np.frombuffer(self.sec[t], dtype=dt)
        self.voff, self.vstr = a('voff', np.uint32), self.sec['vstr']
        self.itos = [self.vstr[self.voff[i]:self.voff[i + 1]].decode() for i in range(self.V)]
        self.stoi = {t: i for i, t in enumerate(self.itos)}
        dq = lambda q: np.exp(-q.astype(np.float64) / m['qscale'])
        self.p1 = dq(a('uni', np.uint16))
        boff, bw, bq, bg = a('boff', np.uint32), a('bw', np.uint32), a('bq', np.uint16), a('bg', np.uint16)
        b = np.repeat(np.arange(self.V, dtype=np.int64), np.diff(boff.astype(np.int64)))
        self.k2, self.v2 = b * M + bw.astype(np.int64), dq(bq)
        self.g2 = dq(bg)
        tctx, toff, tg, tw, tq = a('tctx', np.uint64).astype(np.int64), a('toff', np.uint32), a('tg', np.uint16), a('tw', np.uint32), a('tq', np.uint16)
        ca, cb = tctx // self.V, tctx % self.V
        self.c3 = ca * M + cb
        self.g3 = dq(tg)
        h = np.repeat(self.c3, np.diff(toff.astype(np.int64)))
        self.k3, self.v3 = h * M + tw.astype(np.int64), dq(tq)
        lhash, loff, lids = a('lhash', np.uint64), a('loff', np.uint32), a('lids', np.uint32)
        self.lex = {int(h): lids[loff[i]:loff[i + 1]].astype(np.int64).tolist() for i, h in enumerate(lhash)}
        bits = a('lbits', np.uint8)
        self.is_lex = np.unpackbits(bits, bitorder='little')[:self.V].astype(bool)
        # network
        self.keys = m['keys']
        self.reads = m['reads']
        self.out = m['out']
        self.out_id = {c: i for i, c in enumerate(self.out)}
        self.key_of = {c: tuple(v) for c, v in m['key_of'].items()}
        self.upper = m['upper']
        tens = self.sec['tens']
        self.t = {}
        for name, (dt, shape, off) in m['tensors'].items():
            np_dt = np.int8 if dt == 'i8' else np.float32
            cnt = int(np.prod(shape))
            self.t[name] = np.frombuffer(tens, dtype=np_dt, count=cnt, offset=off).reshape(shape)
        self.W = {}
        for name in m['tensors']:
            if name.endswith('.w'):
                base = name[:-2]
                self.W[base] = (self.t[name].astype(np.float32) * self.t[base + '.s'][:, None]).astype(np.float32)
        self.mask = np.zeros((m['in_v'], len(self.out)), dtype=bool)
        for k in range(len(self.keys)):
            for s in (0, 1):
                for c in self.reads[2 * k + s]:
                    self.mask[2 + 2 * k + s, self.out_id[c]] = True

    # ---- text ----
    def code(self, word):
        try:
            return ''.join(self.keys[self.key_of[c][0]] for c in word)
        except KeyError:
            return None

    def key_positions(self, keys):
        out = []
        for ch in keys:
            if ch == ' ':
                out.append(' ')
            elif ch in self.keys:
                out.append((self.keys.index(ch), 0))
            elif ch.lower() in self.keys and ch.isupper():
                out.append((self.keys.index(ch.lower()), 1))
            else:
                out.append(ch)
        return out

    def text_positions(self, text):
        out = []
        for ch in text:
            if ch == ' ':
                out.append(' ')
            elif ch in self.key_of:
                out.append(self.key_of[ch])
            else:
                out.append(ch)
        return out

    def in_id(self, p):
        if p == ' ':
            return 1
        if isinstance(p, tuple):
            return 2 + 2 * p[0] + p[1]
        i = self.meta['literals'].find(p)
        return 2 + 2 * len(self.keys) + i if i >= 0 else self.meta['in_v'] - 1

    # ---- network ----
    def hidden(self, ids):
        """the encoder's last layer-normed states [L, d]"""
        m = self.meta
        d, H = m['d'], m['heads']
        dh = d // H
        L = len(ids)
        x = self.W['emb'][ids] + self.W['pos'][:L]

        def ln(x, g, b):
            mu = x.mean(-1, keepdims=True)
            var = ((x - mu) ** 2).mean(-1, keepdims=True)
            return ((x - mu) / np.sqrt(var + np.float32(1e-5)) * g + b).astype(np.float32)

        def lin(x, n):
            return (x @ self.W[n].T + self.t[n + '.b']).astype(np.float32)

        for i in range(m['layers']):
            h = ln(x, self.t['%d.ln1.g' % i], self.t['%d.ln1.b' % i])
            qkv = lin(h, '%d.qkv' % i)
            q, k, v = (qkv[:, j * d:(j + 1) * d].reshape(L, H, dh).transpose(1, 0, 2) for j in range(3))
            s = (q @ k.transpose(0, 2, 1)) / np.float32(np.sqrt(dh))
            s = np.exp(s - s.max(-1, keepdims=True))
            s = s / s.sum(-1, keepdims=True)
            att = (s @ v).transpose(1, 0, 2).reshape(L, d)
            x = x + lin(att, '%d.proj' % i)
            h = ln(x, self.t['%d.ln2.g' % i], self.t['%d.ln2.b' % i])
            f = lin(h, '%d.ff1' % i)
            f = (np.float32(0.5) * f * (np.float32(1) + fast_erf(f * np.float32(0.7071067811865476)))).astype(np.float32)
            x = x + lin(f, '%d.ff2' % i)
        return ln(x, self.t['ln.g'], self.t['ln.b'])

    def _lin(self, x, n):
        return (x @ self.W[n].T + self.t[n + '.b']).astype(np.float32)

    def forward(self, ids):
        """log-probabilities [L, len(out)] (disallowed readings -1e4)"""
        return self.readings(ids, self._lin(self.hidden(ids), 'out')[:, :len(self.out)])

    def forward_edits(self, ids):
        """(readings as forward, sub [L, ncls], ins [L, ncls]): the edits heads' log-softmax over every class"""
        x = self.hidden(ids)
        so, io = self._lin(x, 'out'), self._lin(x, 'ins')

        def lsm(v):
            v = v.astype(np.float64)
            mx = v.max(-1, keepdims=True)
            return (v - (np.log(np.exp(v - mx).sum(-1, keepdims=True)) + mx)).astype(np.float32)

        return self.readings(ids, so[:, :len(self.out)]), lsm(so), lsm(io)

    def readings(self, ids, lg):
        mk = self.mask[ids]
        lg = np.where(mk, lg, -np.inf)
        mx = lg.max(-1, keepdims=True)
        mx = np.where(np.isfinite(mx), mx, 0)
        with np.errstate(divide="ignore", invalid="ignore"):
            lse = np.log(np.exp(lg - mx).sum(-1, keepdims=True)) + mx
            lg = lg - lse
        return np.where(mk, lg, -1e4).astype(np.float32)

    def encoder_input(self, keys, context):
        """(key positions, the encoder's positions: context tail [+ space] + keys, where the keys start, last line)"""
        line = context.replace('\r', '\n').split('\n')[-1]
        tail = line
        if len(tail) > self.dec['ctx_chars']:
            st = len(line) - self.dec['ctx_chars']
            if line[st - 1] != ' ':
                j = line.find(' ', st)
                if j >= 0:
                    st = j + 1
            tail = line[st:]
        kp = self.key_positions(keys)
        S = self.text_positions(tail)
        if S and S[-1] != ' ' and kp and kp[0] != ' ':
            S.append(' ')
        return kp, S + kp, len(S), line

    def runs(self, S, c0):
        """[(window start, window end, first output, end of output)] the encoder reads for positions c0.. of S"""
        dc = self.dec
        n = len(S)
        F, B, P, R = dc['full'], dc['block'], dc['left'], dc['right']

        def ws(x):
            x = max(0, x)
            for q in range(x, max(x - 16, 0) - 1, -1):
                if q == 0 or S[q - 1] == ' ':
                    return q
            return x

        if n <= F:
            return [(0, n, c0, n)]
        kc = max(0, (n - R) // B)
        t0 = kc * B
        out = []
        for k in range(kc):
            lo, hi = k * B, (k + 1) * B
            if hi <= c0:
                continue
            out.append((ws(lo - P), hi + R, max(lo, c0), hi))
        out.append((ws(t0 - P), n, max(t0, c0), n))
        return out

    def net_logp(self, S, c0, edits=False):
        """the readings' log p of positions c0.. of S; edits: also the edits heads' (sub, ins), every class"""
        ids = np.array([self.in_id(p) for p in S], dtype=np.int64)
        lp = np.full((len(S) - c0, len(self.out)), -1e4, dtype=np.float32)
        nc = self.meta['edits']['ncls'] if edits else 0
        sub = np.zeros((len(S) - c0, nc), dtype=np.float32)
        ins = np.zeros((len(S) - c0, nc), dtype=np.float32)
        for a, b, o0, o1 in self.runs(S, c0):
            if o1 <= o0:
                continue
            a = min(o0, max(a, b - self.meta['max_len']))
            if edits:
                r, rs, ri = self.forward_edits(ids[a:b])
                sub[o0 - c0:o1 - c0] = rs[o0 - a:o1 - a]
                ins[o0 - c0:o1 - c0] = ri[o0 - a:o1 - a]
            else:
                r = self.forward(ids[a:b])
            lp[o0 - c0:o1 - c0] = r[o0 - a:o1 - a]
        return (lp, sub, ins) if edits else lp

    # ---- n-gram ----
    def personal(self, lines):
        """the personal side: token ids (personal words past V), its KN, its lexicon"""
        ids, new = {}, []
        cnt = {}
        seqs = []
        for l in lines:
            s = [0, 0]
            for t in lm_tokens(l):
                i = self.stoi.get(t)
                if i is None:
                    i = ids.get(t)
                    if i is None:
                        i = ids[t] = self.V + len(new)
                        new.append(t)
                s.append(i)
                if t.isalpha():
                    cnt[t] = cnt.get(t, 0) + 1
            seqs += s + [1]
        Vp = self.V + len(new)
        base = np.concatenate([self.p1, np.full(len(new), self.meta['unk_floor'])])
        kn = KN(np.array(seqs, dtype=np.int64), Vp, 0, 1, 3, base, beta=0.5)
        order = {}
        for t in cnt:  # dict order = first appearance
            order[t] = len(order)
        lex = {}
        for t in sorted(cnt, key=lambda t: (-cnt[t], order[t])):
            c = self.code(t)
            if c is not None:
                lex.setdefault(c, []).append(self.stoi.get(t, ids.get(t)))
        return dict(ids=ids, new=new, Vp=Vp, kn=kn, lex=lex, words=set(cnt), base=base)

    def pub_prob(self, a, b, w):
        V = self.V
        p = np.where(w < V, self.p1[np.minimum(w, V - 1)], self.meta['unk_floor'])
        p = self._get(self.k2, self.v2, b * M + w, 0.0) + np.where(b < V, self.g2[np.minimum(b, V - 1)], 1.0) * p
        p = self._get(self.k3, self.v3, (a * M + b) * M + w, 0.0) + self._get(self.c3, self.g3, a * M + b, 1.0) * p
        return p

    @staticmethod
    def _get(keys, vals, q, default):
        i = np.searchsorted(keys, q)
        i = np.minimum(i, len(keys) - 1)
        return np.where(keys[i] == q, vals[i], default)


class Decoder:
    def __init__(self, model):
        self.m = model
        self._pers_key = None

    def setup_personal(self, personal):
        key = tuple(personal)
        if key != self._pers_key:
            self._pers_key = key
            self.P = self.m.personal(personal) if personal else None

    def tok_id(self, t):
        i = self.m.stoi.get(t)
        if i is None and self.P:
            i = self.P['ids'].get(t)
        return UNK if i is None else i

    def prob(self, a, b, w):
        lam = self.m.dec['lam']
        p = self.m.pub_prob(a, b, w)
        if self.P:
            p = (1 - lam) * p + lam * self.P['kn'].prob(a, b, w)
        return p

    def logp1(self, i):
        m = self.m
        pu = m.p1[i] if i < m.V else m.meta['unk_floor']
        if self.P:
            return float(np.log((1 - m.dec['lam']) * pu + m.dec['lam'] * self.P['kn'].p1[i]))
        return float(np.log(pu))

    def is_word(self, w):
        i = self.m.stoi.get(w)
        return (i is not None and self.m.is_lex[i]) or bool(self.P and w in self.P['words'])

    def lookup(self, code):
        m = self.m
        h = 0xcbf29ce484222325
        for c in code.encode():
            h ^= c
            h = (h * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF
        pub = m.lex.get(h, [])
        mine = self.P['lex'].get(code, []) if self.P else []
        if mine:
            s = set(mine)
            pub = mine + [i for i in pub if i not in s]
        return pub[:m.dec['per_word']]

    def word_text(self, i):
        m = self.m
        return m.itos[i] if i < m.V else self.P['new'][i - m.V]

    def candidates(self, pos):
        """[(token ids, text)] of one piece, the cap likeliest by unigram (decode.candidates)"""
        m = self.m
        L = len(pos)
        out = []
        budget = [m.dec['rec_budget']]
        nwa = set(m.meta['no_word_after'])

        def rec(i, prev, toks, text, score):
            budget[0] -= 1
            if budget[0] < 0 or len(toks) > m.dec['max_tokens']:
                return
            if i == L:
                out.append((score, toks, text))
                return
            p = pos[i]
            if isinstance(p, str):
                j = i
                while j < L and isinstance(pos[j], str):
                    j += 1
                lit = ''.join(pos[i:j])
                ids = [self.tok_id(mark('<num>' if t.isdigit() else t.lower(), i > 0 or n > 0))
                       for n, t in enumerate(TOKEN.findall(lit))]
                rec(j, 'l', toks + ids, text + lit, score)
                return
            for ch in m.reads[2 * p[0] + p[1]]:
                if ch.isalpha():
                    continue
                k = self.tok_id(mark(ch, i > 0))
                rec(i + 1, ch, toks + [k], text + ch, score + self.logp1(k))
            if prev == 'w' or prev in nwa:
                return
            code = ''
            for j in range(i + 1, L + 1):
                q = pos[j - 1]
                if isinstance(q, str):
                    break
                code += m.keys[q[0]]
                for w in self.lookup(code):
                    wt = self.word_text(w)
                    cased = ''.join(m.upper.get(c, c) if pp[1] else c for c, pp in zip(wt, pos[i:j]))
                    rec(j, 'w', toks + [w], text + cased, score + self.logp1(w))

        rec(0, '', [], '', 0.0)
        if not out:
            return None
        out.sort(key=lambda x: -x[0])
        seen, res = set(), []
        for s, t, x in out:
            if x not in seen:
                seen.add(x)
                res.append((tuple(t), x))
                if len(res) >= m.dec['cap']:
                    break
        return res

    def nn_score(self, text, lp):
        s = 0.0
        for j, c in enumerate(text):
            i = self.m.out_id.get(c)
            if i is not None and lp[j, i] > -1e3:
                s += float(lp[j, i])
        return s

    def spellings(self, pos, lp, k):
        m = self.m
        beams = [('', 0.0)]
        for j, p in enumerate(pos):
            if isinstance(p, str):
                beams = [(t + p, s) for t, s in beams]
                continue
            opts = [(c, float(lp[j, m.out_id[c]])) for c in m.reads[2 * p[0] + p[1]]]
            beams = sorted(((t + c, s + v) for t, s in beams for c, v in opts), key=lambda x: -x[1])[:k]
        return [t for t, _ in beams]

    def piece_cands(self, pos, lp):
        """[(token ids, text, extra score)] (phase1.piece_cands + decode_nn's extra)"""
        dc = self.m.dec
        return [(t, x, dc['alpha'] * nn + dc['gamma'] * db) for t, x, nn, db in self.piece_parts(pos, lp)]

    def piece_parts(self, pos, lp):
        """[(token ids, text, encoder score, doubt)]: the readings of a piece and the two parts of their extra score"""
        m = self.m
        dc = m.dec
        cs = self.candidates(pos) or []
        out = [(t, x, self.nn_score(x, lp), 0.0) for t, x in cs]
        doubt = -max((c[2] for c in out), default=0.0)
        seen = {x for _, x, *_ in out}
        nwa = set(m.meta['no_word_after'])
        for x in self.spellings(pos, lp, dc['k']):
            if x in seen:
                continue
            pcs = TOKEN.findall(x)
            if any(a in nwa and b.isalpha() for a, b in zip(pcs, pcs[1:])):
                continue
            toks = []
            n_oov = 0
            for i, t in enumerate(pcs):
                tok = mark('<num>' if t.isdigit() else t.lower(), i > 0)
                k = self.tok_id(tok)
                if t.isalpha() and not self.is_word(t.lower()):
                    k = UNK
                    n_oov += 1
                toks.append(k)
            out.append((tuple(toks), x, self.nn_score(x, lp), doubt if n_oov else 0.0))
            seen.add(x)
        if not out:
            x = self.spellings(pos, lp, 1)[0]
            out = [((UNK,), x, self.nn_score(x, lp), 0.0)]
        return out

    def history(self, line):
        toks = lm_tokens(line)
        ids = [self.tok_id(t) for t in toks[-2:]]
        return ([BOS, BOS] + ids)[-2:]

    @staticmethod
    def split(kp):
        """the pieces between spaces: [(offset, positions)]"""
        pcs, cur, o = [], [], 0
        for j, p in enumerate(kp):
            if p == ' ':
                pcs.append((o, cur))
                cur, o = [], j + 1
            else:
                cur.append(p)
        pcs.append((o, cur))
        return pcs

    def beam(self, all_cs, line):
        """the index of the chosen reading of each piece, and the score of them all: the beam over the pieces' readings
        [(toks, text, extra)]"""
        dc = self.m.dec
        a0, b0 = self.history(line)
        A = np.array([a0], dtype=np.int64)
        B = np.array([b0], dtype=np.int64)
        Sc = np.zeros(1)
        chosen = [[]]
        for cs in all_cs:
            H, C = len(Sc), len(cs)
            T = max(len(t) for t, *_ in cs)
            tok = np.full((C, T), -1, dtype=np.int64)
            for i, (t, *_) in enumerate(cs):
                tok[i, :len(t)] = t
            extra = np.array([e for _, _, e in cs])
            a = np.repeat(A, C)
            b = np.repeat(B, C)
            s = np.repeat(Sc, C) + np.tile(extra, H)
            tk = np.tile(tok, (H, 1))
            for t in range(T):
                w = tk[:, t]
                ok = w >= 0
                ww = np.where(ok, w, 0)
                p = np.log(np.maximum(self.prob(a, b, ww), 1e-30))
                p = np.where(ww == UNK, dc['oov'], p)
                s = s + np.where(ok, p, 0.0)
                a, b = np.where(ok, b, a), np.where(ok, ww, b)
            order = np.argsort(-s, kind='stable')
            state = (a * M + b)[order]
            _, first = np.unique(state, return_index=True)
            keep = order[np.sort(first)][:dc['beam']]
            A, B, Sc = a[keep], b[keep], s[keep]
            chosen = [chosen[k // C] + [k % C] for k in keep]
        Sc = Sc + np.log(np.maximum(self.prob(A, B, np.ones_like(A)), 1e-30))
        best = int(np.argmax(Sc))
        return chosen[best], float(Sc[best])

    def decode(self, keys, context='', personal=()):
        self.setup_personal(list(personal))
        kp, S, c0, line = self.m.encoder_input(keys, context)
        if not any(isinstance(p, tuple) for p in kp):
            return keys
        lp = self.m.net_logp(S, c0)
        all_cs = [self.piece_cands(pos, lp[off:off + len(pos)]) for off, pos in self.split(kp)]
        return ' '.join(cs[c][1] for cs, c in zip(all_cs, self.beam(all_cs, line)[0]))

    # ---- slips: the edits heads ----
    def align(self, text, sub, ins):
        """the best log p of reading text from the keys of sub [n, ncls] with ins [n + 1, ncls] (the last row: the
        position after the keys; without it the word is still open, and nothing is said of what follows): before each key at most one character missed, then the key reads the next character
        or none (typed twice); after the keys, nothing missed or the last character. None if text has a character the
        heads do not know."""
        e = self.m.meta['edits']
        NONE, DEL = e['none'], e['dele']
        c = [self.m.out_id.get(ch) for ch in text]
        if None in c:
            return None
        n, m = sub.shape[0], len(c)
        NEG = -1e300
        D = np.full((n + 1, m + 1), NEG)
        D[0, 0] = 0.0
        for i in range(n):
            for j in range(m + 1):
                d = D[i, j]
                if d == NEG:
                    continue
                for lp, jj in ((float(ins[i, NONE]), j),) + (((float(ins[i, c[j]]), j + 1),) if j < m else ()):
                    if jj < m:
                        v = d + lp + float(sub[i, c[jj]])
                        if v > D[i + 1, jj + 1]:
                            D[i + 1, jj + 1] = v
                    v = d + lp + float(sub[i, DEL])
                    if v > D[i + 1, jj]:
                        D[i + 1, jj] = v
        if ins.shape[0] == n:
            return D[n, m] if D[n, m] != NEG else None
        best = NEG
        if D[n, m] != NEG:
            best = D[n, m] + float(ins[n, NONE])
        if m >= 1 and D[n, m - 1] != NEG:
            best = max(best, D[n, m - 1] + float(ins[n, c[m - 1]]))
        return best if best != NEG else None

    def meant_codes(self, typed):
        """the codes one slip away that typing could have turned into `typed`, in a fixed order: (code, kind)"""
        K = self.m.keys
        out, seen = [], {typed}

        def add(c, kind):
            if c not in seen:
                seen.add(c)
                out.append((c, kind))

        n = len(typed)
        for i in range(n):
            k = K.index(typed[i])
            for d in (-1, 1):
                if 0 <= k + d < len(K):
                    add(typed[:i] + K[k + d] + typed[i + 1:], 'beside')
            if i + 1 < n and typed[i] != typed[i + 1]:
                add(typed[:i] + typed[i + 1] + typed[i] + typed[i + 2:], 'swapped')
            if i > 0 and typed[i] == typed[i - 1]:
                add(typed[:i] + typed[i + 1:], 'repeated')
        for i in range(n + 1):
            for k in K:
                add(typed[:i] + k + typed[i:], 'missed')
        return out

    @staticmethod
    def word_of(pos):
        """(keys of the word, the marks typed exactly after it) of a piece that is a word, maybe closed by marks; None
        otherwise"""
        n = 0
        while n < len(pos) and isinstance(pos[n], tuple):
            n += 1
        tail = pos[n:]
        if any(not isinstance(p, str) or p.isalnum() for p in tail):
            return None
        return n, ''.join(tail)

    def edit_cands(self, pos, sub, ins, touches):
        """words of the lexicon (and personal) whose keys are one slip away from the piece's word: [(toks, text,
        meant keys, align, touch, beside, keeps)], or None if it has a Shift past its first key; sub and ins: the word's
        rows (ins one more, or as many while the word is open); touches: its keys' (left, right), None for one not
        known, or empty when none is"""
        m = self.m
        n, tail = self.word_of(pos)
        if any(p[1] for p in pos[1:n]):
            return None
        typed = ''.join(m.keys[p[0]] for p in pos[:n])
        shift = pos[0][1]
        ttoks = tuple(self.tok_id(mark('<num>' if t.isdigit() else t.lower(), True)) for t in TOKEN.findall(tail))
        out = []
        for code, kind in self.meant_codes(typed):
            # keeps: every key typed, in order, and one missed inside (TypoCorrector.keeps)
            keeps = kind == 'missed' and code[0] == typed[0] and code[-1] == typed[-1]
            touch = 0.0
            if kind == 'beside' and touches:
                at = next(i for i in range(n) if code[i] != typed[i])
                if touches[at]:
                    touch = touches[at][0 if m.keys.index(code[at]) < m.keys.index(typed[at]) else 1]
            for w in self.lookup(code):
                wt = self.word_text(w)
                if len(wt) != len(code) or not wt.isalpha():
                    continue
                text = (m.upper.get(wt[0], wt[0]) + wt[1:]) if shift else wt
                sc = self.align(text, sub, ins)
                if sc is None:
                    continue
                out.append(((w,) + ttoks, text + tail, code[0].upper() + code[1:] if shift else code, sc, touch,
                            kind == 'beside', keeps))
        return out

    def decode_edits(self, keys, context='', personal=(), closed=False, start=0, touches=()):
        """(text, edits, open): text as decode reads the keys typed; edits [(start, end, meant keys, text, margin, touch)]
        for the words (closed by a space or marks typed exactly after them, or `closed`: the keys end a word; from key
        `start` on, the words before it read as typed) the edits heads and the n-gram read as a word one slip away, the
        keys start..end of `keys` meant to be `meant keys`, margin the log by which the line beats the best one with that
        word as typed; open: the word a slip away the one still open at the end would be if it were closed now, or None"""
        m = self.m
        dc = m.dec
        self.setup_personal(list(personal))
        add = closed and keys and keys[-1] != ' '
        k2 = keys + ' ' if add else keys
        kp, S, c0, line = m.encoder_input(k2, context)
        if not any(isinstance(p, tuple) for p in kp):
            return keys, [], None
        lp, sub, ins = m.net_logp(S, c0, edits=True)
        pcs = self.split(kp)
        parts = [self.piece_parts(pos, lp[off:off + len(pos)]) for off, pos in pcs]
        clean = [[(t, x, dc['alpha'] * nn + dc['gamma'] * db) for t, x, nn, db in ps] for ps in parts]
        # the text is decode's: with the space only the edits assume after the last word, the keys read differently
        text = self.decode(keys, context, personal) if add else \
            ' '.join(cs[c][1] for cs, c in zip(clean, self.beam(clean, line)[0]))
        # each piece's readings, and after them the words one slip away
        mixed, slips, tails, last = list(clean), [[] for _ in pcs], [0] * len(pcs), None
        for i, ((off, pos), cs, ps) in enumerate(zip(pcs, clean, parts)):
            wt = self.word_of(pos) if off >= start else None
            if not wt or not dc['edit_min'] <= wt[0] <= dc['edit_max']:
                continue
            n, tail = wt
            # closed by a space after it, or by the marks right after it
            is_open = not tail and off + len(pos) == len(kp)
            its, before = sub[off:off + n], ins[off:off + n + (not is_open)]
            ec = self.edit_cands(pos, its, before, touches[off:off + n])
            if ec is None:
                continue
            # the piece read with the edits heads: every reading by the alignment of its word, the words one slip away
            # too
            row = []
            for (t, x, e), (_, _, _, db) in zip(cs, ps):
                al = self.align(x[:n], its, before) if x[n:] == tail else None
                row.append((t, x, e) if al is None else (t, x, dc['alpha_e'] * al + dc['gamma'] * db))
            seen = {x for _, x, _ in cs}
            for c in ec:
                if c[1] not in seen:
                    seen.add(c[1])
                    row.append((c[0], c[1], dc['alpha_e'] * c[3] + dc['kappa'] + c[4]))
                    slips[i].append(c)
            mixed[i], tails[i] = row, len(tail)
            if is_open:
                last = i

        def chosen(path, i):
            """the word a slip away chosen for piece i"""
            if path[i] < len(clean[i]):
                return None
            c = slips[i][path[i] - len(clean[i])]
            # a key beside: only if far commoner than any word that keeps every key typed, one missed inside
            # (TypoCorrector.overKept: the trigram knows few words after the ones before)
            kept = [self.logp1(x[0][0]) for x in slips[i] if x[6]]
            return None if c[5] and kept and self.logp1(c[0][0]) - max(kept) + c[4] < dc['keep_margin'] else c

        word = None
        if last is not None:
            now = list(clean)  # the other words as typed: they were looked at when they closed
            now[last] = mixed[last]
            c = chosen(self.beam(now, line)[0], last)
            word = c and c[1]
            mixed[last], slips[last] = clean[last], []
        if not any(slips):
            return text, [], word
        path, score = self.beam(mixed, line)
        edits = []
        for i, (off, pos) in enumerate(pcs):
            c = chosen(path, i)
            if c is None:
                continue
            typed = list(mixed)  # the same line with this word as typed
            typed[i] = mixed[i][:len(clean[i])]
            n = len(pos) - tails[i]  # the marks after the word stay
            edits.append((off, off + n, c[2], c[1][:len(c[1]) - tails[i]], score - self.beam(typed, line)[1], c[4]))
        return text, edits, word
