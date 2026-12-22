#!/usr/bin/env python3
"""Runs a job on a Colab VM through the colab CLI (already logged in): new session, upload, start in the background,
poll, download, and always stop only the session it created and check it is gone.

    NAIMER_COLAB_OK=1 python3 tiny/noisy/colab_run.py JOB.sh --put LOCAL=REMOTE ... [--gpu T4] [--max-cu 8]
        [--fetch DIR] [--poll-s 120]

JOB.sh runs on the VM from /content/nk (bash), its output in /content/nk/job.log; its exit code goes to /content/nk/DONE.
--fetch is a directory under /content/nk packed and brought back when the job is done (or the cost guard stops it).
Results and the event log go to ~/.cache/naimer-tiny/noisy/colab-DATE/ (outside git).

Cost guard: the session's draw is read from `colab usage` right after `colab new`; the VM is stopped once --max-cu
units' worth of time has passed. Nothing is bought and the plan is not touched: only new/exec/upload/download/stop.
Only public files may be given to --put (the pack, the public phase-1 weights, code).
"""
import argparse
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import tarfile
import time

OUT_ROOT = os.path.expanduser('~/.cache/naimer-tiny/noisy')
W = '/content/nk'

POLL = r'''
import os, subprocess
L = open('%(w)s/job.log', errors='replace').read().splitlines() if os.path.exists('%(w)s/job.log') else []
print('@@LINES', len(L))
for l in L[%(skip)d:]:
    print('@@L', l[:400])
print('@@DONE', open('%(w)s/DONE').read().strip() if os.path.exists('%(w)s/DONE') else '-')
try:
    print('@@GPU', subprocess.run(['nvidia-smi', '--query-gpu=utilization.gpu,memory.used', '--format=csv,noheader'],
                                  capture_output=True, text=True, timeout=20).stdout.strip())
except Exception as e:
    print('@@GPU', type(e).__name__)
'''

START = r'''
import os, subprocess
os.makedirs('%(w)s', exist_ok=True)
subprocess.Popen("cd %(w)s && nohup bash -c 'bash job.sh > job.log 2>&1; echo $? > DONE' > /dev/null 2>&1 &",
                 shell=True, start_new_session=True)
print('@@STARTED')
'''

PACK = r'''
import os, tarfile
with tarfile.open('/content/out.tar.gz', 'w:gz') as t:
    t.add('%(w)s/%(d)s', arcname='out')
    t.add('%(w)s/job.log', arcname='job.log')
print('@@PACKED', os.path.getsize('/content/out.tar.gz'))
'''


def colab(*args, inp=None, timeout=120):
    try:
        p = subprocess.run(['colab', *args], input=inp, capture_output=True, text=True, timeout=timeout)
        return p.returncode, p.stdout + p.stderr
    except subprocess.TimeoutExpired as e:
        out = e.stdout or ''
        return 124, (out.decode(errors='replace') if isinstance(out, bytes) else out) + '\n[timeout]'


def num(pat, text):
    m = re.search(pat, text)
    return float(m.group(1)) if m else None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('job')
    ap.add_argument('--put', action='append', default=[])
    ap.add_argument('--gpu', default='T4')
    ap.add_argument('--max-cu', type=float, default=8.0)
    ap.add_argument('--fetch', default='out')
    ap.add_argument('--poll-s', type=float, default=120)
    a = ap.parse_args()
    if os.environ.get('NAIMER_COLAB_OK') != '1':
        sys.exit('colab_run: set NAIMER_COLAB_OK=1 to accept the compute-unit cost')

    def interrupted(sig, _f):
        raise KeyboardInterrupt('signal %d' % sig)

    for sig in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, interrupted)
    stamp = time.strftime('%Y%m%d-%H%M%S')
    out = os.path.join(OUT_ROOT, 'colab-' + stamp)
    os.makedirs(out, mode=0o700)
    S = 'naimer-noisy-' + stamp[-6:]
    ev = open(os.path.join(out, 'events.jsonl'), 'a')

    def note(**kw):
        kw = dict(t=time.strftime('%H:%M:%S'), **kw)
        ev.write(json.dumps(kw) + '\n')
        ev.flush()
        print('colab_run:', json.dumps(kw), flush=True)

    def save(name, text):
        open(os.path.join(out, name), 'w').write(text)

    _, u0 = colab('usage')
    save('usage-start.txt', u0)
    note(step='start', session=S, balance=num(r'balance:\s*([\d.]+)', u0), rate=num(r'rate:\s*([\d.]+)', u0))
    t_new = time.time()
    stopped = False
    done = None
    try:
        code, txt = colab('new', '-s', S, *(['--gpu', a.gpu] if a.gpu else []), timeout=900)
        save('new.txt', txt)
        note(step='new', code=code, s=round(time.time() - t_new))
        if code:
            raise RuntimeError('colab new failed')
        _, u1 = colab('usage')
        save('usage-running.txt', u1)
        own = max(0.1, (num(r'rate:\s*([\d.]+)', u1) or 0) - (num(r'rate:\s*([\d.]+)', u0) or 0))
        max_s = a.max_cu / own * 3600 * 0.92
        note(step='running', own_rate=own, max_min=round(max_s / 60, 1))
        colab('exec', '-s', S, inp="import os; os.makedirs('%s', exist_ok=True); print('ok')" % W, timeout=180)
        puts = [p.split('=', 1) for p in a.put] + [(a.job, 'job.sh')]
        for local, remote in puts:
            dst = W + '/' + remote
            colab('exec', '-s', S, inp="import os; os.makedirs(os.path.dirname('%s'), exist_ok=True)" % dst, timeout=180)
            for attempt in range(3):  # a large file's upload may time out: again
                code, txt = colab('upload', '-s', S, local, dst, timeout=1800)
                note(step='upload', file=remote, code=code, bytes=os.path.getsize(local), attempt=attempt)
                if not code:
                    break
            if code:
                raise RuntimeError('upload failed: %s %s' % (remote, txt[-300:]))
        code, txt = colab('exec', '-s', S, '--timeout', '120', inp=START % dict(w=W), timeout=300)
        if '@@STARTED' not in txt:
            raise RuntimeError('job did not start: ' + txt[-300:])
        note(step='started')
        log = open(os.path.join(out, 'job.log'), 'a')
        seen, fails = 0, 0
        while True:
            time.sleep(a.poll_s)
            el = time.time() - t_new
            code, txt = colab('exec', '-s', S, '--timeout', '60', inp=POLL % dict(w=W, skip=seen), timeout=180)
            if code or '@@LINES' not in txt:
                fails += 1
                note(step='poll_failed', code=code, fails=fails, tail=txt[-200:])
                if fails >= 8:
                    raise RuntimeError('lost the session')
            else:
                fails = 0
                for l in txt.splitlines():
                    if l.startswith('@@L '):
                        log.write(l[4:] + '\n')
                        print(' |', l[4:][:300], flush=True)
                log.flush()
                seen = int(num(r'@@LINES (\d+)', txt))
                d = re.search(r'@@DONE (\S+)', txt).group(1)
                gpu = re.search(r'@@GPU (.*)', txt)
                note(step='poll', min=round(el / 60, 1), gpu=gpu.group(1) if gpu else '?')
                if d != '-':
                    done = d
                    note(step='done', status=d, min=round(el / 60, 1))
                    break
            if el > max_s:
                note(step='cost_stop', min=round(el / 60, 1))
                break
        fetch(S, out, a.fetch, note)
    except BaseException as e:  # noqa: BLE001 - the VM must be released whatever failed
        note(step='error', error=repr(e)[:300])
    finally:
        for attempt in range(4):
            code, txt = colab('stop', '-s', S, timeout=300)
            save('stop.txt', txt)
            code2, ss = colab('sessions')
            save('sessions-end.txt', ss)
            stopped = code2 == 0 and S not in ss
            note(step='stop', attempt=attempt, code=code, gone=stopped, vm_min=round((time.time() - t_new) / 60, 1))
            if stopped:
                break
            time.sleep(20)
        _, u2 = colab('usage')
        save('usage-end.txt', u2)
        note(step='end', balance_before=num(r'balance:\s*([\d.]+)', u0), balance_after=num(r'balance:\s*([\d.]+)', u2),
             rate_after=num(r'rate:\s*([\d.]+)', u2), session_gone=stopped, out=out)
    sys.exit(0 if stopped and done else 1)


def fetch(S, out, d, note):
    code, txt = colab('exec', '-s', S, '--timeout', '300', inp=PACK % dict(w=W, d=d), timeout=600)
    if '@@PACKED' not in txt:
        note(step='fetch_failed', where='pack', tail=txt[-300:])
        return
    tgz = os.path.join(out, 'out.tar.gz')
    for remote in ('/content/out.tar.gz', 'content/out.tar.gz'):
        code, txt = colab('download', '-s', S, remote, tgz, timeout=1800)
        if not code and os.path.exists(tgz):
            break
    if code or not os.path.exists(tgz):
        note(step='fetch_failed', where='download', tail=txt[-300:])
        return
    with tarfile.open(tgz) as t:
        t.extractall(os.path.join(out, 'result'), filter='data')
    note(step='fetched', bytes=os.path.getsize(tgz))


if __name__ == '__main__':
    main()
