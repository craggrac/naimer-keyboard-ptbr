#!/usr/bin/env python3
"""Latency and memory of a model on the keyboard's way (tinybench type and mem), for the comparison with the current
model. Run under the CPU lock (flock ../opt-cpu.lock) so nothing else competes.

    ~/.cache/naimer-tiny/venv/bin/python tiny/noisy/bench.py MODEL.bin [--lines 120] [--threads 4]

type: the dev lines of tune.py with their slips, each word closed and read with decodeEdits (decode for a model
without the edits heads): ms per close and per key typed before it, mean / p50 / p95. mem: tools/ptbr/casual-test.txt typed key by key with the
iPhone's settings (letters only is not used by mem; weights int8: --low-memory): RssAnon growth, file size.
"""
import argparse
import json
import os
import subprocess
import sys
import tempfile

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
TINY = os.path.dirname(HERE)
sys.path.insert(0, HERE)
import tune  # noqa: E402

BENCH = os.path.join(TINY, 'build', 'tinybench')


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('model')
    ap.add_argument('--lines', type=int, default=120)
    ap.add_argument('--threads', default='4')
    a = ap.parse_args()
    lines = tune.lines_of(tune.PACK, a.lines)
    keys, _ = tune.slipped(lines)
    out = {}
    with tempfile.TemporaryDirectory() as d:
        jp, op = os.path.join(d, 'j.jsonl'), os.path.join(d, 'o.jsonl')
        with open(jp, 'w') as f:
            for k in keys:
                f.write(json.dumps(dict(words=k)) + '\n')
        subprocess.run([BENCH, 'type', a.model, jp, op, '--keys', '--letters', '--low-memory', '--threads', a.threads],
                       check=True, stderr=subprocess.DEVNULL)
        rows = [json.loads(l) for l in open(op)]
        for name in ('close_ms', 'key_ms'):
            ms = np.array([x for r in rows for x in r[name]])
            out[name] = dict(n=len(ms), mean=round(float(ms.mean()), 2), p50=round(float(np.percentile(ms, 50)), 2),
                             p95=round(float(np.percentile(ms, 95)), 2))
        mem = subprocess.run([BENCH, 'mem', a.model, os.path.join(tune.TINY, '..', 'tools', 'ptbr', 'casual-test.txt'),
                              '--low-memory', '--threads', a.threads], check=True, capture_output=True, text=True).stdout
        m = json.loads(mem)
        out['mem'] = dict(anon_growth_mb=round((m['anon_end_kb'] - m['anon_start_kb']) / 1024, 1),
                          resident_mb=round(m['resident_bytes'] / 2**20, 1), file_mb=round(m['file_bytes'] / 1e6, 1),
                          key_ms_mean=round(m['ms_mean'], 2), key_ms_p95=round(m['ms_p95'], 2))
    print(json.dumps(out))


if __name__ == '__main__':
    main()
