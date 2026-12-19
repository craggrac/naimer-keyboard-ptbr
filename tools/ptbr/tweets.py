#!/usr/bin/env python3
"""Splits ToLD-Br's tweets (CC BY-SA 4.0, https://github.com/JAugusto97/ToLD-Br) into a test set and the casual memory.

    tools/ptbr/tweets.py told.csv

tools/ptbr/tweets-test.txt   200 tweets, cleaned, for tools/eval_decoder.py
decoder/lang/pt/memory-casual.txt   the others without slurs or insults and written right: the decoder's memory of how a chat reads
"""
import csv
import os
import random
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
OK = set("abcdefghijklmnopqrstuvwxyzáàâãéêíóôõúüç ,.?!'")
LAUGH = re.compile(r'\b(k{3,}|(rs){2,})\w*', re.I)


def clean(t):
    t = re.sub(r'@\w+|https?://\S+|#\w+|^\s*rt\b|\brt\b', ' ', t, flags=re.I)
    t = t.replace('\n', ' ').replace('“', '"').replace('”', '"').replace('’', "'")
    t = re.sub(r'\s+', ' ', t).strip(' .,')
    return t


def lists():
    lang = os.path.join(ROOT, 'decoder', 'lang', 'pt')
    good = set(open(os.path.join(lang, 'dictionary.txt'), encoding='utf-8').read().split())
    with open(os.path.join(lang, 'words-casual.tsv'), encoding='utf-8') as f:
        for ln in f:
            w, _, r = ln.rstrip('\n').split('\t') if not ln.startswith('#') else ('', '', '')
            if r and int(r) < 30000:
                good.add(w)
    with open(os.path.join(lang, 'misspelled-casual.tsv'), encoding='utf-8') as f:
        bad = {ln.split('\t')[0] for ln in f if not ln.startswith('#')}
    return good - bad


def main():
    good = lists()
    rows, keep = [], []
    for r in csv.DictReader(open(sys.argv[1], encoding='utf-8')):
        t = clean(r['text'])
        if not t:
            continue
        rows.append(t)
        # the memory: tweets without slurs or insults whose every word is written right (no "nao", no "voce")
        hateful = any(float(r[k] or 0) > 0 for k in ('homophobia', 'insult', 'racism', 'misogyny', 'xenophobia'))
        words = re.findall(r"[a-záàâãéêíóôõúüç]+", t.lower())
        if not hateful and words and all(w in good for w in words):
            keep.append(t)
    random.Random(7).shuffle(rows)
    test, rest = [], []
    keep = set(keep)
    for t in rows:
        if len(test) < 200 and 3 <= len(t.split()) <= 14 and all(c in OK for c in t.lower()) and '!' not in t and '?' not in t:
            test.append(t.lower())
        else:
            if t in keep:
                rest.append(t)
    with open(os.path.join(HERE, 'tweets-test.txt'), 'w', encoding='utf-8') as f:
        f.write('# 200 tweets of ToLD-Br (CC BY-SA 4.0), cleaned and in lower case, kept out of memory-casual.txt\n')
        f.write('\n'.join(test) + '\n')
    with open(os.path.join(ROOT, 'decoder', 'lang', 'pt', 'memory-casual.txt'), 'w', encoding='utf-8') as f:
        f.write('\n\n'.join(rest) + '\n')
    print(len(test), len(rest))


if __name__ == '__main__':
    main()
