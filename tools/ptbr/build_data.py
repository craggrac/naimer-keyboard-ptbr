#!/usr/bin/env python3
"""Builds decoder/lang/pt/ from public Brazilian Portuguese data.

    tools/ptbr/build_data.py DATA_DIR

DATA_DIR holds:
  pt_br_full.txt     FrequencyWords' count of OpenSubtitles 2018 (pt_br), https://github.com/hermitdave/FrequencyWords (CC BY-SA 4.0)
  told.csv           ToLD-Br's tweets, https://github.com/JAugusto97/ToLD-Br (CC BY-SA 4.0)
  hun_plain.txt      the words of LibreOffice's pt_BR Hunspell dictionary (VERO, LGPL/MPL), unmunched, without hyphens

It writes:
  words-casual.tsv   word, count in 242 million words, rank: subtitles, tweets and chat abbreviations (vc, pq, kkkk)
  words-formal.tsv   the same without the chat abbreviations
  dictionary.txt     the Hunspell words that people write (seen at least twice): never taken for a slip
  misspelled-casual.tsv, misspelled-formal.tsv
                     forms written wrong that pay for it: a common word without its accent ("nao", "voce"); in
                     formal, the chat abbreviations too
"""
import collections
import csv
import os
import re
import sys
import unicodedata

SCALE_TO = 242_000_000
LETTERS = 'a-záàâãéêíóôõúüç'
WORD = re.compile("[%s]+(?:-[%s]+)*" % (LETTERS, LETTERS))
# Chat abbreviations and spellings of spoken Portuguese, with how often they are written in 242 million words of chat
# (a judgment from their counts in the tweets, raised to what a chat writes)
CHAT = {
    'vc': 600000, 'vcs': 80000, 'voces': 0, 'tb': 120000, 'tbm': 150000, 'tmb': 20000, 'pq': 300000, 'oq': 60000,
    'td': 80000, 'tds': 20000, 'blz': 60000, 'vlw': 60000, 'flw': 20000, 'kkk': 150000, 'kkkk': 200000,
    'kkkkk': 150000, 'kkkkkk': 120000, 'kkkkkkk': 90000, 'kkkkkkkk': 60000, 'rsrs': 30000, 'rsrsrs': 10000,
    'hj': 120000, 'msm': 80000, 'mt': 100000, 'mto': 40000, 'mta': 20000, 'mts': 20000, 'cmg': 40000,
    'ctg': 20000, 'ctz': 40000, 'sla': 40000, 'tlgd': 10000, 'pfv': 20000, 'pfvr': 15000, 'obg': 40000,
    'obgd': 15000, 'nd': 50000, 'ngm': 40000, 'nn': 40000, 'dps': 40000, 'agr': 80000, 'aq': 50000,
    'qnd': 40000, 'qd': 20000, 'qdo': 15000, 'qm': 30000, 'vdd': 40000, 'mds': 40000, 'pqp': 20000,
    'fds': 10000, 'crlh': 10000, 'krl': 10000, 'tmj': 20000, 'slk': 10000, 'pdc': 10000, 'cvs': 5000,
    'bjs': 30000, 'bj': 20000, 'bjo': 20000, 'bjss': 5000, 'abs': 20000, 'add': 10000, 'eai': 40000,
    'eae': 30000, 'iae': 10000, 'opa': 60000, 'aff': 30000, 'affs': 5000, 'afe': 10000, 'uai': 20000,
    'oxe': 15000, 'oxi': 5000, 'vish': 20000, 'vixi': 15000, 'eita': 30000, 'tô': 400000, 'tá': 600000,
    'né': 300000, 'pra': 500000, 'pro': 200000, 'pros': 30000, 'cê': 30000, 'tava': 150000, 'tavam': 20000,
    'tamo': 40000, 'tamos': 20000, 'vamo': 50000, 'bora': 60000, 'daora': 20000, 'dahora': 10000,
    'mano': 100000, 'mina': 30000, 'véi': 20000, 'vei': 20000, 'zap': 20000, 'insta': 30000, 'rolê': 20000,
    'suave': 30000, 'tlg': 10000, 'fmz': 5000, 'dnv': 30000, 'cm': 30000, 'tô': 400000, 'pô': 30000,
}
# words from English that Brazilians write every day, kept whatever the subtitles count
LOANS = {w: 20000 for w in ('app apps link links post posts story stories live like likes print prints site sites email '
                            'emails online game games delivery feed reels meme memes crush fake news spoiler playlist podcast '
                            'youtube whatsapp instagram tiktok netflix spotify uber ifood pix wifi notebook mouse home office '
                            'call meet zoom login logout download upload backup mail chat bug deploy update').split()}
# accents that a form without them would not be read as a word of its own: these forms pay as misspellings
SLANG_FORMAL_BAD = [w for w in CHAT if w not in ('tá', 'né', 'pra', 'pro', 'pros', 'mano', 'mina', 'suave', 'opa', 'eita',
                                                  'bora', 'tava', 'tavam', 'insta', 'rolê', 'tô', 'pô', 'cê', 'uai')]


def fold(s):
    return ''.join(c for c in unicodedata.normalize('NFD', s) if unicodedata.category(c) != 'Mn')


def tweets(path):
    out = collections.Counter()
    with open(path, encoding='utf-8') as f:
        for row in csv.DictReader(f):
            t = row['text'].lower()
            t = re.sub(r'@\w+|https?://\S+|#\w+|\brt\b', ' ', t)
            out.update(WORD.findall(t))
    return out


def main():
    src = sys.argv[1]
    dst = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))), 'decoder', 'lang', 'pt')
    os.makedirs(dst, exist_ok=True)
    subs = collections.Counter()
    total = 0
    with open(os.path.join(src, 'pt_br_full.txt'), encoding='utf-8') as f:
        for ln in f:
            w, _, c = ln.rstrip('\n').rpartition(' ')
            if w and c.isdigit() and WORD.fullmatch(w):
                subs[w] += int(c)
                total += int(c)
    scale = SCALE_TO / total
    tw = tweets(os.path.join(src, 'told.csv'))
    tw_total = sum(tw.values())
    tw_scale = SCALE_TO / tw_total * 0.05
    hun = set()
    with open(os.path.join(src, 'hun_plain.txt'), encoding='utf-8') as f:
        for ln in f:
            w = ln.strip()
            if w:
                hun.add(w)
    # accented forms by their form without accents
    by_fold = collections.defaultdict(list)
    for w, c in subs.items():
        if fold(w) != w:
            by_fold[fold(w)].append((c, w))

    def unaccented_of_common(w):
        # w is a common word written without its accents ("nao"): its accented form is far more common
        if fold(w) != w or w in hun:
            return False
        best = max(by_fold.get(w, [(0, '')]))[0]
        return best > 0 and best > 20 * subs.get(w, 0)

    counts = collections.Counter()
    for w, c in subs.items():
        n = round(c * scale)
        if n >= 3:
            counts[w] = n
    for w, c in tw.items():
        if c >= 3 and len(w) > 1 and not unaccented_of_common(w):
            counts[w] = max(counts[w], round(c * tw_scale))
    # every word of some use with an accent, written without it ("solicitacao"), whether the subtitles have it or not
    bad = {w for w in counts if len(w) > 2 and unaccented_of_common(w) and w not in CHAT}
    bad |= {f for f, vs in by_fold.items() if len(f) > 2 and f not in CHAT and unaccented_of_common(f) and max(vs)[0] >= 30}
    bad = sorted(bad)
    for w in bad:
        counts.pop(w, None)
    # English words in the subtitles ("the", "you"): left out unless Portuguese writes them too (show, top, app)
    en = os.path.join(src, 'en_words.tsv')
    dropped = []
    if os.path.exists(en):
        with open(en, encoding='utf-8') as f:
            rows = [ln.rstrip('\n').split('\t') for ln in f if not ln.startswith('#')]
        for w, c, r in rows:
            if r and int(r) < 5000 and w in counts and w not in hun and w not in CHAT and counts[w] * 30 < int(c):
                dropped.append(w)
                del counts[w]
    for w, n in LOANS.items():
        counts[w] = max(counts.get(w, 0), n)
        if w in dropped:
            dropped.remove(w)
    print('English words left out: %d (e.g. %s)' % (len(dropped), ', '.join(dropped[:15])))

    def write_words(name, extra):
        c = collections.Counter(counts)
        for w, n in extra.items():
            if n:
                c[w] = max(c[w], n)
        ranked = [w for w, _ in c.most_common()]
        rank = {w: i for i, w in enumerate(ranked[:40000])}
        with open(os.path.join(dst, name), 'w', encoding='utf-8') as f:
            f.write('# How often people write a word in 242 million words, then its place among the 40,000 commonest; made by tools/ptbr/build_data.py.\n')
            f.write('# From FrequencyWords (OpenSubtitles 2018, pt_br; CC BY-SA 4.0, https://github.com/hermitdave/FrequencyWords) and the tweets of\n')
            f.write('# ToLD-Br (CC BY-SA 4.0, https://github.com/JAugusto97/ToLD-Br)%s.\n' % (', with chat abbreviations' if extra else ''))
            for w in ranked:
                f.write('%s\t%d\t%s\n' % (w, c[w], rank.get(w, '')))
        return len(ranked)

    n1 = write_words('words-casual.tsv', CHAT)
    n2 = write_words('words-formal.tsv', {})
    seen = {w for w, n in subs.items() if n >= 2}
    dic = sorted(w for w in hun if len(w) >= 3 and w.islower() and w in seen)
    with open(os.path.join(dst, 'dictionary.txt'), 'w', encoding='utf-8') as f:
        f.write('# The words of LibreOffice\'s pt_BR Hunspell dictionary (VERO, https://pt-br.libreoffice.org/projetos/vero; LGPL 3 / MPL 2) of three letters\n')
        f.write('# or more seen at least twice in OpenSubtitles 2018 (FrequencyWords): words.py never takes one for a slip of a commoner word.\n')
        for w in dic:
            f.write(w + '\n')
    for mode, more in (('casual', []), ('formal', SLANG_FORMAL_BAD)):
        with open(os.path.join(dst, 'misspelled-%s.tsv' % mode), 'w', encoding='utf-8') as f:
            f.write('# Forms that pay as misspellings: a common word without its accents (its accented form is 20 times as common in\n')
            f.write('# OpenSubtitles 2018), English words Portuguese does not write%s. Made by tools/ptbr/build_data.py.\n' % ('; chat abbreviations' if more else ''))
            for w in sorted(set(bad) | set(more) | set(w for w in dropped if len(w) > 2)):
                f.write(w + '\t\n')
    print('words: casual %d, formal %d; dictionary %d; unaccented misspellings %d (e.g. %s)' % (n1, n2, len(dic), len(bad), ', '.join(bad[:12])))


if __name__ == '__main__':
    main()
