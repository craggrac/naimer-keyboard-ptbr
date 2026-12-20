# The codes the decoder reads: one for each home key with and without Shift, one for any other character.
from homerow.keymap import CANDIDATES, HOME_KEYS, KEY_OF, SHIFTED
NL = 4
CHAR0 = 8
KEY0 = 103
KEYIDX = {k: i for i, k in enumerate(HOME_KEYS)}
SHIFT_CH = set(SHIFTED)

def needs_shift(c):
    return c.isupper() or c in SHIFT_CH
CANDS = {}
for _k in HOME_KEYS:
    CANDS[_k, 0] = ''.join((c for c in CANDIDATES[_k] if not needs_shift(c)))
    CANDS[_k, 1] = ''.join((c for c in CANDIDATES[_k] if needs_shift(c)))
# the characters a code can hold exactly ("known": a letter typed with its own key, or picked): printable ASCII, then
# the letters of the keys beyond it (Portuguese accents)
KNOWN_CHARS = [chr(o) for o in range(32, 127)] + sorted((c for c in KEY_OF if ord(c) > 126))
KNOWN_INDEX = {c: i for i, c in enumerate(KNOWN_CHARS)}
CHAR_TOKEN = {}
for _c, _k in KEY_OF.items():
    _s = int(needs_shift(_c))
    CHAR_TOKEN[_c] = (KEY0 + 2 * KEYIDX[_k] + _s, 1 + CANDS[_k, _s].index(_c))
