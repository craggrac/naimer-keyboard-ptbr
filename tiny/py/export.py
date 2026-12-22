#!/usr/bin/env python3
"""Writes naimer.bin: the column encoder (int8) + the public word n-gram, vocabulary and lexicon, for tiny/*.swift.

    ~/.cache/naimer-tiny/venv/bin/python tiny/py/export.py RUN_DIR_OR_MODEL_PT [--out tiny/naimer.bin]

RUN is a training run of research/tiny (model.pt holds {'size', 'model'}). Only public text goes in (pub.py); the public
part is built once and kept in ~/.cache/naimer-tiny/phase2/lm-pub.npz.

File layout, little-endian, every section 16-byte aligned:

    'NAIMRTNY' | u32 version | u32 count | count x (8-byte tag, u64 offset, u64 size)

    meta    JSON: network shape, tensor table, the column readings, decoding weights, sizes
    tens    tensors: int8 weights with one f32 scale per output row (weight = q * scale), f32 biases and layer norms;
            a model with the edits heads (tiny/noisy, meta "edits") has one more row in out (a key typed twice) and
            ins (each character missed right before a position, then none missed)
    voff    u32[V+1] / vstr: the vocabulary, token i = vstr[voff[i]:voff[i+1]] (UTF-8); ids 4.. sorted by code point
    uni     u16[V]  q of the public unigram p1 (KN continuation mixed with the frequency list)
    boff    u32[V+1] / bw u32[n2] / bq u16[n2]: bigrams by history word b: the words w after b and q of the discounted
            P(w | b); bg u16[V] q of b's backoff weight (q 0 = 1 for a history never seen)
    tctx    u64[n3c] sorted trigram histories a*V+b / toff u32[n3c+1] / tg u16[n3c] backoff / tw u32[n3] / tq u16[n3]
    lhash   u64[G] sorted FNV-1a 64 of each column code / loff u32[G+1] / lids u32[NL]: the words of that code,
            commonest first; lbits u8[(V+7)/8]: lexicon membership by word id

q codes a probability p as round(-ln(p) * 2048) (p = exp(-q / 2048)).
"""
import argparse
import json
import os
import struct
import sys
import time

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import cols  # noqa: E402
import net  # noqa: E402
import pub  # noqa: E402
from kn import KN  # noqa: E402

QSCALE = 2048.0
LM_CACHE = os.path.join(pub.CACHE, 'phase2', 'lm-pub.npz')
VERSION = 1

# decoding weights picked by nested cross-validation of this engine on the personal folds (eval_private.py --grid:
# alpha 0.15-0.4, lam 0.85/0.93, oov -25/-30; the best over all five folds); window and cap values are the engine's own
DECODE = {
    'p3m': dict(alpha=0.15, oov=-25.0, lam=0.93, gamma=0.5),
    'f8m': dict(alpha=0.2, oov=-25.0, lam=0.85, gamma=0.5),
}
COMMON = dict(beam=32, k=4, per_word=60, cap=200, max_tokens=6, full=64, block=16, left=16, right=16, ctx_chars=32,
              rec_budget=20000)
# a model that reads slips (tiny/noisy, the edits heads): decode_edits's weights, picked on public dev lines with slips
# (tiny/noisy/tune.py): the encoder's weight in a piece read with edits, the log-cost of a word with its keys one slip
# away, the word lengths (keys) that may be read so, and how much commoner (log unigram) a word with a key beside has to
# be than one that keeps every key typed with one missed inside (TypoCorrector's overNext, 2.5)
EDITS = dict(alpha_e=0.35, kappa=-6.0, edit_min=4, edit_max=24, keep_margin=2.5)


def qlog(p):
    return np.clip(np.rint(-np.log(np.maximum(np.asarray(p, dtype=np.float64), 1e-300)) * QSCALE), 0, 65535).astype(np.uint16)


def fnv(s):
    h = 0xcbf29ce484222325
    for b in s.encode():
        h ^= b
        h = (h * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF
    return h


def build_lm(log=print):
    """the public part, from pub.build: arrays ready for the file"""
    t = time.time()
    vocab, base, base_raw_sum, idx, lex_ids, ids = pub.build(log=log)
    V = len(vocab)
    kn = KN(ids, V, 0, 1, 3, base, beta=0.5)
    (k3, v3, c3, g3), (k2, v2, c2, g2) = kn.tables
    # bigrams, by history
    b2, w2 = k2 // V, k2 % V
    boff = np.searchsorted(b2, np.arange(V + 1)).astype(np.uint32)
    bg = np.ones(V)
    bg[c2] = g2
    # trigrams, by history a*V+b
    h3, w3 = k3 // V, k3 % V
    toff = np.searchsorted(h3, np.append(c3, c3[-1] + 1)).astype(np.uint32)
    # lexicon groups by hash of the code
    codes = sorted(idx, key=fnv)
    hashes = np.array([fnv(c) for c in codes], dtype=np.uint64)
    assert len(set(hashes.tolist())) == len(hashes), 'code hash collision'
    loff = np.zeros(len(codes) + 1, dtype=np.uint32)
    lids = []
    for i, c in enumerate(codes):
        lids += idx[c]
        loff[i + 1] = len(lids)
    lbits = np.zeros((V + 7) // 8, dtype=np.uint8)
    for i in lex_ids:
        lbits[i >> 3] |= 1 << (i & 7)
    vb = [s.encode() for s in vocab.itos]
    voff = np.zeros(V + 1, dtype=np.uint32)
    voff[1:] = np.cumsum([len(b) for b in vb])
    out = dict(
        voff=voff, vstr=np.frombuffer(b''.join(vb), dtype=np.uint8),
        uni=qlog(kn.p1),
        boff=boff, bw=w2.astype(np.uint32), bq=qlog(v2), bg=qlog(bg),
        tctx=c3.astype(np.uint64), toff=toff, tg=qlog(g3), tw=w3.astype(np.uint32), tq=qlog(v3),
        lhash=hashes, loff=loff, lids=np.array(lids, dtype=np.uint32), lbits=lbits,
        # p1 of a word outside the public vocabulary (a personal word): no continuation, the base floor 0.5 / sum
        unk_floor=np.array([0.5 * 0.5 / base_raw_sum]),
        discounts=np.array(kn.discounts),
    )
    log('n-gram: %d trigrams (%d histories), %d bigrams; lexicon %d codes, %d entries; %.0f s' % (
        len(k3), len(c3), len(k2), len(codes), len(lids), time.time() - t))
    return out


def lm_arrays(rebuild=False, log=print):
    if rebuild or not os.path.exists(LM_CACHE):
        os.makedirs(os.path.dirname(LM_CACHE), exist_ok=True)
        arr = build_lm(log)
        np.savez(LM_CACHE, **arr)
    z = np.load(LM_CACHE)
    return {k: z[k] for k in z.files}


def quant_rows(w):
    """symmetric int8 per output row: (q int8, scale f32)"""
    w = np.asarray(w, dtype=np.float32)
    s = np.abs(w).max(axis=1) / 127.0
    s[s == 0] = 1.0
    q = np.clip(np.rint(w / s[:, None]), -127, 127).astype(np.int8)
    return q, s.astype(np.float32)


def load_state(path):
    import torch
    if os.path.isdir(path):
        path = os.path.join(path, 'model.pt') if os.path.exists(os.path.join(path, 'model.pt')) else os.path.join(path, 'ckpt.pt')
    ck = torch.load(path, map_location='cpu', weights_only=False)
    sd = {k: v.float().numpy() for k, v in ck['model'].items()}
    if ck.get('variant') == 'A':  # tiny/noisy/model.py Edits: the body as phase 1, out over OUT + DEL, and ins
        sd = {k[len('body.'):] if k.startswith('body.') else k: v for k, v in sd.items()}
    elif ck.get('variant'):
        raise SystemExit('export: only the edits variant (A) of tiny/noisy is read by tiny/*.swift')
    return ck['size'], sd


def tensors(size, sd):
    """[(name, dtype, array)] in file order"""
    layers, d, heads = net.SIZES[size]
    out = []

    def lin(name, key):
        q, s = quant_rows(sd[key + '.weight'])
        out.append((name + '.w', 'i8', q))
        out.append((name + '.s', 'f32', s))
        if key + '.bias' in sd:
            out.append((name + '.b', 'f32', sd[key + '.bias'].astype(np.float32)))

    lin('emb', 'emb')
    lin('pos', 'pos')
    for i in range(layers):
        p = 'blocks.%d.' % i
        for ln in ('ln1', 'ln2'):
            out.append(('%d.%s.g' % (i, ln), 'f32', sd[p + ln + '.weight']))
            out.append(('%d.%s.b' % (i, ln), 'f32', sd[p + ln + '.bias']))
        for l in ('qkv', 'proj', 'ff1', 'ff2'):
            lin('%d.%s' % (i, l), p + l)
    out.append(('ln.g', 'f32', sd['ln.weight']))
    out.append(('ln.b', 'f32', sd['ln.bias']))
    lin('out', 'out')
    if 'ins.weight' in sd:
        lin('ins', 'ins')
    return out


def column_tables():
    reads = []
    for k in cols.KEYS:
        for s in (False, True):
            reads.append(''.join(cols.READS[(k, s)]))
    key_of = {c: [cols.KEYS.index(k), int(cols.is_shifted(c))] for c, k in cols.KEY_OF.items()}
    upper = {}
    for k in cols.KEYS:
        for c in cols.COLUMNS[k]:
            if c.isalpha():
                upper[c] = c.upper()
    return dict(keys=cols.KEYS, reads=reads, key_of=key_of, upper=upper, out=''.join(net.OUT),
                literals=net.LITERALS, in_v=net.IN_V, no_word_after=',.;:?<>')


def write(path, meta, sections):
    """sections: [(tag, bytes)]"""
    tags = [('meta', json.dumps(meta, ensure_ascii=False).encode())] + sections
    head = 16 + 24 * len(tags)
    off = (head + 15) // 16 * 16
    table, blobs = [], []
    for tag, b in tags:
        table.append(struct.pack('<8sQQ', tag.encode(), off, len(b)))
        pad = (-len(b)) % 16
        blobs.append(b + b'\0' * pad)
        off += len(b) + pad
    with open(path + '.tmp', 'wb') as f:
        f.write(b'NAIMRTNY' + struct.pack('<II', VERSION, len(tags)) + b''.join(table))
        f.write(b'\0' * ((-head) % 16))
        for b in blobs:
            f.write(b)
    os.replace(path + '.tmp', path)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('run', help='a run directory (model.pt) or a name under ~/.cache/naimer-tiny/runs')
    ap.add_argument('--out', default=os.path.join(os.path.dirname(HERE), 'naimer.bin'))
    ap.add_argument('--rebuild-lm', action='store_true')
    ap.add_argument('--set', default='', help='decoding weights over the defaults, e.g. alpha=0.3,full=48')
    a = ap.parse_args()
    run = a.run if os.path.exists(a.run) else os.path.join(pub.CACHE, 'runs', a.run)
    name = os.path.basename(os.path.normpath(run))
    size, sd = load_state(run)
    layers, d, heads = net.SIZES[size]
    lm = lm_arrays(a.rebuild_lm)
    blob, table, off = [], {}, 0
    for n, dt, arr in tensors(size, sd):
        b = np.ascontiguousarray(arr).tobytes()
        table[n] = [dt, list(arr.shape), off]
        pad = (-len(b)) % 16
        blob.append(b + b'\0' * pad)
        off += len(b) + pad
    edits = 'ins.weight' in sd
    dec = dict(COMMON, **DECODE.get(name, DECODE['f8m']), **(EDITS if edits else {}))
    for kv in filter(None, a.set.split(',')):
        k, v = kv.split('=')
        dec[k] = type(dec[k])(float(v)) if isinstance(dec[k], (int, float)) else v
    V = len(lm['voff']) - 1
    meta = dict(version=VERSION, model=name, size=size, layers=layers, d=d, heads=heads,
                max_len=int(sd['pos.weight'].shape[0]), params=int(sum(v.size for v in sd.values())),
                tensors=table, decode=dec, vocab=V, qscale=QSCALE, unk_floor=float(lm['unk_floor'][0]),
                specials=[pub.BOS, pub.EOS, pub.UNK, pub.NUM], **column_tables())
    if edits:
        # out has one more row (DEL, a key typed twice) and ins (NONE, then the characters missed) as many
        assert sd['out.weight'].shape[0] == len(net.OUT) + 1 == sd['ins.weight'].shape[0]
        meta['edits'] = dict(ncls=len(net.OUT) + 1, dele=len(net.OUT), none=len(net.OUT))
    secs = [('tens', b''.join(blob))]
    for tag in ('voff', 'vstr', 'uni', 'boff', 'bw', 'bq', 'bg', 'tctx', 'toff', 'tg', 'tw', 'tq',
                'lhash', 'loff', 'lids', 'lbits'):
        secs.append((tag, np.ascontiguousarray(lm[tag]).tobytes()))
    os.makedirs(os.path.dirname(os.path.abspath(a.out)), exist_ok=True)
    write(a.out, meta, secs)
    sizes = {t: len(b) for t, b in secs}
    print(json.dumps(dict(out=a.out, model=name, bytes=os.path.getsize(a.out), net_bytes=sizes['tens'],
                          lm_bytes=sum(v for k, v in sizes.items() if k != 'tens'), vocab=V,
                          trigrams=len(lm['tw']), bigrams=len(lm['bw']), decode=dec)))


if __name__ == '__main__':
    main()
