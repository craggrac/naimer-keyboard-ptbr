#!/usr/bin/env python3
"""Fine-tunes the phase-1 encoder (a public run's model.pt) to read keys typed with slips (noise.py), on public text.

    python3 tiny/noisy/train.py OUT --variant A --init f8m.pt --pack PACK --chars 1.5e8 [--lr 3e-4] [--deadline-s S]

PACK (pack.py) holds train/SRC.txt.xz and dev/SRC.txt.xz: public lines only, the dev lines those the phase-1 run held
out (research/tiny/train.py Source.val) and never trained on. Writes OUT/log.jsonl, OUT/ckpt.pt (resumable) and
OUT/model.pt ({'variant', 'size', 'model', ...}); OUT/DONE when finished.
"""
import argparse
import json
import lzma
import math
import os
import sys
import time

import numpy as np
import torch

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import model as M  # noqa: E402
import noise  # noqa: E402
import net  # noqa: E402

MIX = 'wc48_user=.22,aug=.12,wc48_asst=.14,so=.22,oa=.05,tw=.06,subs=.19'  # f8m's


def read_lines(path):
    with lzma.open(path, 'rt', encoding='utf-8') as f:
        return [l.rstrip('\n') for l in f if l.strip()]


def pad(items):
    L = max(len(a) for a, _, _ in items)
    ids = np.zeros((len(items), L), dtype=np.int64)
    sub = np.full((len(items), L), noise.IGNORE, dtype=np.int64)
    ins = np.full((len(items), L), noise.IGNORE, dtype=np.int64)
    for i, (a, s, n) in enumerate(items):
        ids[i, :len(a)] = a
        sub[i, :len(s)] = s
        ins[i, :len(n)] = n
    return torch.from_numpy(ids), torch.from_numpy(sub), torch.from_numpy(ins)


def batches(sources, weights, tokens, seed, noise_kw, pool=64):
    rng = np.random.default_rng(seed)
    names = list(sources)
    p = np.array([weights[n] for n in names], dtype=np.float64)
    p /= p.sum()
    while True:
        items, budget = [], tokens * pool
        while budget > 0:
            src = sources[names[rng.choice(len(names), p=p)]]
            line = src[rng.integers(len(src))][:250]
            a, s, n, _ = noise.noisy(line, rng, **noise_kw)
            if len(a) == 0 or len(a) > 256:
                continue
            items.append((a, s, n))
            budget -= len(a)
        items.sort(key=lambda x: len(x[0]))
        out, cur, mx = [], [], 0
        for x in items:
            m = max(mx, len(x[0]))
            if cur and m * (len(cur) + 1) > tokens:
                out.append(cur)
                cur, m = [], len(x[0])
            cur.append(x)
            mx = m
        if cur:
            out.append(cur)
        rng.shuffle(out)
        for b in out:
            yield pad(b), sum(len(x[0]) for x in b)


class Stream(torch.utils.data.IterableDataset):
    """batches made by DataLoader workers (the slips are drawn in Python): each worker its own seed"""

    def __init__(self, sources, weights, tokens, seed, noise_kw):
        self.args = (sources, weights, tokens, seed, noise_kw)

    def __iter__(self):
        sources, weights, tokens, seed, noise_kw = self.args
        info = torch.utils.data.get_worker_info()
        yield from batches(sources, weights, tokens, seed * 1000 + (info.id if info else 0), noise_kw)


def stream(sources, weights, tokens, seed, noise_kw, workers):
    if workers <= 0:
        yield from batches(sources, weights, tokens, seed, noise_kw)
        return
    dl = torch.utils.data.DataLoader(Stream(sources, weights, tokens, seed, noise_kw), batch_size=None,
                                     num_workers=workers, prefetch_factor=16, persistent_workers=True)
    yield from dl


@torch.no_grad()
def evaluate(model, dev, device, tokens=8192):
    """per variant: loss terms, and for A the argmax accuracy of sub at slipped / clean key positions and of ins"""
    model.eval()
    tot = {}
    cnt = 0
    acc = dict(sub_clean=[0, 0], sub_slip=[0, 0], ins_slip=[0, 0], ins_none=[0, 0])
    for i in range(0, len(dev), 64):
        ids, sub, ins = [t.to(device) for t in pad(dev[i:i + 64])]
        with torch.autocast(device_type=device.split(':')[0], dtype=torch.float16, enabled=device.startswith('cuda')):
            _, parts = model.loss(ids, sub, ins)
            if model.variant == 'A':
                so, io = model(ids)
        for k, v in parts.items():
            tot[k] = tot.get(k, 0.0) + v
        cnt += 1
        if model.variant == 'A':
            keys = (ids >= net.KEY0) & (ids < net.KEY0 + 20)
            own = torch.tensor(net.MASK, device=ids.device)[ids]
            s = sub.clamp(min=0, max=noise.NOUT - 1)
            clean = keys & (sub >= 0) & (sub < noise.NOUT) & own.gather(-1, s[..., None])[..., 0]
            slipm = keys & (sub != noise.IGNORE) & ~clean
            ok = so.argmax(-1) == sub
            acc['sub_clean'][0] += int(ok[clean].sum()); acc['sub_clean'][1] += int(clean.sum())
            acc['sub_slip'][0] += int(ok[slipm].sum()); acc['sub_slip'][1] += int(slipm.sum())
            m = (ins != noise.IGNORE) & (ins != noise.NONE)
            oki = io.argmax(-1) == ins
            acc['ins_slip'][0] += int(oki[m].sum()); acc['ins_slip'][1] += int(m.sum())
            m = ins == noise.NONE
            acc['ins_none'][0] += int(oki[m].sum()); acc['ins_none'][1] += int(m.sum())
    model.train()
    out = {k: round(v / cnt, 4) for k, v in tot.items()}
    if model.variant == 'A':
        out.update({k: round(a / max(1, b), 4) for k, (a, b) in acc.items()})
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('out')
    ap.add_argument('--variant', default='A', choices=list(M.VARIANTS))
    ap.add_argument('--size', default='8m')
    ap.add_argument('--init', required=True, help='a public phase-1 model.pt, or a model.pt of this script to go on from')
    ap.add_argument('--pack', required=True)
    ap.add_argument('--chars', type=float, default=1.5e8)
    ap.add_argument('--mix', default=MIX)
    ap.add_argument('--tokens', type=int, default=16384)
    ap.add_argument('--lr', type=float, default=3e-4)
    ap.add_argument('--warmup', type=float, default=0.03)
    ap.add_argument('--p-word', type=float, default=0.2)
    ap.add_argument('--p-clean-line', type=float, default=0.25)
    ap.add_argument('--val-every', type=int, default=500)
    ap.add_argument('--ckpt-min', type=float, default=10)
    ap.add_argument('--deadline-s', type=float, default=0, help='stop (saving) after this long')
    ap.add_argument('--device', default='cuda' if torch.cuda.is_available() else 'cpu')
    ap.add_argument('--seed', type=int, default=1)
    ap.add_argument('--workers', type=int, default=min(4, os.cpu_count() or 1))
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    t_start = time.time()
    torch.manual_seed(a.seed)
    weights = {k: float(v) for k, v in (x.split('=') for x in a.mix.split(','))}
    sources = {n: read_lines(os.path.join(a.pack, 'train', n + '.txt.xz')) for n in weights}
    rng = np.random.default_rng(12345)
    dev = []
    for n in ('wc48_user', 'tw', 'subs'):
        for line in read_lines(os.path.join(a.pack, 'dev', n + '.txt.xz'))[:400]:
            x, s, i, _ = noise.noisy(line[:250], rng, p_word=a.p_word, p_clean_line=a.p_clean_line)
            if 0 < len(x) <= 256:
                dev.append((x, s, i))
    dev.sort(key=lambda x: len(x[0]))
    print('sources', {n: len(v) for n, v in sources.items()}, 'dev', len(dev), flush=True)

    dev_ = a.device
    model = M.VARIANTS[a.variant](a.size)
    ck0 = torch.load(a.init, map_location='cpu', weights_only=False)
    assert ck0['size'] == a.size
    if ck0.get('variant'):  # a run of this script: go on from it (a second stage)
        assert ck0['variant'] == a.variant
        model.load_state_dict(ck0['model'])
    else:
        model.load_phase1(ck0['model'])
    model.to(dev_)
    decay = [p for n, p in model.named_parameters() if p.dim() == 2 and 'emb' not in n and 'pos' not in n]
    rest = [p for n, p in model.named_parameters() if not (p.dim() == 2 and 'emb' not in n and 'pos' not in n)]
    opt = torch.optim.AdamW([{'params': decay, 'weight_decay': 0.1}, {'params': rest, 'weight_decay': 0.0}],
                            lr=a.lr, betas=(0.9, 0.98), eps=1e-8)
    amp = dev_.startswith('cuda')
    scaler = torch.amp.GradScaler('cuda', enabled=amp)
    step, seen = 0, 0
    path = os.path.join(a.out, 'ckpt.pt')
    if os.path.exists(path):
        ck = torch.load(path, map_location=dev_, weights_only=False)
        model.load_state_dict(ck['model'])
        opt.load_state_dict(ck['opt'])
        step, seen = ck['step'], ck['seen']
        print('resumed at step %d' % step, flush=True)
    est_steps = max(1, int(a.chars / (a.tokens * 0.85)))
    warm = max(1, int(a.warmup * est_steps))

    def lr_at(s):
        f = min(1.0, seen / a.chars)
        return a.lr * min(1.0, (s + 1) / warm) * (0.1 + 0.9 * 0.5 * (1 + math.cos(math.pi * f)))

    def save(final=False, snapshot=False):
        tmp = path + '.tmp'
        torch.save(dict(model=model.state_dict(), opt=opt.state_dict(), step=step, seen=seen), tmp)
        os.replace(tmp, path)
        if snapshot:  # the weights so far, in model.pt's form
            torch.save(dict(model=model.state_dict(), variant=a.variant, size=a.size, seen=seen, step=step,
                            init=os.path.basename(a.init), args=vars(a)), os.path.join(a.out, 'snapshot.pt'))
        if final:
            torch.save(dict(model=model.state_dict(), variant=a.variant, size=a.size, seen=seen, step=step,
                            init=os.path.basename(a.init), args=vars(a)), os.path.join(a.out, 'model.pt'))

    json.dump(dict(vars(a), params=sum(p.numel() for p in model.parameters())),
              open(os.path.join(a.out, 'config.json'), 'w'), indent=1)
    logf = open(os.path.join(a.out, 'log.jsonl'), 'a')

    def log(rec):
        logf.write(json.dumps(rec) + '\n')
        logf.flush()
        print(json.dumps(rec), flush=True)

    if step == 0:
        log(dict(step=0, seen=0, val=evaluate(model, dev, dev_)))
    gen = iter(stream(sources, weights, a.tokens, a.seed + step, dict(p_word=a.p_word, p_clean_line=a.p_clean_line),
                      a.workers))
    model.train()
    t0, seen0, t_ck, losses = time.time(), seen, time.time(), []
    stop = 'done'
    while seen < a.chars:
        (ids, sub, ins), got = next(gen)
        ids, sub, ins = ids.to(dev_, non_blocking=True), sub.to(dev_, non_blocking=True), ins.to(dev_, non_blocking=True)
        for g in opt.param_groups:
            g['lr'] = lr_at(step)
        with torch.autocast(device_type='cuda', dtype=torch.float16, enabled=amp):
            loss, parts = model.loss(ids, sub, ins)
        scaler.scale(loss).backward()
        scaler.unscale_(opt)
        torch.nn.utils.clip_grad_norm_(model.parameters(), 1.0)
        scaler.step(opt)
        scaler.update()
        opt.zero_grad(set_to_none=True)
        seen += got
        step += 1
        losses.append(parts)
        if step % 100 == 0:
            rec = dict(step=step, seen=seen, lr=round(lr_at(step), 7),
                       chars_s=round((seen - seen0) / max(1e-9, time.time() - t0)), elapsed_s=round(time.time() - t_start))
            rec.update({k: round(float(np.mean([x[k] for x in losses])), 4) for k in losses[0]})
            losses = []
            if step % a.val_every == 0:
                rec['val'] = evaluate(model, dev, dev_)
            log(rec)
        if time.time() - t_ck > a.ckpt_min * 60:
            save(snapshot=True)
            t_ck = time.time()
        if a.deadline_s and time.time() - t_start > a.deadline_s:
            stop = 'deadline'
            break
    log(dict(step=step, seen=seen, final=True, stop=stop, val=evaluate(model, dev, dev_),
             elapsed_s=round(time.time() - t_start)))
    save(final=True)
    open(os.path.join(a.out, 'DONE'), 'w').write(stop)


if __name__ == '__main__':
    main()
