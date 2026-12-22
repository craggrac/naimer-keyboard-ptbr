#!/usr/bin/env python3
"""What the person's own counts (ios/scripts/build_personal.py) change in how the iPhone reads their prompts, each read
without itself or a repetition of it in the counts. Runs on this PC only; prints totals, never a word.

    python3 ios/tests/personal_eval.py MODEL.bin [--grid] [--only folds,public,test,options,cost]
    python3 ios/tests/personal_eval.py MODEL.bin --against OTHER.bin [--lines FILE]

Folds: the typed prompts are split in 5 by hash. The counts for a fold are made from the other prompts that share no run
of six words with a prompt of the fold, nor hold a shorter one whole, nor share one with the final test. --grid: reads
the folds with every weight of the grid by the decoder alone and chooses for each fold the weights that read the other
four best (nested), then those that read all five best; only among those that read the public validation no worse than no
counts do. What it chooses is typed in the session (--only folds,public) before it is kept.
Test: the 60 prompts tools/user_bench.py set aside (NAIMER_BENCH/test.txt), read once with the counts of every prompt that
repeats none of them, and the 60 public tweets of testTyposWithTheModel. Public validation, none of it in that test: the
tweets after those 60, tools/ptbr's casual and formal lines, and the last subtitles of tiny/py/pub.py's text, if it is
there (NAIMER_OS_TEXT).
Options: the folds and the 60 tweets typed with the options on show and the place of each touch (simulated), right, with
slips and by a simulated thumb: the words right when no option is touched, those among the three as their last key is read,
and those right when the word meant is touched there; the difference the counts make, with the 95% interval of lines drawn
again. Its jobs run at the same time.
Against: the same of another model, both with the counts, on the 60 tweets, the 123 after them and the folds, also without
the place of the touches: what MODEL changes. --lines: on the lines of FILE alone (a comment first), with no counts and no
prompt read.
Cost: time to read the counts of every prompt, memory and time a key with them and without, in turns.

The counts and lines are written to a folder of mode 700 in memory (/dev/shm) and deleted at the end.
"""
import argparse
import contextlib
import concurrent.futures
import itertools
import json
import os
import random
import shutil
import signal
import subprocess
import sys
import tempfile
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
sys.path.insert(0, os.path.join(REPO, 'ios', 'scripts'))
import build_personal as bp  # noqa: E402

FOLDS = 5
MAX_WORDS = 30
RUN = 6
BENCH = os.path.expanduser(os.environ.get('NAIMER_BENCH') or '~/.local/share/naimer-keyboard/bench')
# TinyStyle.Weights: word, pair, triple (1e9: as if no run were counted), own
GRID = '.01,.02,.03,.05,.1 600,2000 2,8 10,40,150'
SUBTITLES = 1000
# how the options are measured: PersonalEval.swift's readOptions
TYPINGS = [('typed right', 'right'), ('with slips', 'slips'), ('thumb, error of 0.25 columns', '0.25')]
PLACELESS = [('typed right, no place', 'right-'), ('with slips, no place', 'slips-')]


def words(text):
    return [w for w in (''.join(c for c in t if c.isalpha()) for t in text.lower().split()) if w]


def grams(ws):
    return {tuple(ws[i:i + RUN]) for i in range(len(ws) - RUN + 1)}


class Held:
    """Lines held out: whether a text repeats one of them."""

    def __init__(self, texts):
        held = [words(t) for t in texts]
        self.grams = set().union(*map(grams, held)) if held else set()
        self.short = [' %s ' % ' '.join(w) for w in held if 0 < len(w) < RUN]

    def repeats(self, text):
        ws = words(text)
        line = ' %s ' % ' '.join(ws)
        return bool(grams(ws) & self.grams) or any(s in line for s in self.short)


def lines(text):
    """What of a prompt is typed: its lines of three words or more, the first MAX_WORDS of each."""
    for line in text.splitlines():
        ws = line.split()
        if len(ws) >= 3:
            yield ' '.join(ws[:MAX_WORDS])


def public_validation(tweets):
    """name -> lines"""
    def typed(path):
        with open(path, encoding='utf-8') as f:
            return [' '.join(l.split()[:MAX_WORDS]) for l in f if not l.startswith('#') and len(l.split()) >= 3]
    ptbr = os.path.join(REPO, 'tools', 'ptbr')
    out = dict(tweets=tweets, casual=typed(os.path.join(ptbr, 'casual-test.txt')),
               formal=typed(os.path.join(ptbr, 'formal-test.txt')))
    subtitles = os.path.expanduser(os.environ.get('NAIMER_OS_TEXT') or '~/.cache/naimer-tiny/os_ptbr_head.txt')
    if os.path.exists(subtitles):
        # the trigram is made from the start of the file
        with open(subtitles, 'rb') as f:
            f.seek(-200 * SUBTITLES, os.SEEK_END)
            tail = f.read().decode('utf-8', 'ignore').split('\n')[1:]
        out['subtitles'] = [' '.join(l.split()[:MAX_WORDS]) for l in tail if len(l.split()) >= 4][-SUBTITLES:]
    return out


def tweets():
    """(the 60 of testTyposWithTheModel, the others)"""
    with open(os.path.join(REPO, 'tools', 'ptbr', 'tweets-test.txt'), encoding='utf-8') as f:
        rows = [' '.join(words(l)) for l in f.read().split('\n')[1:]]
    rows = [r for r in rows if len(r.split()) >= 4]
    return rows[:60], rows[60:]


class Reader:
    def __init__(self, model, folder, binary):
        self.model, self.folder, self.binary, self.counts, self.jobs = model, folder, binary, {}, itertools.count(1)

    def add(self, name, prompts, lexicon, **thresholds):
        path = os.path.join(self.folder, name + '.bin')
        bp.write_private(path, bp.encode(bp.count(prompts, lexicon, **thresholds)))
        self.counts[name] = path

    def read(self, rows, weights=(), session=False, slips=False, options=None, model=None, threads=None):
        """[[right, words, slips right, slips] of each (text, set)] for each weights; `options`: readOptions' numbers"""
        job = os.path.join(self.folder, 'job%d.json' % next(self.jobs))
        with open(job, 'w', encoding='utf-8') as f:
            json.dump(dict(model=model or self.model, threads=threads, counts=self.counts, weights=list(weights), session=session, slips=slips,
                           options=options, lines=[dict(text=t, set=s) for t, s in rows]), f)
        done = subprocess.run([self.binary], env=dict(os.environ, NAIMER_PERSONAL_JOB=job), capture_output=True, text=True)
        if done.returncode:
            # what it printed may quote a line
            raise SystemExit('error: the reader stopped with %d' % done.returncode)
        with open(job + '.out') as f:
            return json.load(f)


def total(rows):
    return [sum(x) for x in zip(*rows)]


def show(name, rows):
    right, count, fixed, slipped = total(rows)
    print('%-58s %5d of %5d words %.2f%%%s' % (name, right, count, 100 * right / max(1, count),
                                               '; slips %d of %d' % (fixed, slipped) if slipped else ''), flush=True)


def show_options(name, without, own):
    """readOptions' rows of the same lines read with no counts and with them, or by one model and another"""
    words, slipped = total(without)[:2]
    print('%s: %d words of %d lines, %d with other keys' % (name, words, len(without), slipped))
    drawn = random.Random(1)
    draws = [drawn.choices(range(len(without)), k=len(without)) for _ in range(1000)]
    for what, at in (('no option touched', 2), ('among the three', 4), ('touching the right one', 5)):
        a, b = total(without)[at], total(own)[at]
        gain = [(w[0], o[at] - w[at]) for w, o in zip(without, own)]
        spread = sorted(100 * sum(gain[i][1] for i in d) / max(1, sum(gain[i][0] for i in d)) for d in draws)
        print('  %-23s %5d %.2f%% -> %5d %.2f%% (%+.2f points, 95%% from %+.2f to %+.2f)' % (
            what, a, 100 * a / words, b, 100 * b / words, 100 * (b - a) / words, spread[25], spread[974]), flush=True)
    if slipped:
        print('  typed with other keys   %5d -> %5d of %d right' % (total(without)[6], total(own)[6], slipped), flush=True)


def compare(reader, other, sets, typings):
    """each (name, rows) of `sets` typed as each of `typings`, by the model `other` and by the reader's"""
    with concurrent.futures.ThreadPoolExecutor(max(1, (os.cpu_count() or 2) - 2)) as pool:
        jobs = [('%s, %s' % (name, what), [pool.submit(reader.read, rows, options=typing, model=m, threads=1)
                                           for m in (other, reader.model)])
                for name, rows in sets for what, typing in typings]
        for name, (theirs, ours) in jobs:
            show_options(name, theirs.result()[0], ours.result()[0])


@contextlib.contextmanager
def work_folder():
    """a folder of mode 700 in memory, deleted at the end"""
    # stopped, it is deleted too
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(1))
    folder = tempfile.mkdtemp(prefix='naimer-personal.', dir='/dev/shm' if os.path.isdir('/dev/shm') else None)
    try:
        yield folder
    finally:
        shutil.rmtree(folder, ignore_errors=True)


def build(folder):
    """the reader, in `folder`"""
    binary = os.path.join(folder, 'reader')
    subprocess.run(['bash', os.path.join(HERE, 'run.sh')], check=True, env=dict(os.environ, NAIMER_TESTS_BUILD=binary))
    return binary


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    ap.add_argument('model')
    ap.add_argument('--support', default=bp.SUPPORT)
    ap.add_argument('--grid', nargs='?', const=GRID, metavar='WEIGHTS', help='default: %s' % GRID)
    ap.add_argument('--only', default='folds,public,test,options,cost', help='what to read (default: %(default)s)')
    ap.add_argument('--against', metavar='OTHER.bin', help='compare the options read by this model and by MODEL')
    ap.add_argument('--lines', metavar='FILE', help='with --against: public lines to read instead')
    ap.add_argument('--thresholds', default='', help='min_word,min_unlisted,min_run other than the script\'s')
    a = ap.parse_args()
    thresholds = dict(zip(('min_word', 'min_unlisted', 'min_run'), map(int, a.thresholds.split(',')))) if a.thresholds else {}
    if a.lines:
        with open(a.lines, encoding='utf-8') as f:
            rows = [(l, None) for l in (' '.join(words(l)) for l in f if not l.startswith('#')) if len(l.split()) >= 4]
        with work_folder() as folder:
            compare(Reader(os.path.abspath(a.model), folder, build(folder)), os.path.abspath(a.against),
                    [(os.path.basename(a.lines), rows)], TYPINGS + PLACELESS)
        return
    with open(os.path.join(BENCH, 'test.txt'), encoding='utf-8') as f:
        test = [' '.join(l.split()) for l in f if l.strip() and not l.startswith('#')]
    prompts, _ = bp.load_prompts(a.support)
    lexicon = bp.load_lexicon()
    final = Held(test)
    rest = [p for p in prompts if not final.repeats(p)]
    with work_folder() as folder:
        binary = build(folder)
        reader = Reader(os.path.abspath(a.model), folder, binary)
        rows, fold = [], []
        for f in range(FOLDS):
            mine = [p for p in rest if zlib.crc32(' '.join(words(p)).encode()) % FOLDS == f]
            held = Held(mine)
            others = [p for p in rest if not held.repeats(p)]
            reader.add('f%d' % f, others, lexicon, **thresholds)
            typed = [l for p in mine for l in lines(p)]
            rows += [(l, 'f%d' % f) for l in typed]
            fold += [f] * len(typed)
            print('fold %d: %d lines, counts of %d prompts' % (f, len(typed), len(others)))
        reader.add('test', rest, lexicon, **thresholds)
        public, more = tweets()
        if a.against:
            compare(reader, os.path.abspath(a.against), [('60 public tweets', [(t, 'test') for t in public]),
                                                         ('the other %d' % len(more), [(t, 'test') for t in more]),
                                                         ('folds', rows)], TYPINGS + PLACELESS)
            return
        validation = public_validation(more)
        # as written, and as the keyboard session types them below: words alone, in lower case
        validation.update({name + ' bare': [b for b in (' '.join(words(t)) for t in texts) if b]
                           for name, texts in validation.items() if name != 'tweets'})
        more = [t for texts in validation.values() for t in texts]
        source = [name for name, texts in validation.items() for _ in texts]
        plain = [(t, None) for t, _ in rows]
        if a.grid:
            grid = [list(x) for x in itertools.product(*[map(float, w.split(',')) for w in a.grid.split()])]
            show('folds, decoder, no counts', reader.read(plain)[0])
            unread = reader.read([(t, None) for t in more])[0]

            def by_source(rows):
                return {name: total([r for r, s in zip(rows, source) if s == name])[0] for name in validation}
            show('public validation, decoder, no counts', unread)
            print('  ', by_source(unread))
            read = reader.read(rows, grid)
            others = reader.read([(t, 'test') for t in more], grid)
            for w, r, o in zip(grid, read, others):
                show('folds %s' % w, r)
                show('  public validation', o)
                print('  ', by_source(o))
            safe = [g for g, o in enumerate(others) if total(o)[0] >= total(unread)[0]]
            print('no worse on the public validation: %s' % [grid[g] for g in safe])
            if not safe:
                return

            def best(folds):
                return max(safe, key=lambda g: total([r for r, f in zip(read[g], fold) if f in folds])[0])
            nested = []
            for f in range(FOLDS):
                g = best([x for x in range(FOLDS) if x != f])
                print('fold %d: weights chosen on the others %s' % (f, grid[g]))
                nested += [r for r, x in zip(read[g], fold) if x == f]
            show('folds, nested choice', nested)
            print('best on all folds: %s' % grid[best(range(FOLDS))])
            return
        only = a.only.split(',')
        sets = []
        if 'folds' in only:
            sets += [('folds', rows, plain)]
        if 'public' in only:
            sets += [('public validation', [(t, 'test') for t in more], [(t, None) for t in more])]
        if 'test' in only:
            sets += [('test: 60 prompts', [(t, 'test') for t in test], [(t, None) for t in test]),
                     ('test: 60 public tweets', [(t, 'test') for t in public], [(t, None) for t in public])]
        for name, own, without in sets:
            show(name + ', decoder, no counts', reader.read(without)[0])
            show(name + ', decoder, counts', reader.read(own)[0])
            for slips in (False, True):
                what = name + (', typed with slips' if slips else ', typed right')
                show(what + ', no counts', reader.read(without, session=True, slips=slips)[0])
                show(what + ', counts', reader.read(own, session=True, slips=slips)[0])
        if 'options' in only:
            with concurrent.futures.ThreadPoolExecutor(max(1, (os.cpu_count() or 2) // 2)) as pool:
                jobs = [('%s, %s' % (name, what), [pool.submit(reader.read, r, options=typing) for r in (without, own)])
                        for name, own, without in (('60 public tweets', [(t, 'test') for t in public], [(t, None) for t in public]),
                                                   ('folds', rows, plain))
                        for what, typing in TYPINGS]
                for name, (without, own) in jobs:
                    show_options(name, without.result()[0], own.result()[0])
        if 'cost' in only:
            reader.add('all', prompts, lexicon, **thresholds)
            print('counts of every prompt: %d bytes' % os.path.getsize(reader.counts['all']))
            env = dict(os.environ, NAIMER_PERSONAL_JOB='', NAIMER_TINY_MODEL=reader.model)
            for _ in range(3):
                for name, more_env in (('no counts', {}), ('counts', dict(NAIMER_PERSONAL_COUNTS=reader.counts['all']))):
                    out = subprocess.run([binary], env=dict(env, **more_env), capture_output=True, text=True, check=True).stdout
                    print('%-10s %s' % (name, out.strip().split('\n')[-1]), flush=True)


if __name__ == '__main__':
    main()
