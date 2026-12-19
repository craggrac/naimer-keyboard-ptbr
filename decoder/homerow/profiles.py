# The apps you set up (apps.json in the support folder, written by naimer-keyboard config): for each, the text the
# model reads before your lines there. It is the mode's own text (casual or formal), then the prompts you picked for it
# (your typed prompts, fixed by `naimer-keyboard config`, from prompts.jsonl), then the lines you typed in that app with
# the keyboard, newest last. The model keeps what fits the app's amount of context, newest first.
import json
import os

from homerow import lang as LANG

SUPPORT = LANG.SUPPORT
APPS = os.path.join(SUPPORT, 'apps.json')
PROMPTS = os.path.join(SUPPORT, 'prompts.jsonl')
EDITS = os.path.join(SUPPORT, 'prompts-edits.json')
TYPED = os.path.join(SUPPORT, 'typed.jsonl')
# the amount of context: tokens of text before the lines (the model reads them once, when the app is first used)
CONTEXT = {'pouco': 800, 'normal': 2000, 'muito': 5000}
# on held-out prompts (tools/bench.py), 800 tokens read as well as 5000 at well under half the time a key
DEFAULT_CONTEXT = 'pouco'
PREFIX = 'app:'


def _json(path, default):
    try:
        with open(path, encoding='utf-8') as f:
            v = json.load(f)
        return v if isinstance(v, type(default)) else default
    except (OSError, ValueError):
        return default


def _lines(path):
    try:
        with open(path, encoding='utf-8') as f:
            for ln in f:
                try:
                    r = json.loads(ln)
                except ValueError:
                    continue
                if isinstance(r, dict):
                    yield r
    except OSError:
        return


def settings():
    s = _json(APPS, {})
    apps = s.get('apps') if isinstance(s.get('apps'), dict) else {}
    return dict(accents=s.get('accents', True) is not False, apps={k: v for k, v in apps.items() if isinstance(v, dict)})


def prompt_lines(sources, accents=True):
    """your typed prompts from these sources (None: all of them), fixed (and with accents, unless turned off), oldest first"""
    edits = _json(EDITS, {})
    got = []
    for r in _lines(PROMPTS):
        e = edits.get(r.get('hash')) or {}
        if (e.get('kind') or r.get('kind')) != 'typed' or (sources is not None and r.get('source') not in sources) or e.get('skip'):
            continue
        t = e.get('text') or (r.get('accented') if accents else None) or r.get('fixed') or r.get('text')
        if isinstance(t, str) and t.strip():
            got.append((when(r.get('time')), ' '.join(t.split())))
    got.sort(key=lambda x: x[0])
    return [t for _, t in got]


def when(t):
    """a prompt's time in seconds: the stores keep seconds, milliseconds or an ISO date"""
    try:
        x = float(t)
        return x / 1000 if x > 1e11 else x
    except (TypeError, ValueError):
        pass
    try:
        import datetime
        return datetime.datetime.fromisoformat(str(t).replace('Z', '+00:00')).timestamp()
    except ValueError:
        return 0.0


def typed_lines(app):
    return [r['text'].strip() for r in _lines(TYPED)
            if r.get('kind') == PREFIX + app and r.get('ended') and isinstance(r.get('text'), str) and r['text'].strip()]


def _write_private(path, text):
    os.makedirs(SUPPORT, mode=0o700, exist_ok=True)
    fd = os.open(path + '.tmp', os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, 'w', encoding='utf-8') as f:
        f.write(text)
    os.replace(path + '.tmp', path)


def _mode_text(mode):
    p = LANG.path('front-%s.txt' % mode) if mode in LANG.MODES else None
    try:
        with open(p, encoding='utf-8') as f:
            return [x.strip() for x in f if x.strip()]
    except (OSError, TypeError):
        return []


def memory_file():
    """every typed prompt you kept (fixed, from any source), written as a text the decoder's word memory reads, one prompt
    a chat; None when there are none. The memory makes the words and word runs you use likelier in every app."""
    s = settings()
    if _json(APPS, {}).get('memory') is False or os.environ.get('NAIMER_PROMPT_MEMORY') == '0':
        return None
    lines = prompt_lines(None, s['accents'])
    if not lines:
        return None
    path = os.path.join(SUPPORT, 'memory-prompts.txt')
    _write_private(path, '\n\n'.join(lines) + '\n')
    return path


def places():
    """(place name, text file, tokens) for every app switched on, its text file written anew"""
    s = settings()
    out = []
    for app, c in sorted(s['apps'].items()):
        if c.get('on') is False or not app or ',' in app or '=' in app:
            continue
        lines = _mode_text(c.get('mode') if c.get('mode') in LANG.MODES else LANG.MODE)
        sources = [x for x in c.get('sources') or () if isinstance(x, str)]
        if sources:
            lines += prompt_lines(sources, s['accents'])
        if c.get('typed', True) is not False:
            lines += typed_lines(app)
        path = os.path.join(SUPPORT, 'place-%s.txt' % ''.join(ch if ch.isalnum() or ch in '.-_' else '_' for ch in app))
        _write_private(path, '\n'.join(lines) + '\n')
        out.append((PREFIX + app, path, CONTEXT.get(c.get('context'), CONTEXT[DEFAULT_CONTEXT])))
    return out


def apps():
    """the apps with a place of their own, from the environment the decoder set when it opened"""
    return {x for x in os.environ.get('HOMEROW_PROFILE_APPS', '').split(',') if x}
