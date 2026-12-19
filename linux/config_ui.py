# naimer-keyboard config: the settings page, served on 127.0.0.1 only and opened in your browser.
# For each app: on or off, casual or formal, how much context, which of your prompts it reads, screen reading.
# For your prompts: bring them in from the coding agents, have DeepSeek sort and fix them, look at each one and skip or
# edit it. "Aplicar" restarts the keyboard's service, which builds each app's text when it loads.
import http.server
import json
import os
import re
import secrets
import shutil
import subprocess
import sys
import threading
import time
import urllib.parse
import webbrowser

ROOT = os.path.dirname(os.path.abspath(__file__))
RT = os.path.expanduser(os.environ.get('NAIMER_RT') or '~/.local/share/naimer-keyboard/rt')
SUPPORT = os.path.expanduser(os.environ.get('NAIMER_SUPPORT') or '~/.local/share/naimer-keyboard/support')
os.environ['NAIMER_SUPPORT'] = SUPPORT
sys.path.insert(0, RT)
sys.path.insert(0, ROOT)
import correct  # noqa: E402
import prompts  # noqa: E402
from homerow import profiles  # noqa: E402

APPS = os.path.join(SUPPORT, 'apps.json')
SEEN = os.path.join(SUPPORT, 'seen-apps.json')
STORE = profiles.PROMPTS
EDITS = profiles.EDITS
SERVICE = 'naimer-keyboard.service'
FLAG = '--force-renderer-accessibility'
DESKTOP_DIRS = [os.path.expanduser('~/.local/share/applications'), '/usr/local/share/applications', '/usr/share/applications']
IDLE = 30 * 60
TOKEN = secrets.token_urlsafe(16)
last_seen = time.monotonic()
job = dict(running=False, done=0, total=0, error=None, finished=None)
lock = threading.Lock()


def read_json(path, default):
    try:
        with open(path, encoding='utf-8') as f:
            v = json.load(f)
        return v if isinstance(v, type(default)) else default
    except (OSError, ValueError):
        return default


def write_json(path, value):
    os.makedirs(SUPPORT, mode=0o700, exist_ok=True)
    fd = os.open(path + '.tmp', os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, 'w', encoding='utf-8') as f:
        json.dump(value, f, ensure_ascii=False, indent=1)
    os.replace(path + '.tmp', path)


def hypr_clients():
    try:
        out = subprocess.run(['hyprctl', 'clients', '-j'], capture_output=True, timeout=2).stdout
        return [c for c in json.loads(out or b'[]') if c.get('class')]
    except (OSError, ValueError, subprocess.SubprocessError):
        return []


def desktop_entries():
    """launchers by the window class they open (StartupWMClass, or the file name)"""
    out = {}
    for d in reversed(DESKTOP_DIRS):
        try:
            names = os.listdir(d)
        except OSError:
            continue
        for n in names:
            if not n.endswith('.desktop'):
                continue
            p = os.path.join(d, n)
            try:
                with open(p, encoding='utf-8', errors='replace') as f:
                    text = f.read()
            except OSError:
                continue
            main = text.split('\n[', 1)[0]
            name = re.search(r'^Name=(.*)$', main, re.M)
            wm = re.search(r'^StartupWMClass=(.*)$', main, re.M)
            entry = dict(path=p, name=name.group(1).strip() if name else n[:-8], flag=FLAG in main)
            out[n[:-8].lower()] = entry
            if wm:
                out[wm.group(1).strip().lower()] = entry
    return out


def probe():
    """how much of each window's text AT-SPI shows, by process (a Chromium or Electron app shows none without FLAG)"""
    try:
        out = subprocess.run(['/usr/bin/python3', os.path.join(ROOT, 'screen.py'), '--probe'], capture_output=True,
                             timeout=8).stdout
        return {int(k): v for k, v in json.loads(out or b'{}').items()}
    except (OSError, ValueError, subprocess.SubprocessError):
        return {}


def state():
    s = read_json(APPS, {})
    apps = s.get('apps') if isinstance(s.get('apps'), dict) else {}
    seen = read_json(SEEN, {})
    entries = desktop_entries()
    running = {}
    for c in hypr_clients():
        running.setdefault(c['class'], c)
    seen_by_pid = probe()
    listed = []
    for cls in sorted(set(apps) | set(seen) | set(running), key=str.lower):
        e = entries.get(cls.lower())
        r = running.get(cls)
        p = seen_by_pid.get(r.get('pid')) if r else None
        listed.append(dict(app=cls, name=(e or {}).get('name') or (r or {}).get('title') or seen.get(cls, {}).get('title') or cls,
                           config=apps.get(cls), running=bool(r),
                           screen_state=None if p is None else ('reads' if p.get('nodes', 0) > 3 else 'blind'),
                           launcher=(e or {}).get('path'), flagged=bool((e or {}).get('flag'))))
    counts = {}
    for r in read_jsonl(STORE):
        k = counts.setdefault(r.get('source'), dict(typed=0, voice=0, other=0))
        if r.get('kind') in k:
            k[r['kind']] += 1
    return dict(accents=s.get('accents', True) is not False, screen=s.get('screen', True) is not False,
                memory=s.get('memory', True) is not False, apps=listed,
                sources={k: dict(name=v[0], **counts.get(k, dict(typed=0, voice=0, other=0))) for k, v in prompts.SOURCES.items()},
                contexts=profiles.CONTEXT, job=dict(job), model=correct.MODEL)


def read_jsonl(path):
    try:
        with open(path, encoding='utf-8') as f:
            for ln in f:
                try:
                    yield json.loads(ln)
                except ValueError:
                    pass
    except OSError:
        return


def prompt_list(source, kind):
    edits = read_json(EDITS, {})
    rows = [dict(hash=r['hash'], source=r.get('source'), kind=r.get('kind'), when=profiles.when(r.get('time')),
                 text=r.get('text'), fixed=r.get('fixed'), accented=r.get('accented'), edit=edits.get(r['hash']))
            for r in read_jsonl(STORE)
            if 'hash' in r and (not source or r.get('source') == source) and (not kind or r.get('kind') == kind)]
    rows.sort(key=lambda r: -r['when'])
    return rows


def preview(app):
    s = read_json(APPS, {})
    c = (s.get('apps') or {}).get(app)
    if not isinstance(c, dict):
        return dict(lines=[], chars=0, tokens=0, fits=0)
    lines = profiles._mode_text(c.get('mode') or 'casual')
    lines += profiles.prompt_lines([x for x in c.get('sources') or ()], s.get('accents', True) is not False)
    if c.get('typed', True) is not False:
        lines += profiles.typed_lines(app)
    budget = profiles.CONTEXT.get(c.get('context'), profiles.CONTEXT[profiles.DEFAULT_CONTEXT])
    # about 3.2 characters a token for this model's Portuguese: the newest lines that fit
    fits, n = 0, 0
    for x in reversed(lines):
        n += len(x) + 1
        if n / 3.2 > budget:
            break
        fits += 1
    return dict(lines=lines[-fits:][-60:], total=len(lines), fits=fits, budget=budget)


def run_import(sources):
    def progress(done, total):
        with lock:
            job.update(done=done, total=total)
    try:
        rows = prompts.collect(sources)
        correct.run(rows, STORE, progress)
        with lock:
            job.update(running=False, finished=time.time())
    except Exception as e:  # shown on the page: the key, the network, the answer
        with lock:
            job.update(running=False, error='%s: %s' % (type(e).__name__, str(e)[:300]))


def flag_launcher(app):
    """adds FLAG to the app's launcher (a copy in ~/.local/share/applications when it is a system one); the app reads
    it the next time it opens"""
    e = desktop_entries().get(app.lower())
    if e is None:
        return dict(ok=False, why='não achei o atalho (.desktop) desse app')
    src = e['path']
    mine = os.path.expanduser('~/.local/share/applications')
    dst = src if src.startswith(mine + '/') else os.path.join(mine, os.path.basename(src))
    with open(src, encoding='utf-8') as f:
        text = f.read()
    if FLAG in text:
        return dict(ok=True, path=dst)
    if dst == src and not os.path.exists(src + '.antes-naimer'):
        shutil.copy2(src, src + '.antes-naimer')

    def add(m):
        cmd = m.group(2)
        parts = cmd.split(' ', 1)
        return '%s%s %s%s' % (m.group(1), parts[0], FLAG, (' ' + parts[1]) if len(parts) > 1 else '')
    text = re.sub(r'^(Exec=)(.*)$', add, text, flags=re.M)
    os.makedirs(mine, exist_ok=True)
    with open(dst + '.tmp', 'w', encoding='utf-8') as f:
        f.write(text)
    os.replace(dst + '.tmp', dst)
    return dict(ok=True, path=dst, backup=src + '.antes-naimer' if dst == src else None)


def unflag_launcher(app):
    e = desktop_entries().get(app.lower())
    if e is None:
        return dict(ok=False, why='não achei o atalho')
    p = e['path']
    if os.path.exists(p + '.antes-naimer'):
        os.replace(p + '.antes-naimer', p)
    elif p.startswith(os.path.expanduser('~/.local/share/applications/')) and any(
            os.path.exists(os.path.join(d, os.path.basename(p))) for d in DESKTOP_DIRS[1:]):
        os.remove(p)      # our copy of a system launcher
    else:
        with open(p, encoding='utf-8') as f:
            text = f.read().replace(' ' + FLAG, '')
        with open(p, 'w', encoding='utf-8') as f:
            f.write(text)
    return dict(ok=True)


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def send(self, code, body, ctype='application/json'):
        data = body if isinstance(body, bytes) else json.dumps(body, ensure_ascii=False).encode()
        self.send_response(code)
        self.send_header('Content-Type', ctype + '; charset=utf-8')
        self.send_header('Content-Length', str(len(data)))
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(data)

    def allowed(self):
        global last_seen
        u = urllib.parse.urlparse(self.path)
        q = urllib.parse.parse_qs(u.query)
        ok = q.get('t', [''])[0] == TOKEN or self.headers.get('X-Token') == TOKEN
        if ok:
            last_seen = time.monotonic()
        return u, q, ok

    def do_GET(self):
        u, q, ok = self.allowed()
        if not ok:
            return self.send(403, {'error': 'token'})
        if u.path == '/':
            with open(os.path.join(ROOT, 'config.html'), 'rb') as f:
                return self.send(200, f.read().replace(b'__TOKEN__', TOKEN.encode()), 'text/html')
        if u.path == '/api/state':
            return self.send(200, state())
        if u.path == '/api/prompts':
            return self.send(200, prompt_list(q.get('source', [''])[0], q.get('kind', [''])[0]))
        if u.path == '/api/preview':
            return self.send(200, preview(q.get('app', [''])[0]))
        return self.send(404, {'error': 'not found'})

    def do_POST(self):
        u, q, ok = self.allowed()
        if not ok:
            return self.send(403, {'error': 'token'})
        try:
            body = json.loads(self.rfile.read(int(self.headers.get('Content-Length') or 0)) or b'{}')
        except ValueError:
            return self.send(400, {'error': 'json'})
        if u.path == '/api/settings':
            s = read_json(APPS, {})
            for k in ('accents', 'screen', 'memory'):
                if isinstance(body.get(k), bool):
                    s[k] = body[k]
            if isinstance(body.get('app'), str):
                apps = s.setdefault('apps', {})
                if body.get('config') is None:
                    apps.pop(body['app'], None)
                elif isinstance(body['config'], dict):
                    c = body['config']
                    apps[body['app']] = dict(
                        on=c.get('on', True) is not False,
                        mode=c.get('mode') if c.get('mode') in ('casual', 'formal') else 'casual',
                        context=c.get('context') if c.get('context') in profiles.CONTEXT else profiles.DEFAULT_CONTEXT,
                        sources=[x for x in c.get('sources') or () if x in prompts.SOURCES],
                        typed=c.get('typed', True) is not False, screen=c.get('screen', True) is not False)
            write_json(APPS, s)
            return self.send(200, {'ok': True})
        if u.path == '/api/edit':
            h = body.get('hash')
            if not isinstance(h, str):
                return self.send(400, {'error': 'hash'})
            edits = read_json(EDITS, {})
            e = {k: body[k] for k in ('skip', 'text', 'kind') if k in body and body[k] not in (None, '', False)}
            if e:
                edits[h] = e
            else:
                edits.pop(h, None)
            write_json(EDITS, edits)
            return self.send(200, {'ok': True})
        if u.path == '/api/import':
            with lock:
                if job['running']:
                    return self.send(409, {'error': 'já está importando'})
                job.update(running=True, done=0, total=0, error=None, finished=None)
            sources = [x for x in body.get('sources') or prompts.SOURCES if x in prompts.SOURCES]
            threading.Thread(target=run_import, args=(sources,), daemon=True).start()
            return self.send(200, {'ok': True})
        if u.path == '/api/apply':
            r = subprocess.run(['systemctl', '--user', 'restart', SERVICE], capture_output=True, text=True)
            return self.send(200, {'ok': r.returncode == 0, 'error': r.stderr.strip()[:300]})
        if u.path == '/api/launcher':
            app = body.get('app')
            if not isinstance(app, str):
                return self.send(400, {'error': 'app'})
            return self.send(200, flag_launcher(app) if body.get('on') else unflag_launcher(app))
        return self.send(404, {'error': 'not found'})


def main():
    srv = http.server.ThreadingHTTPServer(('127.0.0.1', int(os.environ.get('NAIMER_CONFIG_PORT') or 0)), Handler)
    url = 'http://127.0.0.1:%d/?t=%s' % (srv.server_address[1], TOKEN)
    print(url, flush=True)
    if os.environ.get('NAIMER_CONFIG_NO_BROWSER') in (None, '', '0'):
        webbrowser.open(url)

    def idle():
        while time.monotonic() - last_seen < IDLE or job['running']:
            time.sleep(30)
        srv.shutdown()
    threading.Thread(target=idle, daemon=True).start()
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == '__main__':
    main()
