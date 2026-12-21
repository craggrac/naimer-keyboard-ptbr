#!/usr/bin/env python3
"""Fixed lines through the real naimer-core, naimer-tiny and the real model, in folders of their own, in every way of
typing: the ten keys, all 26, one hand (left, right: three taps of its Shift key) and one hand recognised by itself
(autoHand). Each line with and without marks, two spaces kept.

- The ten keys and the 26: each line exactly as meant, accents too; the ten keys' columns read letters only, the marks
  typed with their own keys stay.
- One hand: a mark is typed with its mirror's key (the left hand's , . ? are its c x z), and reads as that mark, as
  before the ten keys became letters only; the words without accents (one hand puts none), each line exactly so.

    hands_test.py NAIMER_CORE NAIMER_TINY MODEL
"""
import os
import shutil
import sys
import tempfile
from types import SimpleNamespace

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(HERE)))
sys.path.insert(0, os.path.join(ROOT, 'tools'))
from core_sim import Core, end_line, fold, type_line  # noqa: E402

LINES = [
    'cara não sei se é muito bom esse teclado aqui olha o que ele escreveu',
    'cara, não sei se é muito bom esse teclado aqui. Olha o que ele escreveu?',
    'cara não sei  se é muito bom esse teclado aqui.  Olha o que ele escreveu',
]
# name, keys, hand, recognised by itself
MODES = [('10', 10, None, False), ('26', 26, None, False), ('left', 10, 'left', False), ('right', 10, 'right', False),
         ('auto left', 10, 'left', True), ('auto right', 10, 'right', True)]

failures = []


def check(ok, what):
    print(('ok   ' if ok else 'FAIL ') + what, flush=True)
    if not ok:
        failures.append(what)


def run(exe, tiny, model, keys, hand, auto):
    tmp = tempfile.mkdtemp(prefix='naimer-hands-')
    env = {k: v for k, v in os.environ.items() if not k.startswith(('HOMEROW_', 'NAIMER_'))}
    env.update(NAIMER_SUPPORT=os.path.join(tmp, 'support'), NAIMER_STATE=os.path.join(tmp, 'state'),
               NAIMER_RT=os.path.join(ROOT, 'decoder'), NAIMER_DECODER='tiny', NAIMER_TINY_SERVER=os.path.abspath(tiny),
               NAIMER_TINY_MODEL=os.path.abspath(model), HOMEROW_LAYOUT='qwerty')
    os.makedirs(env['NAIMER_SUPPORT'])
    os.makedirs(env['NAIMER_STATE'])
    if keys == 26:
        with open(os.path.join(env['NAIMER_SUPPORT'], 'keys'), 'w') as f:
            f.write('26\n')
    a = SimpleNamespace(keys=keys, hand=hand, auto=auto, pace=0.05)
    core = None
    got = []
    try:
        core = Core(exe, env, 60)
        core.send(t='on')
        core.send(t='front', app='kitty', window='hands', kind=None, terminal=False)
        core.idle(0.5)
        for line in LINES:
            got.append(type_line(a, core, line))
            end_line(a, core)
        core.send(t='off')
        core.idle(0.3)
    finally:
        if core is not None:
            core.stop()
        shutil.rmtree(tmp, ignore_errors=True)
    return got


def main():
    exe, tiny, model = sys.argv[1:4]
    for name, keys, hand, auto in MODES:
        for want, got in zip(LINES, run(exe, tiny, model, keys, hand, auto)):
            if hand:
                want = fold(want)
            check(got == want, '%s: %r' % (name, got) + ('' if got == want else ', not %r' % want))
    if failures:
        raise SystemExit('%d failed' % len(failures))
    print('hands: all passed')


if __name__ == '__main__':
    main()
