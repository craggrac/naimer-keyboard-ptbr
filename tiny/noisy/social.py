#!/usr/bin/env python3
"""Public social-media lines to choose what the keyboard corrects on its own: the tweets of ToLD-Br (CC BY-SA 4.0) that
neither a model nor a test of this repository has seen.

    python3 tiny/noisy/social.py told.csv [--out ~/.cache/naimer-tiny/social]

tools/ptbr/tweets.py shuffles the tweets and keeps the first 200 of 3 to 14 words (only letters , . and ') as the test,
tools/ptbr/tweets-test.txt; the others of every length whose words are all in the dictionary and that insult nobody are
the decoder's memory (memory-casual.txt), which trains the network and the trigram. This takes what is left: the same draw
and the same filter, past those 200, less the memory. So every line has a word the dictionary lacks (a name, slang, a
slip of its author) or an insult: harder than the test, where about half of the lines have none.

Left out too: a line sharing six words in a row with a line of the test, of the memory or of `aug` (the memory made
chattier), or that is a line of any training corpus (~/.cache/naimer-tiny/corpus); and lines of fewer than four words.

    choose.txt    3 lines in 5 (by hash): every threshold is chosen on them
    confirm.txt   the others: read to check the choice
"""
import argparse
import csv
import glob
import os
import random
import re
import sys
import zlib

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
CACHE = os.path.expanduser('~/.cache/naimer-tiny')
sys.path.insert(0, os.path.join(ROOT, 'tools', 'ptbr'))
import tweets as T  # noqa: E402

WORD = re.compile(r'\w+')
TEST = 200


def grams(words, n=6):
    return {tuple(words[i:i + n]) for i in range(len(words) - n + 1)}


def read(path):
    with open(path, encoding='utf-8') as f:
        return [l.strip() for l in f if l.strip() and not l.startswith('#')]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('told')
    ap.add_argument('--out', default=os.path.join(CACHE, 'social'))
    a = ap.parse_args()
    # tools/ptbr/tweets.py's own draw
    with open(a.told, encoding='utf-8') as f:
        rows = [t for t in (T.clean(r['text']) for r in csv.DictReader(f)) if t]
    random.Random(7).shuffle(rows)
    drawn = [t.lower() for t in rows if 3 <= len(t.split()) <= 14 and all(c in T.OK for c in t.lower())
             and '!' not in t and '?' not in t]
    test = read(os.path.join(T.HERE, 'tweets-test.txt'))
    assert drawn[:TEST] == test, 'the draw is not the one of tweets-test.txt'
    memory = [l.lower() for l in read(os.path.join(ROOT, 'decoder', 'lang', 'pt', 'memory-casual.txt'))]
    seen = {' '.join(WORD.findall(l)) for l in memory + test}
    held = set()
    for l in memory + test + [l.lower() for l in read(os.path.join(CACHE, 'corpus', 'aug.txt'))]:
        held |= grams(WORD.findall(l))
    left, count = {}, dict(drawn=len(drawn) - TEST, memory=0, overlap=0, short=0, corpus=0)
    for l in drawn[TEST:]:
        ws = WORD.findall(l)
        key = ' '.join(ws)
        if key in seen:
            count['memory'] += 1
        elif grams(ws) & held:
            count['overlap'] += 1
        elif len(l.split()) < 4:
            count['short'] += 1
        else:
            left[key] = l
    for path in sorted(glob.glob(os.path.join(CACHE, 'corpus', '*.txt'))):
        with open(path, encoding='utf-8') as f:
            for l in f:
                if left.pop(' '.join(WORD.findall(l.lower())), None):
                    count['corpus'] += 1
    os.makedirs(a.out, exist_ok=True)
    for name, mine in (('choose', lambda k: zlib.crc32(k.encode()) % 5 < 3), ('confirm', lambda k: zlib.crc32(k.encode()) % 5 >= 3)):
        lines = [l for k, l in left.items() if mine(k)]
        with open(os.path.join(a.out, name + '.txt'), 'w', encoding='utf-8') as f:
            f.write('# ToLD-Br (CC BY-SA 4.0): tweets out of training and tests (tiny/noisy/social.py)\n' + '\n'.join(lines) + '\n')
        count[name] = [len(lines), sum(len(l.split()) for l in lines)]
    print(count)


if __name__ == '__main__':
    main()
