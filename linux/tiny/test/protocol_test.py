#!/usr/bin/env python3
"""naimer-tiny spoken to as naimer-core speaks to it (app/Sources/Core/Decoder.swift), in a support folder of its own.

    protocol_test.py NAIMER_TINY MODEL [--double]

--double: the stand-in TinyDecoder (linux/tiny/test/double), whose readings are known, so they are checked too; with a
real model only what any model must do is checked (the protocol, lengths, what you fixed, privacy of its output).
"""
import json
import os
import select
import shutil
import subprocess
import sys
import tempfile
import time
import unicodedata

COLUMNS = {'a': 'qazáàâã', 's': 'wsx', 'e': 'edcéêç', 't': 'rfv', 'g': 'tgb', 'y': 'yhn', 'n': 'ujmúü', 'i': 'ik,í',
           'o': 'ol.óôõ', 'h': "p;/'"}
SHIFTED = {':': ';', '?': '/', '"': "'", '<': ',', '>': '.'}
SHIFT_OF = {b: s for s, b in SHIFTED.items()}
KEY_OF = {}
for k, cs in COLUMNS.items():
    for c in cs:
        KEY_OF[c] = k
        if c.isalpha():
            KEY_OF[c.upper()] = k
for s, b in SHIFTED.items():
    KEY_OF[s] = KEY_OF[b]

failures = []


def check(ok, what):
    print(('ok   ' if ok else 'FAIL ') + what)
    if not ok:
        failures.append(what)


GRID = ('qwertyuiop', "asdfghjkl;", 'zxcvbnm,./')
NAMES = ('qwdfkjurl;', 'asetgynioh', 'zxcvbpm,./')


def named(text, hand):
    """what naimer-core sends for TEXT typed with all 26 keys (hand 'all') or one hand ('left', 'right': a key of the
    other half typed with its mirror): each key by its name (decoder/homerow/hands.py)"""
    out = []
    for c in text.lower():
        for r in range(3):
            if c in GRID[r]:
                j = GRID[r].index(c)
                if hand != 'all' and (j < 5) != (hand == 'left'):
                    j = 9 - j
                out.append(NAMES[r][j])
                break
        else:
            out.append(c)
    return ''.join(out)


def fold(s):
    return ''.join(c for c in unicodedata.normalize('NFD', s) if unicodedata.category(c) != 'Mn')


def keys(text):
    """typed and fixed as naimer-core sends a line typed with Shift for capitals (as tools/eval_decoder.py)"""
    typed, fixed = [], {}
    for i, c in enumerate(text):
        if c in (' ', '\n'):
            typed.append(c)
            if c == '\n':
                fixed[str(i)] = c
        elif c in KEY_OF:
            k = KEY_OF[c]
            typed.append(k)
            if c.isupper() or c in SHIFTED:
                fixed[str(i)] = ''.join(SHIFT_OF.get(x) or x.upper() for x in COLUMNS[k])
        else:
            typed.append(c)
            fixed[str(i)] = c
    return ''.join(typed), fixed


class Tiny:
    def __init__(self, exe, env, args=()):
        self.p = subprocess.Popen([exe, '-c', 'ignored', '--decoder', 'tiny', *args], stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env, text=True, bufsize=1)
        self.id = 0
        self.buf = b''
        self.hello = self.read(30)

    def read(self, timeout=10):
        # lines read off the descriptor itself: a buffered readline would keep the next answers where select cannot see
        end = time.monotonic() + timeout
        while b'\n' not in self.buf:
            if not select.select([self.p.stdout], [], [], max(0, end - time.monotonic()))[0]:
                raise SystemExit('naimer-tiny did not answer in %s s' % timeout)
            chunk = os.read(self.p.stdout.fileno(), 1 << 16)
            if not chunk:
                return None
            self.buf += chunk
        line, self.buf = self.buf.split(b'\n', 1)
        return json.loads(line)

    def send(self, *reqs):
        out = []
        for q in reqs:
            self.id += 1
            out.append(dict(q, id=self.id))
        self.p.stdin.write(''.join(json.dumps(q) + '\n' for q in out))
        self.p.stdin.flush()
        return [q['id'] for q in out]

    def ask(self, **q):
        (i,) = self.send(q)
        while True:
            r = self.read()
            if r is None:
                raise SystemExit('naimer-tiny stopped (exit %s)' % self.p.wait())
            if r.get('id') == i:
                return r

    def decode(self, text, **more):
        typed, fixed = keys(text)
        return self.ask(op='decode', typed=typed, fixed=fixed, live=True, slips=True, exact_shift=True, run=1,
                        run_offset=0, **more)

    def close(self):
        self.p.stdin.close()
        try:
            return self.p.wait(10)
        except subprocess.TimeoutExpired:
            self.p.kill()
            return None


def main():
    exe, model = sys.argv[1], sys.argv[2]
    double = '--double' in sys.argv
    tmp = tempfile.mkdtemp(prefix='naimer-tiny-proto-')
    try:
        run(exe, model, double, tmp)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    if failures:
        raise SystemExit('%d failed' % len(failures))
    print('protocol: all passed')


def run(exe, model, double, tmp):
    sup = os.path.join(tmp, 'support')
    os.makedirs(sup)
    json.dump({'apps': {'kitty': {'on': True, 'typed': True, 'sources': ['claude']},
                        'mail': {'on': True, 'typed': False, 'screen': False}}}, open(os.path.join(sup, 'apps.json'), 'w'))
    with open(os.path.join(sup, 'prompts.jsonl'), 'w') as f:
        f.write(json.dumps(dict(hash='v', source='claude', kind='voice', time=1, text='oq falado')) + '\n')
    base = {k: v for k, v in os.environ.items() if not k.startswith(('HOMEROW_', 'NAIMER_'))}
    env = dict(base, NAIMER_SUPPORT=sup, NAIMER_TINY_MODEL=model)
    words = os.path.join(tmp, 'words.tsv')
    open(words, 'w').write('lá\t900\t1\nlã\t25\t2\nraro\t3\t3\n')

    t = Tiny(exe, dict(env, NAIMER_TINY_WORDS=words))
    h = t.hello
    check(h.get('ready') is True and h.get('decoder') == 'tiny', 'ready: %s' % h)
    check('hand' not in h and h.get('hands') == 1, 'ten keys: no hand in the ready line, one hand within them taken')
    check(h.get('alternatives') is True and h.get('learn_file') is True and h.get('fixed') is True, 'what it takes')
    check(t.ask(op='ping').get('ok') is True, 'ping')

    # the ten keys, the PC's and the iPhone's (naimer-core's place 'iphone'): letters only, Shift a capital; a mark only
    # where it was typed as it is (its own key, the 123 plane: fixed to that one character)
    def letters_only(text, want):
        return len(text) == len(want) and all(
            g == w if not (w.isalpha() or w in KEY_OF) else g.isalpha() and g.isupper() == (w.isupper() or w in SHIFTED)
            for g, w in zip(text, want))
    want = 'Oi, tudo bem?'
    r = t.decode(want, context_app='kitty')
    check(isinstance(r.get('text'), str) and len(r['text']) == len(want), 'a reading as long as the keys: %r' % r.get('text'))
    check(r.get('by') == 'tiny' and isinstance(r.get('ms'), (int, float)), 'decode says who read it and how long it took')
    check(letters_only(r['text'], want), "the PC's ten keys: letters only, Shift a capital: %r" % r['text'])
    for app in ('kitty', 'iphone'):
        for line in ('tud.', 'ok tudo bem.', 'vamos.  amanha', 'oi,\ntudo', 'Oi; tudo: bem? "sim" <x>'):
            typed, fixed = keys(line)
            got = t.ask(op='decode', typed=typed, fixed=fixed, exact_shift=True, context_app=app).get('text', '')
            check(letters_only(got, line) and all(g == w for g, w in zip(got, line) if w in ' \n'),
                  '%s %r: no mark, Shift a capital, spaces and Return kept: %r' % (app, line, got))
        typed, fixed = keys(want)
        fixed.update({'2': ',', '12': '?'})
        got = t.ask(op='decode', typed=typed, fixed=fixed, exact_shift=True, context_app=app).get('text', '')
        check(len(got) == 13 and got[2] == ',' and got[12] == '?' and got[0].isupper()
              and all(c.isalpha() for i, c in enumerate(got) if i not in (2, 3, 8, 12)),
              '%s: marks typed as they are stay: %r' % (app, got))
        check(got.endswith(', tudo bem?'), '%s: the line read around its marks: %r' % (app, got))

    # what you fixed by hand stays as fixed
    typed, fixed = keys('oi tudo')
    fixed.update({'0': 'l', '1': 'k'})
    r = t.ask(op='decode', typed=typed, fixed=fixed, exact_shift=True, context_app='kitty')
    check(r['text'][:2] == 'lk', 'a word fixed by hand is kept: %r' % r['text'])
    # characters typed as they are, and a Return
    r = t.decode('ok 2025\nsim', context_app='kitty')
    check(r['text'][3:7] == '2025' and r['text'][7] == '\n' and len(r['text']) == 11,
          'digits and the Return stand: %r' % r['text'])

    # a batch: only the newest reading, a line's end always
    ta, fa = keys('oi')
    tb, fb = keys('oi tudo')
    i1, i2, i3 = t.send(dict(op='decode', typed=ta, fixed=fa, exact_shift=True),
                        dict(op='decode', typed=ta + '\n', fixed=dict(fa, **{'2': '\n'}), exact_shift=True),
                        dict(op='decode', typed=tb, fixed=fb, exact_shift=True))
    got = {}
    while len(got) < 3:
        m = t.read()
        got[m['id']] = m
    check(got[i1].get('skipped') is True, 'an older reading in the same batch is skipped')
    check(got[i2].get('text', '').endswith('\n'), "a line's end is read")
    check(len(got[i3].get('text', '')) == len(tb), 'the newest is read')

    t.p.stdin.write('this is not json\n')
    t.p.stdin.flush()
    m = t.read()
    check(m == {'id': None, 'error': 'BadRequest'}, 'not JSON: %s' % m)
    check(t.ask(op='case', body={}).get('error') == 'UnknownOp', 'cases are not kept')

    # other readings: yours (none yet), then the word list's, the reading first
    time.sleep(0.3)  # the word list loads on a thread of its own
    typed, fixed = keys('lá')
    a = t.ask(op='alternatives', typed=typed, fixed=fixed, exact_shift=True, context_app='kitty', start=0, end=2, n=6)
    alts = a.get('alternatives') or []
    check(len(alts) >= 2 and all(len(x) == 2 for x in alts) and 'lã' in alts, 'alternatives: %s' % alts)

    # the screen before the field is the context (the stand-in reads a word of the context first)
    t.ask(op='above', text='', before='oq houve? ', app='kitty')
    r = t.decode('lá', context_app='kitty')
    if double:
        check(r['text'] == 'oq', "the field's text before the cursor reaches the model: %r" % r['text'])
    # not where the place says not to read the screen
    t.ask(op='above', text='oq', before='oq oq ', app='mail')
    r = t.decode('lá', context_app='mail')
    if double:
        check(r['text'] == 'lá', 'no screen for mail: %r' % r['text'])
    t.ask(op='above', text='', before='', app='kitty')

    # one hand alone for a while within the ten keys ("hands"): its keys read as that hand's, each also its mirror
    typed = named('casa', 'left')
    r = t.ask(op='decode', typed=typed + ' ' + keys('bem')[0], fixed={}, exact_shift=True, context_app='kitty',
              hands=[[0, 4, 'left']])
    check(r.get('text', '').startswith('casa ') and len(r['text']) == 8, 'a left hand run within the ten keys: %r' % r.get('text'))
    r = t.ask(op='decode', typed=typed, fixed={}, exact_shift=True, hands=[[0, 9, 'left']])
    check(r.get('error') == 'BadHands', 'a run past the keys: %s' % r)
    r = t.ask(op='decode', typed=typed, fixed={}, exact_shift=True, hands=[[0, 2, 'left'], [1, 3, 'right']])
    check(r.get('error') == 'BadHands', 'runs one over another: %s' % r)

    # learning: a finished line in kitty is kept in typed.jsonl and read from then on; not in mail; voice prompts never
    if double:
        r = t.decode('lá', context_app='kitty')
        check(r['text'] == 'lá', 'a spoken prompt is not one of your lines: %r' % r['text'])
    t.decode('oq vc acha', context_app='kitty')
    check(t.ask(op='learn', text='oq vc acha', corrected=[[0, 'lá']], ended=True).get('learned') == 0, 'learn answers')
    t.decode('outra linha aqui', context_app='mail')
    t.ask(op='learn', text='outra linha aqui', corrected=[], ended=True)
    typed_file = os.path.join(sup, 'typed.jsonl')
    rows = [json.loads(x) for x in open(typed_file)] if os.path.exists(typed_file) else []
    check([x.get('text') for x in rows] == ['oq vc acha'] and rows[0].get('kind') == 'app:kitty',
          'only the line typed in kitty is kept: %s' % [x.get('text') for x in rows])
    check(oct(os.stat(typed_file).st_mode & 0o777) == oct(0o600), 'typed.jsonl is private')
    if double:
        r = t.decode('lá', context_app='kitty')
        check(r['text'] == 'oq', 'your line is read from now on: %r' % r['text'])
        r = t.decode('lá', context_app='mail')
        check(r['text'] == 'lá', "kitty's lines are not read in mail: %r" % r['text'])
    code = t.close()
    check(code == 0, 'stops when its input closes (exit %s)' % code)
    err = t.p.stderr.read()
    check(err == '', 'nothing on stderr once ready (%d bytes)' % len(err))

    # it does not load where it cannot read: naimer-core then keeps Python's decoder
    def refuses(env, args, error):
        p = Tiny(exe, env, args)
        h = p.hello
        code = p.p.wait(10)
        check(h.get('ready') is False and h.get('error') == error and code == 4, '%s: %s, exit %s' % (error, h, code))

    refuses(dict(env, NAIMER_TINY_MODEL=os.path.join(tmp, 'none.bin')), (), 'FileNotFoundError')
    refuses(dict(env, HOMEROW_LANG='en'), (), 'LanguageNotTaken')
    refuses(dict(env, HOMEROW_LAYOUT='norman'), (), 'LayoutNotTaken')

    # all 26 keys: each its own letter, or (in Portuguese) its accented forms; nothing else
    t = Tiny(exe, dict(env, HOMEROW_HAND='all', NAIMER_TINY_WORDS=words))
    h = t.hello
    check(h.get('ready') is True and (h.get('hand') or {}).get('hand') == 'all'
          and set(h['hand'].get('keys', '')) == set(''.join(NAMES)) and 'hands' not in h, '26 keys: ready says so: %s' % h)
    want = 'não sei se você está em casa'
    r = t.ask(op='decode', typed=named(want, 'all'), fixed={}, exact_shift=True, context_app='kitty')
    got = r.get('text', '')
    check(len(got) == len(want) and fold(got) == fold(want), '26 keys: the letters typed, accents at most: %r' % got)
    check(got == want, '26 keys: accents put back: %r' % got)
    typed = named('Nao kkk', 'all')
    r = t.ask(op='decode', typed=typed, fixed={'0': 'N'}, exact_shift=True, context_app='kitty')
    check(r.get('text') == 'Não kkk', '26 keys: Shift kept, a letter without accents as typed: %r' % r.get('text'))
    time.sleep(0.3)
    a = t.ask(op='alternatives', typed=named('la', 'all'), fixed={}, exact_shift=True, context_app='kitty', start=0, end=2,
              n=6).get('alternatives') or []
    check(set(a) <= {'la', 'lá', 'lã', 'lâ', 'là'} and 'lã' in a, '26 keys: other readings are the same letters: %s' % a)
    t.close()

    # one hand for good: each key its own character or its mirror's
    for hand, home in (('left', 'qwdfkasetgzxcvb'), ('right', 'jurl;ynioh' + 'pm,./')):
        t = Tiny(exe, dict(env, HOMEROW_HAND=hand, NAIMER_TINY_WORDS=words))
        h = t.hello
        check(h.get('ready') is True and (h.get('hand') or {}).get('hand') == hand
              and set(h['hand'].get('keys', '')) == set(home), '%s hand: ready says so: %s' % (hand, h))
        want = 'a casa dela fica perto da praia'
        r = t.ask(op='decode', typed=named(want, hand), fixed={}, exact_shift=True, context_app='kitty')
        got = r.get('text', '')
        check(len(got) == len(want) and all(named(g, hand) == named(w, hand) for g, w in zip(got, want)),
              '%s hand: every character one its key types: %r' % (hand, got))
        check(got == want or double, '%s hand: %r' % (hand, got))
        t.close()
    if double:
        bad = os.path.join(tmp, 'bad.bin')
        open(bad, 'w').write('damaged')
        refuses(dict(env), ('--model', bad), 'ModelError')

    # --check: loads the model and reads one public sentence
    p = subprocess.run([exe, '--check'], env=env, capture_output=True, text=True, timeout=60)
    out = json.loads(p.stdout.strip().splitlines()[-1]) if p.stdout.strip() else {}
    check(p.returncode == 0 and out.get('ok') is True and len(out.get('reading', '')) == len(out.get('keys', 'x')),
          '--check: %s' % out)


if __name__ == '__main__':
    main()
