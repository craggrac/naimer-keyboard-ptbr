"""The noisy encoder: the phase-1 network (net.py, same body and input) with the heads for keys typed with slips.

    edits ('A', the one shipped): out over net.OUT + DEL (the character meant at a key, any column, or none) and ins over
             net.OUT + NONE (the character missed right before a position, or none). out's first len(OUT) rows are the phase-1
             head's: restricted to a key's readings and normalised there, they are the clean reading tiny/*.swift uses.
    judge  ('B', the pilot's other option): the phase-1 head (a key's readings) plus a logit per position that the keys
             around it are not as meant; the decoder would score each edited key sequence by a forward pass of its own.
"""
import os
import sys

import torch
import torch.nn as nn
import torch.nn.functional as F

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(os.path.dirname(HERE), 'py'))
sys.path.insert(0, HERE)
import net  # noqa: E402
import noise  # noqa: E402


def hidden(body, ids):
    """net.build's forward up to the last layer norm: [B, L, d]"""
    B, L = ids.shape
    x = body.emb(ids) + body.pos(torch.arange(L, device=ids.device))
    bias = ((ids == net.PAD).float() * -1e4)[:, None, None, :].to(x.dtype)
    for b in body.blocks:
        if body.ckpt and body.training:
            x = torch.utils.checkpoint.checkpoint(b, x, bias, use_reentrant=False)
        else:
            x = b(x, bias)
    return body.ln(x)


class Edits(nn.Module):
    variant = 'A'

    def __init__(self, size):
        super().__init__()
        self.size = size
        self.body = net.build(size)
        d = net.SIZES[size][1]
        old = self.body.out
        self.body.out = nn.Linear(d, noise.NCLS)
        self.ins = nn.Linear(d, noise.NCLS)
        with torch.no_grad():
            self.body.out.weight.normal_(0, 0.02)
            self.body.out.weight[:noise.NOUT] = old.weight
            self.body.out.bias.zero_()
            self.body.out.bias[:noise.NOUT] = old.bias
            self.body.out.bias[noise.DEL] = -4.0
            self.ins.weight.normal_(0, 0.02)
            self.ins.bias.fill_(-4.0)
            self.ins.bias[noise.NONE] = 4.0

    def load_phase1(self, sd):
        """weights of a phase-1 run (model.pt 'model'): the body, and the readings rows of out"""
        own = self.state_dict()
        for k, v in sd.items():
            kk = 'body.' + k
            if k.startswith('out.'):
                own[kk][:v.shape[0]] = v
            else:
                own[kk] = v
        self.load_state_dict(own)

    def forward(self, ids):
        h = hidden(self.body, ids)
        return self.body.out(h).float(), self.ins(h).float()

    def loss(self, ids, sub, ins):
        so, io = self(ids)
        ls = F.cross_entropy(so.reshape(-1, noise.NCLS), sub.reshape(-1), ignore_index=noise.IGNORE)
        li = F.cross_entropy(io.reshape(-1, noise.NCLS), ins.reshape(-1), ignore_index=noise.IGNORE)
        return ls + li, dict(sub=ls.item(), ins=li.item())


class Judge(nn.Module):
    variant = 'B'

    def __init__(self, size):
        super().__init__()
        self.size = size
        self.body = net.build(size)
        d = net.SIZES[size][1]
        self.judge = nn.Linear(d, 1)
        with torch.no_grad():
            self.judge.weight.normal_(0, 0.02)
            self.judge.bias.fill_(-3.0)

    def load_phase1(self, sd):
        own = self.state_dict()
        for k, v in sd.items():
            own['body.' + k] = v
        self.load_state_dict(own)

    def forward(self, ids):
        h = hidden(self.body, ids)
        logits = self.body.out(h).float().masked_fill(~self.body.mask[ids], -1e4)
        return F.log_softmax(logits, -1), self.judge(h).float()[..., 0]

    @staticmethod
    def targets(ids, sub, ins):
        """readings target (the meant character where the key typed can read it) and the judge's labels"""
        allowed = torch.tensor(net.MASK, device=ids.device)[ids]  # [B, L, OUT]
        s = sub.clamp(min=0, max=noise.NOUT - 1)
        readable = allowed.gather(-1, s[..., None])[..., 0] & (sub >= 0) & (sub < noise.NOUT)
        read_t = torch.where(readable, sub, torch.full_like(sub, noise.IGNORE))
        bad = ((sub >= 0) & ~readable) | ((ins >= 0) & (ins != noise.NONE))
        valid = ids != net.PAD
        return read_t, bad.float(), valid

    def loss(self, ids, sub, ins):
        lp, j = self(ids)
        read_t, bad, valid = self.targets(ids, sub, ins)
        lr = F.nll_loss(lp.reshape(-1, lp.shape[-1]), read_t.reshape(-1), ignore_index=noise.IGNORE)
        lj = F.binary_cross_entropy_with_logits(j[valid], bad[valid])
        return lr + lj, dict(read=lr.item(), judge=lj.item())


VARIANTS = {'A': Edits, 'B': Judge}


def load(path, device='cpu'):
    ck = torch.load(path, map_location=device, weights_only=False)
    m = VARIANTS[ck['variant']](ck['size'])
    m.load_state_dict(ck['model'])
    return m.to(device).eval()
