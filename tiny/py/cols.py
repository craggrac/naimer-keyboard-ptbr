"""Text -> the ten-column keys the pt-BR keyboard sends (QWERTY layout, both hands), as tools/eval_decoder.py types it.

The columns are named by the decoder's home keys (decoder/homerow/keymap.py), left to right:

    a=QAZ s=WSX e=EDC t=RFV g=TGB y=YHN n=UJM i=IK, o=OL. h=P;/'

and each accented letter is one more reading of its base letter's column (decoder/homerow/lang.py ACCENTED):
á à â ã -> a; é ê -> e (EDC); ç -> e (EDC, the c's column); í -> i; ó ô õ -> o; ú ü -> n (UJM).

A typed line is a list of positions: a space, a key (column, shift) or a literal character. Shift is pressed for a capital
and for the shifted symbols : ? " < > (on the P;/' , IK, and OL. columns). Characters no column holds (digits, -, !, ...)
are typed as they are, so the decoder knows them; eval_decoder sends them "fixed" the same way.

The compact form writes a key as its home-key letter, upper case when shifted, so "Venda sem?" -> "Teyea senH".
"""

KEYS = 'asetgynioh'
COLUMNS = {'a': 'qazáàâã', 's': 'wsx', 'e': 'edcéêç', 't': 'rfv', 'g': 'tgb', 'y': 'yhn', 'n': 'ujmúü', 'i': 'ik,í',
           'o': 'ol.óôõ', 'h': "p;/'"}
SHIFTED = {':': ';', '?': '/', '"': "'", '<': ',', '>': '.'}
KEY_OF = {}
for _k, _chars in COLUMNS.items():
    for _c in _chars:
        KEY_OF[_c] = _k
        if _c.isalpha():
            KEY_OF[_c.upper()] = _k
for _s, _b in SHIFTED.items():
    KEY_OF[_s] = KEY_OF[_b]
# what a column reads as with and without shift: letters and the punctuation on it
READS = {(k, False): [c for c in COLUMNS[k]] for k in KEYS}
READS.update({(k, True): [SHIFTED_INV for SHIFTED_INV, b in SHIFTED.items() if KEY_OF[b] == k] +
              [c.upper() for c in COLUMNS[k] if c.isalpha()] for k in KEYS})
PUNCT = {kv: [c for c in cs if not c.isalpha()] for kv, cs in READS.items()}
PUNCT = {kv: cs for kv, cs in PUNCT.items() if cs}


def is_shifted(c):
    return c.isupper() or c in SHIFTED


def positions(text):
    """[' ' | (key, shift) | literal char] for each character of text"""
    out = []
    for c in text:
        if c == ' ':
            out.append(' ')
        elif c in KEY_OF:
            out.append((KEY_OF[c], is_shifted(c)))
        else:
            out.append(c)
    return out


def compact(text):
    return ''.join(p if isinstance(p, str) else (p[0].upper() if p[1] else p[0]) for p in positions(text))


def code(word):
    """the column string of a lower-case word, shift aside (None if a character is on no column)"""
    try:
        return ''.join(KEY_OF[c] for c in word)
    except KeyError:
        return None


def reads(text, pos):
    """does text read as the typed positions: each character one of its column's readings with that shift"""
    return len(text) == len(pos) and all(
        c == p if isinstance(p, str) else c in READS[p] for c, p in zip(text, pos))


if __name__ == '__main__':
    import sys
    for line in sys.stdin:
        print(compact(line.rstrip('\n')))
