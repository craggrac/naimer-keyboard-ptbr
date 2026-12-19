# What the keyboard learns from your typing: the lines you finish, kept in one file on this Mac only (naimer-keyboard learning).
import datetime
import json
import os
import sys
DIR = os.path.expanduser(os.environ.get('NAIMER_SUPPORT') or '~/Library/Application Support/Naimer Keyboard')
FILE = os.path.join(DIR, 'typed.jsonl')
OFF = os.path.join(DIR, 'learning-off')
EARLIER = os.path.join(DIR, 'typed-earlier.txt')
RECENT = os.path.join(DIR, 'typed-recent.txt')
SLIPS = os.path.join(DIR, 'slips.json')
RECENT_CHARS = 6500
KINDS = ('search', 'email', 'chat', 'prompt')
READ_BYTES = 8 << 20
CAP_BYTES = 8 << 20
KEEP_BYTES = 6 << 20

def on():
    return (sys.platform == 'darwin' or os.environ.get('NAIMER_SUPPORT')) and (not os.path.exists(OFF))

def _private_dir():
    os.makedirs(DIR, mode=448, exist_ok=True)
    os.chmod(DIR, 448)

def _write_private(path, text):
    _private_dir()
    fd = os.open(path + '.tmp', os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 384)
    with os.fdopen(fd, 'w', encoding='utf-8') as f:
        f.write(text)
    os.replace(path + '.tmp', path)

def _cap():
    try:
        if os.path.getsize(FILE) <= CAP_BYTES:
            return
        with open(FILE, 'rb') as f:
            f.seek(-KEEP_BYTES, 2)
            tail = f.read()
        cut = tail.find(b'\n')
        _write_private(FILE, tail[cut + 1:].decode('utf-8', 'replace'))
    except OSError:
        pass
WORD_OK = ('search', 'chat', 'email')

def worth_keeping(text, kind):
    t = text.strip() if isinstance(text, str) else ''
    if sum((c.isdigit() for c in t)) >= 6:
        return False
    return kind in WORD_OK or any((c.isspace() for c in t))

def add(text, corrected=None, ended=True, kind=None):
    if not ended or not on() or (not isinstance(text, str)) or (not text.strip()):
        return
    if not worth_keeping(text, kind):
        return
    try:
        _private_dir()
        rec = {'time': datetime.datetime.now().astimezone().isoformat(timespec='seconds'), 'text': text, 'ended': bool(ended)}
        if corrected:
            rec['corrected'] = corrected
        if kind in KINDS or (isinstance(kind, str) and kind.startswith('app:')):
            rec['kind'] = kind
        fd = os.open(FILE, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 384)
        with os.fdopen(fd, 'a', encoding='utf-8') as f:
            f.write(json.dumps(rec, ensure_ascii=False) + '\n')
        _cap()
    except Exception:
        pass

def _newest(lines, before=()):
    out, n = ([], 0)
    for t in (*reversed(lines), *reversed(before)):
        if n + len(t) + 1 > RECENT_CHARS and out:
            break
        out.append(t)
        n += len(t) + 1
    return '\n'.join(reversed(out)) + '\n'

def places(files):
    files = {'search': os.devnull, **files}
    return ','.join((k + '=' + files[k] if k in files else k for k in KINDS))

def personal_files():
    if not on() or not os.path.isfile(FILE):
        return (None, None, {})
    try:
        with open(FILE, 'rb') as f:
            size = f.seek(0, 2)
            f.seek(max(0, size - READ_BYTES))
            raw = f.read().decode('utf-8', 'replace')
        days, places, kinds = ({}, {}, [])
        for ln in raw.splitlines():
            try:
                r = json.loads(ln)
            except ValueError:
                continue
            if not isinstance(r, dict) or not r.get('ended') or (not isinstance(r.get('text'), str)) or (not r['text'].strip()):
                continue
            days.setdefault(str(r.get('time', ''))[:10], []).append(r['text'].strip())
            kinds.append((r.get('kind'), r['text'].strip()))
            if r.get('kind') in KINDS:
                places.setdefault(r['kind'], []).append(r['text'].strip())
        if not days:
            return (None, None, {})
        order = sorted(days)
        lines = [t for d in order for t in days[d]]
        _write_private(EARLIER, '\n\n'.join(('\n'.join(days[d]) for d in order)) + '\n')
        _write_private(RECENT, _newest(lines))
        files = {}
        for kind, ls in places.items():
            files[kind] = os.path.join(DIR, 'typed-' + kind + '.txt')
            _write_private(files[kind], _newest(ls, [t for k, t in kinds if k not in (kind, 'search')] if kind in ('email', 'chat') else ()))
        return (EARLIER, RECENT, files)
    except Exception:
        return (None, None, {})
