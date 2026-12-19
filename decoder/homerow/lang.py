# The language the keyboard writes (HOMEROW_LANG: en, the upstream keyboard, or pt, Brazilian Portuguese) and, for pt,
# the way it writes (the mode: casual, as in a chat, or formal). Their lists are in lang/LANG/ beside homerow/.
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SUPPORT = os.path.expanduser(os.environ.get('NAIMER_SUPPORT') or '~/Library/Application Support/Naimer Keyboard')
MODES = ('casual', 'formal')
# the letters with accents, each typed with its letter's key (á with a's key)
ACCENTED = {'a': 'áàâã', 'e': 'éê', 'i': 'í', 'o': 'óôõ', 'u': 'úü', 'c': 'ç'}


def _setting(env, name, default):
    v = os.environ.get(env, '').strip().lower()
    if not v:
        try:
            with open(os.path.join(SUPPORT, name), encoding='utf-8') as f:
                v = f.read().strip().lower()
        except OSError:
            v = ''
    return v or default


# this fork writes Portuguese unless told otherwise (HOMEROW_LANG=en, or "en" in the support folder's file lang)
LANG = _setting('HOMEROW_LANG', 'lang', 'pt')
if LANG not in ('en', 'pt'):
    LANG = 'en'
MODE = _setting('NAIMER_MODE', 'mode', 'casual')
if MODE not in MODES:
    MODE = 'casual'
PT = LANG == 'pt'


def path(name):
    """lang/LANG/NAME, or None where the language has no such file"""
    p = os.path.join(ROOT, 'lang', LANG, name)
    return p if os.path.exists(p) else None


def mode_path(name):
    """lang/LANG/NAME-MODE.EXT (front-casual.txt), else lang/LANG/NAME.EXT"""
    stem, ext = os.path.splitext(name)
    return path('%s-%s%s' % (stem, MODE, ext)) or path(name)
