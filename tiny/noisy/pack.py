#!/usr/bin/env python3
"""Builds the public data pack for the noisy fine-tune (train.py), to upload to a Colab VM.

    ~/.cache/naimer-tiny/venv/bin/python tiny/noisy/pack.py [--out ~/.cache/naimer-tiny/noisy/pack]

Only the public lines research/tiny/prep.py made (~/.cache/naimer-tiny/corpus/SRC.txt: WildChat-4.8M users in Brazil
and the assistant's replies, ODC-BY; Stack Overflow em Português, CC BY-SA; oasst2 pt-BR, Apache-2.0; ToLD-Br tweets
and the repository's chat lines; OpenSubtitles 2018 pt_br; and `aug`, WildChat and tweets made chattier). prep.py
already dropped every line overlapping the 60 test lines or a personal prompt; nothing personal is read here.

    train/SRC.txt.xz   the lines the phase-1 runs trained on (research/tiny/train.py Source.train), sampled to a cap
    dev/SRC.txt.xz     the lines they held out (Source.val): never trained on, by phase 1 or here
    info.json          counts and sha256

Lines sharing 6 words in a row with a line of tools/ptbr/tweets-test.txt (the iOS test's tweets) or containing one
of its short lines whole are dropped from both, so the keyboard's test stays out of training and validation.
"""
import argparse
import hashlib
import json
import lzma
import os
import re
import zlib

import numpy as np

CACHE = os.path.expanduser('~/.cache/naimer-tiny')
CORPUS = os.path.join(CACHE, 'corpus')
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
CAPS = dict(wc48_user=None, aug=None, wc48_asst=20e6, so=30e6, oa=None, tw=None, subs=24e6)
WORD = re.compile(r'\w+')


def val_split(name, n, val_lines=2000):
    """research/tiny/train.py Source: (val, train) line indices"""
    rng = np.random.default_rng(zlib.crc32(name.encode()))
    perm = rng.permutation(n)
    k = min(val_lines, n // 20)
    return np.sort(perm[:k]), np.sort(perm[k:])


class Overlap:
    def __init__(self, lines):
        self.grams, self.short = set(), []
        for l in lines:
            w = WORD.findall(l.lower())
            if len(w) < 6:
                if w:
                    self.short.append(' '.join(w))
            for i in range(len(w) - 5):
                self.grams.add(tuple(w[i:i + 6]))

    def hits(self, line):
        w = WORD.findall(line.lower())
        if any(tuple(w[i:i + 6]) in self.grams for i in range(len(w) - 5)):
            return True
        j = ' ' + ' '.join(w) + ' '
        return any(' ' + s + ' ' in j for s in self.short)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('--out', default=os.path.join(CACHE, 'noisy', 'pack'))
    a = ap.parse_args()
    test = [l for l in open(os.path.join(ROOT, 'tools', 'ptbr', 'tweets-test.txt'), encoding='utf-8')
            .read().split('\n')[1:] if l.strip()]
    ov = Overlap(test)
    os.makedirs(os.path.join(a.out, 'train'), exist_ok=True)
    os.makedirs(os.path.join(a.out, 'dev'), exist_ok=True)
    info = {}
    for name, cap in CAPS.items():
        lines = open(os.path.join(CORPUS, name + '.txt'), encoding='utf-8').read().split('\n')
        if lines and lines[-1] == '':
            lines.pop()
        n_npz = len(np.load(os.path.join(CORPUS, name + '.npz'))['off']) - 1
        assert n_npz == len(lines), (name, n_npz, len(lines))
        val, train = val_split(name, len(lines))
        rng = np.random.default_rng(zlib.crc32(('noisy-' + name).encode()))
        train = rng.permutation(train)
        if cap:
            chars = np.cumsum([len(lines[i]) for i in train])
            train = train[:int(np.searchsorted(chars, cap)) + 1]
        rec = dict(lines_all=len(lines))
        for part, idx in (('train', train), ('dev', val)):
            keep = [lines[i] for i in idx]
            got = [l for l in keep if not ov.hits(l)]
            path = os.path.join(a.out, part, name + '.txt.xz')
            data = ('\n'.join(got) + '\n').encode()
            with lzma.open(path, 'wb', preset=6) as f:
                f.write(data)
            rec[part] = dict(lines=len(got), chars=sum(map(len, got)), test_overlap=len(keep) - len(got),
                             sha256=hashlib.sha256(open(path, 'rb').read()).hexdigest()[:16],
                             xz_bytes=os.path.getsize(path))
        info[name] = rec
        print(name, json.dumps(rec), flush=True)
    json.dump(info, open(os.path.join(a.out, 'info.json'), 'w'), indent=1)


if __name__ == '__main__':
    main()
