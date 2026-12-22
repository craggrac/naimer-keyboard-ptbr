#!/usr/bin/env python3
"""Build the compact offline PT-BR alternatives index bundled in the iPhone keyboard.

The index keeps the words of decoder/lang/pt/ (the Hunspell dictionary and the frequency list) grouped by
their ten-key column signature -- the same columns the PC keyboard uses (QAZ, WSX, EDC, RFV, TGB, YHN,
UJM, IK, OL, P).  A selected word is looked up by that signature, so viação and viadão (ç and d share a
column) are offered as alternatives to one another, without any hardcoded pairs.  The keyboard's typo corrector
(ios/Keyboard/TypoCorrector.swift) looks up the signatures one slip away from what was typed, and weighs the words it
finds by how often people write them.

Format (little endian):
  0..3   "NMPT"
  4      version (2)
  5..7   reserved (0)
  8..11  group count (UInt32)
  12..15 the sum of every word's count (UInt32)
  16..   offsets: group count + 1 UInt32 offsets into the group data
  data   groups sorted by signature; each group:
           count (UInt8), then count * (length UInt8, UTF-8 word, frequency UInt8)
         frequency is round(8 * log2(count + 1)): 0 for a dictionary word the frequency list does not have.
         The signature is not stored: every word of a group has the same one, so it is recomputed from
         the first word while binary searching.

Usage:
  ios/scripts/build_word_index.py [--out FILE] [--casual FILE] [--dictionary FILE]
                                  [--misspelled FILE ...]
With no paths it reads decoder/lang/pt/ from this repository and writes ios/Generated/ptbr-index.bin.
"""
import argparse
import math
import os
import struct
import sys
import unicodedata

MAGIC = b"NMPT"
VERSION = 2
MAX_WORDS_PER_GROUP = 12
MAX_WORD_BYTES = 255
# A word seen this often is one people write (TypoCorrector.commonEnough).
COMMON_ENOUGH = 200
# A form without the dictionary's accents, or with others, is a slip of the dictionary's when that is this much commoner.
SLIP_OF = 20

# Column order: QAZ, WSX, EDC, RFV, TGB, YHN, UJM, IK, OL, P (the ten home-row keys of the PC keyboard).
COLUMN = {}
for _col, _chars in enumerate((
        "qazáàâã", "wsx", "edcéêç", "rfv", "tgb", "yhn", "ujmúü", "ikí", "olóôõ", "p")):
    for _ch in _chars:
        COLUMN[_ch] = str(_col)


def signature(word):
    """The ten-key column signature of a word, or None when it has a character outside the columns."""
    word = unicodedata.normalize("NFC", word.lower())
    out = []
    has_letter = False
    for ch in word:
        if ch == "-":
            out.append("-")
            continue
        col = COLUMN.get(ch)
        if col is None:
            return None
        has_letter = True
        out.append(col)
    return "".join(out) if has_letter else None


def fold(word):
    return "".join(c for c in unicodedata.normalize("NFD", word) if unicodedata.category(c) != "Mn")


def read_frequencies(path):
    freq = {}
    with open(path, encoding="utf-8") as f:
        for line in f:
            if line.startswith("#") or not line.strip():
                continue
            parts = line.rstrip("\n").split("\t")
            if len(parts) < 2:
                continue
            word = parts[0].strip()
            if not word:
                continue
            try:
                count = int(parts[1])
            except ValueError:
                continue
            freq[word] = max(0, count)
    return freq


def read_word_list(path):
    words = set()
    with open(path, encoding="utf-8") as f:
        for line in f:
            if line.startswith("#") or not line.strip():
                continue
            word = line.strip().split("\t")[0].strip()
            if word:
                words.add(word)
    return words


def build_groups(freq, dictionary, misspelled):
    dict_folds = {}  # word of the dictionary without its accents -> the most any of them is seen
    for word in dictionary:
        key = fold(word)
        dict_folds[key] = max(dict_folds.get(key, 0), freq.get(word, 0))
    entries = {}  # word -> (frequency, is_dictionary)

    for word, count in freq.items():
        if word in misspelled:
            continue
        if word not in dictionary and (count < COMMON_ENOUGH or count * SLIP_OF < dict_folds.get(fold(word), 0)) \
                and fold(word) in dict_folds:
            # An accent/spelling slip of a dictionary word ("voçê" next to "você"): keep the real one. One people write
            # as much ("nós" next to "nos", "véi" next to "vei") is a word of its own.
            continue
        entries[word] = (count, False)

    for word in dictionary:
        if word in misspelled:
            continue
        old = entries.get(word)
        if old is None:
            entries[word] = (0, True)
        else:
            entries[word] = (old[0], True)

    groups = {}
    for word, (count, is_dict) in entries.items():
        sig = signature(word)
        if sig is None:
            continue
        if len(word.encode("utf-8")) > MAX_WORD_BYTES:
            continue
        groups.setdefault(sig, []).append((word, count, is_dict))

    for sig, items in groups.items():
        # the dictionary's words people write, then any other by how often they write it: a chat spelling (blz, vcs)
        # before a word of the dictionary hardly anyone writes
        items.sort(key=lambda item: (not (item[2] and item[1] >= COMMON_ENOUGH), -item[1], item[0]))
        groups[sig] = [(word, count) for word, count, _ in items[:MAX_WORDS_PER_GROUP]]
    return groups


def frequency_byte(count):
    return min(255, round(8 * math.log2(count + 1)))


def encode(groups):
    out_groups = bytearray()
    offsets = []
    for sig in sorted(groups):
        offsets.append(len(out_groups))
        words = groups[sig]
        out_groups.append(len(words))
        for word, count in words:
            raw = word.encode("utf-8")
            out_groups.append(len(raw))
            out_groups.extend(raw)
            out_groups.append(frequency_byte(count))
    offsets.append(len(out_groups))
    total = sum(count for words in groups.values() for _, count in words)
    header = MAGIC + bytes((VERSION, 0, 0, 0)) + struct.pack("<II", len(groups), total)
    table = b"".join(struct.pack("<I", off) for off in offsets)
    return header + table + bytes(out_groups)


def default_data_dir():
    here = os.path.dirname(os.path.abspath(__file__))
    return os.path.normpath(os.path.join(here, "..", "..", "decoder", "lang", "pt"))


def default_out():
    here = os.path.dirname(os.path.abspath(__file__))
    return os.path.normpath(os.path.join(here, "..", "Generated", "ptbr-index.bin"))


def main():
    data_dir = default_data_dir()
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out", default=default_out())
    ap.add_argument("--casual", default=os.path.join(data_dir, "words-casual.tsv"))
    ap.add_argument("--dictionary", default=os.path.join(data_dir, "dictionary.txt"))
    ap.add_argument("--misspelled", action="append", default=None,
                    help="word list of forms that are not real words (repeatable)")
    args = ap.parse_args()
    misspelled_files = args.misspelled
    if misspelled_files is None:
        # not misspelled-formal.tsv: it is this list and the chat spellings (vc, blz, kkkk), which people do write
        misspelled_files = [os.path.join(data_dir, "misspelled-casual.tsv")]

    freq = read_frequencies(args.casual)
    dictionary = read_word_list(args.dictionary)
    misspelled = set()
    for path in misspelled_files:
        if os.path.exists(path):
            misspelled |= read_word_list(path)

    groups = build_groups(freq, dictionary, misspelled)
    blob = encode(groups)
    out = args.out
    parent = os.path.dirname(os.path.abspath(out))
    os.makedirs(parent, exist_ok=True)
    tmp = out + ".tmp"
    with open(tmp, "wb") as f:
        f.write(blob)
    os.replace(tmp, out)
    words = sum(len(v) for v in groups.values())
    print("ptbr-index: %d groups, %d words, %d bytes -> %s" % (len(groups), words, len(blob), out))


if __name__ == "__main__":
    sys.exit(main())
