# The prompts you sent to coding agents on this computer, read from where each agent keeps them (T3 Code, Claude Code,
# Codex, omp, opencode), for the text the keyboard reads before your lines in the apps you pick.
# Only reads: every store is opened read-only and nothing in it changes.
import json
import os
import re
import sqlite3

HOME = os.path.expanduser('~')


def _db(path):
    if not os.path.isfile(path):
        return None
    try:
        return sqlite3.connect('file:%s?mode=ro' % path, uri=True, timeout=5)
    except sqlite3.Error:
        return None


def _jsonl(path):
    try:
        with open(path, encoding='utf-8', errors='replace') as f:
            for ln in f:
                try:
                    yield json.loads(ln)
                except ValueError:
                    continue
    except OSError:
        return


def t3():
    c = _db(os.path.join(HOME, '.t3/userdata/statev2.sqlite'))
    if c is None:
        return
    seen = set()
    rows = c.execute("select payload_json, occurred_at from orchestration_events where event_type='message.updated' "
                     "and json_extract(payload_json,'$.createdBy')='user' and json_extract(payload_json,'$.role')='user' "
                     "order by sequence desc")
    for raw, at in rows:
        try:
            p = json.loads(raw)
        except ValueError:
            continue
        mid = p.get('id')
        # a message is saved again on every change: its newest version only
        if mid in seen or not isinstance(p.get('text'), str):
            continue
        seen.add(mid)
        yield dict(source='t3', id='t3:%s' % mid, time=at or '', text=p['text'])


def claude():
    for r in _jsonl(os.path.join(HOME, '.claude/history.jsonl')):
        t = r.get('display')
        if not isinstance(t, str):
            continue
        # pasted blocks stand in the prompt as "[Pasted text #1 +20 lines]": only what was typed around them
        t = re.sub(r'\[Pasted text #\d+[^\]]*\]|\[Image #\d+\]', ' ', t)
        yield dict(source='claude', id='claude:%s:%s' % (r.get('sessionId', ''), r.get('timestamp', '')),
                   time=str(r.get('timestamp', '')), text=t)


def codex():
    for r in _jsonl(os.path.join(HOME, '.codex/history.jsonl')):
        if isinstance(r.get('text'), str):
            yield dict(source='codex', id='codex:%s:%s' % (r.get('session_id', ''), r.get('ts', '')),
                       time=str(r.get('ts', '')), text=r['text'])


def omp():
    c = _db(os.path.join(HOME, '.omp/agent/history.db'))
    if c is None:
        return
    for i, t, at in c.execute('select id, prompt, created_at from history order by id'):
        yield dict(source='omp', id='omp:%s' % i, time=str(at), text=t)


def opencode():
    c = _db(os.path.join(HOME, '.local/share/opencode/opencode.db'))
    if c is None:
        return
    q = ("select m.id, m.time_created, group_concat(json_extract(p.data,'$.text'), char(10)) from message m "
         "join part p on p.message_id = m.id where json_extract(m.data,'$.role')='user' "
         "and json_extract(p.data,'$.type')='text' and coalesce(json_extract(p.data,'$.synthetic'),0)=0 "
         "group by m.id order by m.time_created")
    for mid, at, t in c.execute(q):
        if t:
            yield dict(source='opencode', id='opencode:%s' % mid, time=str(at), text=t)


SOURCES = {'t3': ('T3 Code', t3), 'claude': ('Claude Code', claude), 'codex': ('Codex', codex), 'omp': ('omp', omp),
           'opencode': ('opencode', opencode)}

# ---- what of a prompt was typed by you

TAG = re.compile(r'<([a-z][\w-]*)\b[^>]*/>|<([a-z][\w-]*)\b[^>]*>.*?</\2>', re.S)
URL = re.compile(r'\S*(https?://|www\.)\S*')
PATHLIKE = re.compile(r'(^|\s)(~|\.{0,2})/[\w.\-/~]+|\b[\w\-]+\.(py|ts|tsx|js|json|md|sh|rs|go|toml|yml|yaml|lua|txt|log|sqlite|db)\b')
CODEISH = re.compile(r'[{}\[\];=<>$|`\\]')


def typed_part(text):
    """the prompt without what was pasted into it or added by the agent: tags, code, logs, links; None if nothing is left"""
    if not isinstance(text, str):
        return None
    t = text.replace('\r', '')
    if '```' in t:
        t = re.sub(r'```.*?(```|$)', ' ', t, flags=re.S)
    t = TAG.sub(' ', t)
    keep = []
    for ln in t.split('\n'):
        s = ln.strip()
        if not s:
            continue
        letters = sum(c.isalpha() for c in s)
        if letters < 0.6 * len(s.replace(' ', '')) or len(CODEISH.findall(s)) > 2:
            continue      # a line of code, a log or a table
        if s[:1] in '/$#>|-*0123456789' and (s[:1] != '/' or ' ' not in s):
            if s[:1] == '/':
                continue  # a command (/model)
        keep.append(s)
    if len(keep) > 6:
        return None       # a pasted text, not a message
    t = ' '.join(keep)
    t = URL.sub(' ', t)
    t = PATHLIKE.sub(' ', t)
    t = re.sub(r'\s+', ' ', t).strip()
    words = t.split()
    if len(words) < 3 or len(t) > 900:
        return None
    if t.startswith('/'):
        return None
    return t


def collect(sources=None):
    """every source's prompts, the typed part of each, once per text"""
    out, seen = [], set()
    for name in sources or SOURCES:
        try:
            rows = list(SOURCES[name][1]())
        except sqlite3.Error:
            continue
        for r in rows:
            t = typed_part(r['text'])
            if t is None:
                continue
            k = t.lower()
            if k in seen:
                continue
            seen.add(k)
            r['text'] = t
            out.append(r)
    return out


if __name__ == '__main__':
    import collections
    rows = collect()
    print(collections.Counter(r['source'] for r in rows))
