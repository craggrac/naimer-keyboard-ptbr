"""The public text the n-gram, the vocabulary and the lexicon of naimer.bin are built from (no personal text).

The same recipe as research/tiny phase 0, minus every personal token:

    lexicon    words-casual.tsv (242M-word frequency list) + dictionary.txt (Hunspell) + tweet words + subtitle words
               seen 3+ times in the first LEX_WORDS words of OpenSubtitles 2018 pt_br
    n-gram     tweets (memory-casual.txt + front-casual.txt) + the first OS_WORDS subtitle words; interpolated KN, order 3
    unigram    the frequency list for words, the corpus rate (scaled) for everything else

Text files: decoder/lang/pt (in this repository) and ~/.cache/naimer-tiny/os_ptbr_head.txt (the first 12M lines of the
OPUS OpenSubtitles v2018 mono pt_br text, CC BY-SA; NAIMER_OS_TEXT overrides the path).
"""
import collections
import os
import re

import numpy as np

import cols

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
PT = os.path.join(ROOT, 'decoder', 'lang', 'pt')
CACHE = os.path.expanduser('~/.cache/naimer-tiny')
OS_TEXT = os.path.expanduser(os.environ.get('NAIMER_OS_TEXT') or os.path.join(CACHE, 'os_ptbr_head.txt'))
TOKEN = re.compile(r"[^\W\d_]+|\d+|\S")
BOS, EOS, UNK, NUM = '<s>', '</s>', '<unk>', '<num>'


def mark(tok, glued):
    """punctuation glued to what comes before it in a space-separated piece is its own token ('+.' vs '.')"""
    return '+' + tok if glued and not tok.isalpha() and tok != '<num>' else tok


def lm_tokens(text):
    out = []
    for piece in text.split():
        for i, t in enumerate(TOKEN.findall(piece)):
            out.append(mark('<num>' if t.isdigit() else t.lower(), i > 0))
    return out


def lines_of(path):
    with open(path, encoding='utf-8') as f:
        return [l.strip() for l in f if l.strip() and not l.startswith('#')]


def freq_list():
    out = {}
    with open(os.path.join(PT, 'words-casual.tsv'), encoding='utf-8') as f:
        for l in f:
            if l.startswith('#'):
                continue
            w, c = l.rstrip('\n').split('\t')[:2]
            for t in lm_tokens(w):
                if t.isalpha():
                    out[t] = out.get(t, 0) + int(c)
    return out


def dictionary():
    return {t for w in lines_of(os.path.join(PT, 'dictionary.txt')) for t in lm_tokens(w) if t.isalpha()}


def tweet_lines():
    return lines_of(os.path.join(PT, 'memory-casual.txt')) + lines_of(os.path.join(PT, 'front-casual.txt'))


def subtitle_lines(max_words):
    out, n = [], 0
    with open(OS_TEXT, encoding='utf-8') as f:
        for l in f:
            l = l.strip().lstrip('-').strip()
            if not l:
                continue
            out.append(l)
            n += len(l.split())
            if n >= max_words:
                break
    return out


class Vocab:
    def __init__(self, tokens):
        self.itos = [BOS, EOS, UNK, NUM] + sorted(set(tokens) - {BOS, EOS, UNK, NUM})
        self.stoi = {t: i for i, t in enumerate(self.itos)}

    def __len__(self):
        return len(self.itos)

    def seq(self, lines):
        out = []
        for l in lines:
            out += [0, 0] + [self.stoi.get(t, 2) for t in lm_tokens(l)] + [1]
        return np.array(out, dtype=np.int64)


def build(lex_words_max=64e6, os_words=2e6, log=print):
    """(vocab, base unigram, lexicon {code: [ids]}, lexicon word ids, n-gram training ids)"""
    freq = freq_list()
    dic = dictionary()
    tw_lines = tweet_lines()
    subs = subtitle_lines(int(max(lex_words_max, os_words)))
    log('public text: %d tweet lines, %d subtitle lines' % (len(tw_lines), len(subs)))
    cnt = collections.Counter()
    tw = collections.Counter()
    for l in tw_lines:
        t = lm_tokens(l)
        tw.update(t)
        cnt.update(t)
    for l in subs:
        cnt.update(lm_tokens(l))
    punct = set(c for cs in cols.PUNCT.values() for c in cs)
    punct |= {'+' + c for c in punct}
    lex_words = set(freq) | dic | {w for w in tw if w.isalpha()} | {w for w, c in cnt.items() if c >= 3 and w.isalpha()}
    vocab = Vocab(lex_words | {w for w, c in cnt.items() if c >= 3} | set(tw) | punct)
    V = len(vocab)
    scale = sum(freq.values()) / max(1, sum(cnt.values()))
    base = np.full(V, 0.5)
    for w, c in freq.items():
        base[vocab.stoi[w]] += c
    for w, c in cnt.items():
        if not w.isalpha() and w in vocab.stoi:
            base[vocab.stoi[w]] += c * scale
    base_raw_sum = base.sum()
    base = base / base_raw_sum
    # lexicon: column code -> word ids, commonest first (ties by id, so the export is deterministic)
    idx = {}
    lex_ids = []
    for w in lex_words:
        i = vocab.stoi.get(w)
        if i is None:
            continue
        lex_ids.append(i)
        c = cols.code(w)
        if c is not None:
            idx.setdefault(c, []).append(i)
    idx = {c: sorted(ids, key=lambda i: (-base[i], i)) for c, ids in idx.items()}
    # n-gram text: the tweets, then subtitle lines up to os_words words (the line that crosses it included)
    n, k = 0, 0
    while k < len(subs) and n < os_words:
        n += len(subs[k].split())
        k += 1
    ids = vocab.seq(tw_lines + subs[:k])
    log('vocab %d, lexicon %d words / %d codes, n-gram text %d tokens (%d subtitle words)' % (
        V, len(lex_ids), len(idx), len(ids), n))
    return vocab, base, base_raw_sum, idx, np.array(sorted(lex_ids), dtype=np.int64), ids
