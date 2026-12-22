"""Slips of the thumb on the ten columns, and the targets the noisy encoder learns from them.

A line of text is typed as its keys (cols.positions); some of its words get one slip, the four the keyboard's typo
corrector knows (ios/Keyboard/TypoCorrector.swift):

    beside    a key of the word is the column next to it (left or right, Shift kept)
    missed    a key of the word is not typed
    repeated  a key of the word is typed twice
    swapped   two neighbouring keys of the word (different ones) are typed in the other order

The encoder reads the keys typed and learns, at every position, two things (the edits that turn the keys typed into
the text meant):

    sub[i]  the character meant at key position i (any of net.OUT, not only its column's readings), or DEL for a key
            typed twice; spaces and literals are given (IGNORE)
    ins[i]  the character meant right before position i and not typed (a key missed), or NONE; at every position,
            spaces and literals included, so a word's last key missed is the one before the space after it

The decoder scores a word against the keys of a piece as the best alignment of these (tiny/py/ref.py edit_score).
"""
import os
import sys

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(os.path.dirname(HERE), 'py'))
import cols  # noqa: E402
import net  # noqa: E402

NOUT = len(net.OUT)
DEL = NOUT          # sub: the key was typed twice (it stands for no character)
NONE = NOUT         # ins: nothing missing before this position
NCLS = NOUT + 1
IGNORE = net.IGNORE
KINDS = ('beside', 'missed', 'repeated', 'swapped')
# how often each kind is drawn: the corrector's priors (TypoCorrector.Slip.log: -6.2 for beside/missed, -6.9 for the
# others, about twice as likely)
KIND_P = np.array([1 / 3, 1 / 3, 1 / 6, 1 / 6])


def key_pos(p):
    return isinstance(p, tuple)


def words_of(pos):
    """[(start, end)] of runs of key positions whose characters are letters (the words a slip may fall in)"""
    out, i = [], 0
    while i < len(pos):
        if key_pos(pos[i]):
            j = i
            while j < len(pos) and key_pos(pos[j]):
                j += 1
            out.append((i, j))
            i = j
        else:
            i += 1
    return out


def slip(keys, kind, rng):
    """keys: [(column, shift)] of one word, the chars meant ch: returns (typed keys, sub targets, ins targets) as lists
    of per-position meanings over the typed keys, or None when the word has no place for this slip:
    sub: index into the word's characters meant at that typed key, or -1 for DEL
    ins: index of a character missing right before that typed key, -1 for none; plus one more entry for the position
    after the word (a last key missed)."""
    n = len(keys)
    at = int(rng.integers(n))
    if kind == 'beside':
        k, s = keys[at]
        c = cols.KEYS.index(k) + (1 if rng.random() < 0.5 else -1)
        if not 0 <= c < len(cols.KEYS):
            return None
        typed = list(keys)
        typed[at] = (cols.KEYS[c], s)
        return typed, list(range(n)), [-1] * (n + 1)
    if kind == 'missed':
        if n < 2:
            return None
        typed = keys[:at] + keys[at + 1:]
        sub = [j for j in range(n) if j != at]
        ins = [-1] * n
        ins[at] = at  # before the typed key now at `at` (or after the word, at == n - 1 -> index n - 1 == len(typed))
        return typed, sub, ins
    if kind == 'repeated':
        typed = keys[:at + 1] + [keys[at]] + keys[at + 1:]
        sub = list(range(at + 1)) + [-1] + list(range(at + 1, n))
        return typed, sub, [-1] * (n + 2)
    if kind == 'swapped':
        if at + 1 >= n or keys[at] == keys[at + 1]:
            return None
        typed = list(keys)
        typed[at], typed[at + 1] = typed[at + 1], typed[at]
        return typed, list(range(n)), [-1] * (n + 1)
    raise ValueError(kind)


def noisy(text, rng, p_word=0.2, p_clean_line=0.25, min_len=2, p_trail=0.3):
    """(input ids, sub targets, ins targets, slipped word spans in the typed line) for a line with slips"""
    pos = cols.positions(text)
    chars = list(text)
    spans = words_of(pos)
    clean = rng.random() < p_clean_line
    trail = rng.random() < p_trail
    out_pos, sub, ins, slipped = [], [], [], []
    i = 0
    pending_ins = NONE  # a character missed at the end of the previous word, for the next position
    for (a, b) in spans + [(len(pos), len(pos))]:
        while i < a:  # spaces and literals between words
            out_pos.append(pos[i])
            sub.append(IGNORE)
            ins.append(pending_ins)
            pending_ins = NONE
            i += 1
        if a == len(pos):
            break
        word = pos[a:b]
        meant = [net.OUT_ID[c] for c in chars[a:b]]
        got = None
        if not clean and b - a >= min_len and rng.random() < p_word:
            kind = KINDS[rng.choice(4, p=KIND_P)]
            got = slip(word, kind, rng)
        if got is None:
            typed, s_idx, i_idx = word, list(range(b - a)), [-1] * (b - a + 1)
        else:
            typed, s_idx, i_idx = got
            slipped.append((len(out_pos), len(out_pos) + len(typed)))
        for j, k in enumerate(typed):
            out_pos.append(k)
            sub.append(DEL if s_idx[j] < 0 else meant[s_idx[j]])
            ins.append(pending_ins if j == 0 else NONE)
            pending_ins = NONE
            if i_idx[j] >= 0:
                ins[-1] = meant[i_idx[j]]
        if i_idx[len(typed)] >= 0:
            pending_ins = meant[i_idx[len(typed)]]
        i = b
    if pending_ins != NONE or trail:
        out_pos.append(' ')
        sub.append(IGNORE)
        ins.append(pending_ins)
    inp = np.array([net.key_id(p) for p in out_pos], dtype=np.uint8)
    return inp, np.array(sub, dtype=np.int16), np.array(ins, dtype=np.int16), slipped


def check():
    """the targets rebuild the text meant from the keys typed"""
    rng = np.random.default_rng(0)
    lines = ['Tudo bem? vou ver isso amanhã', 'oq vc acha do wasm', 'a casa é azul, né', 'teclado novo 123 ok']
    inv = {v: k for k, v in net.OUT_ID.items()}
    for n in range(4000):
        t = lines[n % len(lines)]
        inp, sub, ins, _ = noisy(t, rng, p_word=0.6, p_clean_line=0.0)
        pos = []
        for i, x in enumerate(inp):
            if ins[i] != NONE:
                pos.append(inv[int(ins[i])])
            if sub[i] == IGNORE:
                pos.append(' ' if x == net.SPACE else None)
            elif sub[i] != DEL:
                pos.append(inv[int(sub[i])])
        # literals come back as None: compare the rest
        got = ''.join('?' if c is None else c for c in pos).rstrip(' ')
        want = ''.join('?' if (c != ' ' and c not in cols.KEY_OF) else c for c in t)
        assert got == want, (t, got)
    print('noise.check: ok')


if __name__ == '__main__':
    check()
