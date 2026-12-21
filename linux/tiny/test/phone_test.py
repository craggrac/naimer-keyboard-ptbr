#!/usr/bin/env python3
"""The ten keys through the real naimer-core and naimer-tiny, in folders of their own: the PC's in its own window and the
iPhone keyboard's (naimer-core's place 'iphone', naimer_linux.py's to_phone) alike, every key reads only its column's
letters (Shift a capital), never a mark, spaces and Return as typed; a mark typed with its own key (the PC's , . ? keys,
which the iPhone's 123 plane sends too) stays exactly as typed. Each reads the same before and after the other.

    phone_test.py NAIMER_CORE NAIMER_TINY MODEL [--double]

--double: MODEL is the stand-in's (linux/tiny/test/double).
"""
import os
import shutil
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(HERE)))
sys.path.insert(0, os.path.join(ROOT, 'tools'))
from core_sim import MAC, Core, LSHIFT, RETURN  # noqa: E402

# the ten keys by their column's name (Mac key codes of the home row) and what each types as it is
HOME = {'a': 0, 's': 1, 'e': 2, 't': 3, 'g': 5, 'y': 4, 'n': 38, 'i': 40, 'o': 37, 'h': 41}
OWN = {'a': 'a', 's': 's', 'e': 'd', 't': 'f', 'g': 'g', 'y': 'h', 'n': 'j', 'i': 'k', 'o': 'l', 'h': ';'}
SPACE = 49

failures = []


def check(ok, what):
    print(('ok   ' if ok else 'FAIL ') + what)
    if not ok:
        failures.append(what)


def typed(core, compact, pace=0.04):
    """the compact keys (a column's name, upper case with Shift; spaces; newlines as Return; any other character with its
    own key, as on the PC's keyboard), then what the screen shows of this line once naimer-core is done with it"""
    start = len(core.screen)
    for c in compact:
        if c == ' ':
            core.key(SPACE, char=' ')
        elif c == '\n':
            core.key(RETURN, char='\n')
        elif c.lower() not in HOME:
            code, sh = MAC[c]
            if sh:
                core.shift(LSHIFT, True)
            core.key(code, shift=sh, char=c)
            if sh:
                core.shift(LSHIFT, False)
        else:
            k = c.lower()
            if c.isupper():
                core.shift(LSHIFT, True)
            core.key(HOME[k], shift=c.isupper(), char=OWN[k].upper() if c.isupper() else OWN[k])
            if c.isupper():
                core.shift(LSHIFT, False)
        core.idle(pace)
    core.idle(0.8)
    return core.screen[start:]


def front(core, app):
    core.send(t='front', app=app, window=app, kind=None, terminal=False)
    core.idle(0.2)


def letters_only(got, compact):
    """a letter for each column's key (a capital with Shift), every other character as typed"""
    return len(got) == len(compact) and all(
        g.isalpha() and g.isupper() == k.isupper() if k.lower() in HOME else g == k for g, k in zip(got, compact))


def main():
    exe, tiny, model = sys.argv[1:4]
    tmp = tempfile.mkdtemp(prefix='naimer-phone-')
    env = {k: v for k, v in os.environ.items() if not k.startswith(('HOMEROW_', 'NAIMER_'))}
    env.update(NAIMER_SUPPORT=os.path.join(tmp, 'support'), NAIMER_STATE=os.path.join(tmp, 'state'),
               NAIMER_RT=os.path.join(ROOT, 'decoder'), NAIMER_DECODER='tiny', NAIMER_TINY_SERVER=os.path.abspath(tiny),
               NAIMER_TINY_MODEL=os.path.abspath(model), HOMEROW_LAYOUT='qwerty')
    os.makedirs(env['NAIMER_SUPPORT'])
    os.makedirs(env['NAIMER_STATE'])
    core = None
    try:
        core = Core(exe, env, 60)
        core.send(t='on')
        # a word ending on o/l, ? , ; on their columns, two spaces, a capital, Return; then marks typed with their keys
        lines = ['Gneo genH\n', 'gneo\n', 'ia gneo gen  aynayaio\n', 'Oi gneo genh\n', 'yao sei gney\n']
        marked = ['Oi, gneo gen?\n', 'gneo.  Gen\n']
        first = {}
        for app in ('kitty', 'iphone'):
            front(core, app)
            for keys in lines + marked:
                got = typed(core, keys)
                first[app, keys] = got
                check(letters_only(got, keys), '%s %r: letters only, Shift, spaces and marks as typed (%r)' % (app, keys, got))
            check(first[app, marked[0]].endswith(', tudo bem?\n'), '%s: the line read around its marks (%r)'
                  % (app, first[app, marked[0]]))
        for app in ('kitty', 'iphone'):
            front(core, app)
            for keys in lines[:2] + marked[:1]:
                got = typed(core, keys)
                check(got == first[app, keys], '%s after the other reads %r as before (%r)' % (app, keys, got))
        core.send(t='off')
        core.idle(0.3)
    finally:
        if core is not None:
            core.stop()
        shutil.rmtree(tmp, ignore_errors=True)
    if failures:
        raise SystemExit('%d failed' % len(failures))
    print('phone: all passed')


if __name__ == '__main__':
    main()
