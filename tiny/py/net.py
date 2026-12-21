"""The phase-1 character encoder over the ten columns: what goes in, what comes out, and the network.

Input, one id per typed position (cols.positions): 0 pad, 1 space, 2 + 2*column + shift for a key, then the literal
characters (typed as they are: digits, - ( ) ...), and one id for any other literal. The encoder reads the whole line
at once (attention both ways), so a later key can change an earlier reading.

Output, at every key position: one of the readings of that column with that shift (cols.READS, accents included), a
softmax over OUT masked to those readings. Spaces and literals are given, not predicted (target -100).
"""
import math

import numpy as np

import cols

PAD, SPACE = 0, 1
KEY0 = 2
LITERALS = '0123456789-!@#$%&*()_+=[]{}\\|`~^'
IN_V = KEY0 + 2 * len(cols.KEYS) + len(LITERALS) + 1
OTHER = IN_V - 1
OUT = sorted({c for v in cols.READS.values() for c in v})
OUT_ID = {c: i for i, c in enumerate(OUT)}
MASK = np.zeros((IN_V, len(OUT)), dtype=bool)  # MASK[input id, output char]: a reading that key allows
for (k, s), rs in cols.READS.items():
    for c in rs:
        MASK[KEY0 + 2 * cols.KEYS.index(k) + s, OUT_ID[c]] = True
IGNORE = -100


def key_id(p):
    if p == ' ':
        return SPACE
    if isinstance(p, tuple):
        return KEY0 + 2 * cols.KEYS.index(p[0]) + p[1]
    i = LITERALS.find(p)
    return KEY0 + 2 * len(cols.KEYS) + i if i >= 0 else OTHER


def encode_typed(text):
    """input ids of the keys that type text"""
    return np.array([key_id(p) for p in cols.positions(text)], dtype=np.uint8)


def encode(text):
    """(input ids, target ids) for a line of text; targets IGNORE where nothing is predicted"""
    inp = encode_typed(text)
    tgt = np.full(len(text), IGNORE, dtype=np.int16)
    for i, c in enumerate(text):
        if inp[i] >= KEY0 and inp[i] < KEY0 + 2 * len(cols.KEYS):
            tgt[i] = OUT_ID[c]
    return inp, tgt


SIZES = {  # name: (layers, width, heads)
    '3m': (4, 256, 4),
    '8m': (6, 320, 5),
    '20m': (8, 448, 7),
}


def build(name, max_len=256, dropout=0.0):
    import torch
    import torch.nn as nn
    import torch.nn.functional as F
    from torch.utils.checkpoint import checkpoint

    layers, d, heads = SIZES[name]

    class Block(nn.Module):
        def __init__(self):
            super().__init__()
            self.ln1, self.ln2 = nn.LayerNorm(d), nn.LayerNorm(d)
            self.qkv, self.proj = nn.Linear(d, 3 * d), nn.Linear(d, d)
            self.ff1, self.ff2 = nn.Linear(d, 4 * d), nn.Linear(4 * d, d)
            self.drop = dropout

        def forward(self, x, bias):
            B, L, _ = x.shape
            q, k, v = self.qkv(self.ln1(x)).view(B, L, 3, heads, d // heads).permute(2, 0, 3, 1, 4)
            a = F.scaled_dot_product_attention(q, k, v, attn_mask=bias, dropout_p=self.drop if self.training else 0.0)
            x = x + F.dropout(self.proj(a.transpose(1, 2).reshape(B, L, d)), self.drop, self.training)
            return x + F.dropout(self.ff2(F.gelu(self.ff1(self.ln2(x)))), self.drop, self.training)

    class Net(nn.Module):
        def __init__(self):
            super().__init__()
            self.name, self.max_len = name, max_len
            self.emb = nn.Embedding(IN_V, d)
            self.pos = nn.Embedding(max_len, d)
            self.blocks = nn.ModuleList(Block() for _ in range(layers))
            self.ln = nn.LayerNorm(d)
            self.out = nn.Linear(d, len(OUT))
            self.register_buffer('mask', torch.tensor(MASK), persistent=False)
            self.ckpt = False
            for n, p in self.named_parameters():
                if p.dim() == 2:
                    nn.init.normal_(p, std=0.02 / (math.sqrt(2 * layers) if n.endswith(('proj.weight', 'ff2.weight')) else 1))
                elif n.endswith('bias'):
                    nn.init.zeros_(p)

        def forward(self, ids):
            """ids [B, L] -> log-probabilities [B, L, len(OUT)] over each key's readings (other entries -inf)"""
            B, L = ids.shape
            x = self.emb(ids) + self.pos(torch.arange(L, device=ids.device))
            # padding keys get a large negative bias (not -inf, so all-pad rows stay finite)
            bias = ((ids == PAD).float() * -1e4)[:, None, None, :]
            for b in self.blocks:
                x = checkpoint(b, x, bias, use_reentrant=False) if self.ckpt and self.training else b(x, bias)
            logits = self.out(self.ln(x)).float()
            logits = logits.masked_fill(~self.mask[ids], -1e4)
            return F.log_softmax(logits, -1)

    return Net()


def n_params(model):
    return sum(p.numel() for p in model.parameters())
