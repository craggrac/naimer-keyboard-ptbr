#!/usr/bin/env python3
"""Tests of ios/scripts/build_personal.py on made-up prompts: which prompts are read, and that what may not leave them is
never in the file, however often it was typed. With a path, also writes there the counts PersonalTests.swift reads.

    python3 ios/tests/personal_test.py [OUT.bin]
"""
import json
import os
import stat
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, '..', 'scripts', 'build_personal.py')
sys.path.insert(0, os.path.dirname(SCRIPT))
import build_personal as bp  # noqa: E402

LEXICON = bp.load_lexicon()
FILLERS = ['hoje', 'ontem', 'amanhã', 'agora', 'depois', 'cedo']


def kept(texts, **thresholds):
    counts = bp.count(texts, LEXICON, **thresholds)
    return set(counts.words) | {' '.join(g) for g in counts.runs}


def said(text):
    """What is kept of `text` typed in six prompts that are otherwise different."""
    return kept(['%s %s' % (text, f) for f in FILLERS])


def test_secrets():
    # (typed, what must not be there)
    for text, never in [
            ('manda para fulano.tal@exemplo.com.br logo', ['fulano', 'tal', 'exemplo', 'com', 'br']),
            ('liga no (11) 98765-4321 logo', ['11', '98765', '<num>']),
            ('o cpf 123.456.789-09 dele', ['123', 'dele']),
            ('abre https://exemplo.com/segredo/lista logo', ['https', 'exemplo', 'segredo', 'lista']),
            ('abre exemplo.com logo', ['exemplo', 'com']),
            ('edita /home/pessoa/projeto/arquivo.txt logo', ['home', 'pessoa', 'projeto', 'arquivo', 'txt']),
            ('edita ~/projeto logo', ['projeto']),
            (r'edita C:\pessoa\projeto logo', ['pessoa', 'projeto']),
            ('usa sk-abcdefghijklmnop logo', ['sk', 'abcdefghijklmnop']),
            ('usa qwJKxzPLmn logo', ['qwjkxzplmn']),
            ('usa xkqzwvbnmtrplkjh logo', ['xkqzwvbnmtrplkjh']),
            ('usa minha_chave_secreta logo', ['minha', 'secreta']),
            ('TOKEN=batata logo', ['token', 'batata']),
            ('a senha é batata frita gelada', ['batata', 'frita', 'gelada', 'senha é', 'é']),
            ('minha senha: batata', ['batata']),
            ('o token dela é batata', ['batata']),
            ('moro na rua das laranjeiras', ['laranjeiras', 'das']),
            ('roda `comando secreto` logo', ['comando', 'secreto']),
            ('nove oito sete seis logo', ['nove', 'oito', 'sete', 'seis']),
            ('falei com maria ferreira logo', ['maria', 'ferreira', 'com maria']),
            ('falei com João logo', ['joão', 'com joão'])]:
        got = said(text)
        for word in never:
            assert word not in got, 'kept %r of %r' % (word, text)
    # a name in the middle of a sentence cuts the run; a sentence's first word does not
    assert 'com zorbex' not in said('falei com Zorbex logo')
    assert 'casa bonita' in said('Tudo bem. Casa bonita')


def test_multiline():
    got = kept(['```\nbanana amarela %s\n```\npode ir' % f for f in FILLERS])
    assert 'banana' not in got and 'pode ir' in got, 'code is left out, the text after it is not'
    assert '<s> pode' in got and 'ir </s>' in got, 'each line starts and ends'


def test_thresholds():
    assert 'vc' in said('oi vc') and 'oi vc' in said('oi vc'), 'what is typed often is kept'
    assert 'vc +,' in said('oi vc, tudo'), 'a mark is as the n-gram has it'
    two = ['cadê a banana %s' % f for f in FILLERS[:bp.MIN_RUN - 1]]
    assert 'a banana' not in kept(two), 'a run in too few prompts is not'
    once = ['comi goiabada', 'comi pão blz']
    assert 'goiabada' in LEXICON[0] and 'goiabada' not in kept(once), 'nor a word in one'
    assert 'blz' in kept(once), 'unless everybody uses it'
    assert 'goiabada' in kept(once + ['quero goiabada']), 'in two it is'
    # a word no public list has: alone, once it is a habit; never in a run
    got = said('abre zorbex logo')
    assert 'zorbex' in got and not any('zorbex' in g and ' ' in g for g in got)
    assert 'zorbex' not in kept(['abre zorbex %s' % f for f in FILLERS[:bp.MIN_UNLISTED - 1]])
    assert 'voce' not in said('oi voce logo'), 'a slip of a word of the dictionary is no word'
    # the same prompt pasted again and again is one prompt
    pasted = 'preciso comprar pão fresco para levar na festa grande'
    assert 'pão fresco' not in kept([pasted] * 9) and 'pão fresco' not in kept([pasted + ' ' + f for f in FILLERS])


def test_prompts(folder):
    row = dict(kind='typed', source='claude', text='cru', fixed='certo', accented='acentuado', time=1)
    rows = [dict(row, hash='a'), dict(row, hash='b', kind='voice'), dict(row, hash='c', kind='other'),
            dict(row, hash='d'), dict(row, hash='e', source='omp'), dict(row, hash='f'), dict(row, hash='g', kind='voice')]
    write(folder, 'prompts.jsonl', '\n'.join(map(json.dumps, rows)))
    write(folder, 'prompts-edits.json', json.dumps(dict(d=dict(skip=True), f=dict(text='meu texto'), g=dict(kind='typed'),
                                                        a=dict(kind='typed'))))
    write(folder, 'apps.json', '{}')
    texts, left = bp.load_prompts(folder)
    assert texts == ['acentuado', 'acentuado', 'meu texto', 'acentuado'], texts
    assert left == {'voice': 1, 'other': 1, 'left out by you': 1}, left
    write(folder, 'apps.json', json.dumps(dict(accents=False, memory=False, apps=dict(x=dict(sources=['omp'])))))
    assert bp.load_prompts(folder)[0] == ['certo'], 'only the sources of an app that is on, without accents'


def write(folder, name, text):
    with open(os.path.join(folder, name), 'w', encoding='utf-8') as f:
        f.write(text)


def test_script(folder, out):
    """The file for the Swift tests: a person who writes vc and blz, uses a word no list has, and says "vê se" too,
    among other people's lines (public ones)."""
    texts = [t % f for f in FILLERS for t in (
        'blz vc pode ir %s', 'vc tá aí %s', 'blz então %s', 'agora vê se funciona %s', 'roda o zorbex %s', 'oi vc, tudo %s')]
    with open(os.path.join(HERE, '..', '..', 'decoder', 'lang', 'pt', 'memory-casual.txt'), encoding='utf-8') as f:
        texts += [line for line in f if line.strip()][:1000]
    write(folder, 'prompts.jsonl', '\n'.join(json.dumps(dict(kind='typed', hash=str(i), text=t)) for i, t in enumerate(texts)))
    write(folder, 'apps.json', '{}')
    write(folder, 'prompts-edits.json', '{}')
    run = subprocess.run([sys.executable, SCRIPT, '--support', folder, '-o', out], capture_output=True, text=True)
    assert run.returncode == 0, run.stderr
    assert not any(w in run.stdout for w in ('vc', 'blz', 'zorbex')), 'prints totals only'
    assert stat.S_IMODE(os.stat(out).st_mode) == 0o600, 'mode 600'
    with open(out, 'rb') as f:
        assert f.read(5) == b'NMPV\x01'
    inside = os.path.join(HERE, 'counts.dat')
    refused = subprocess.run([sys.executable, SCRIPT, '--support', folder, '-o', inside], capture_output=True, text=True)
    in_git = subprocess.run(['git', '-C', HERE, 'rev-parse'], capture_output=True).returncode == 0
    if in_git:
        assert refused.returncode == 1 and not os.path.exists(inside), 'never where git would see it'
        for name in (bp.NAME, 'personal.bin', 'ios/personal.bin'):
            root = os.path.join(HERE, '..', '..')
            assert subprocess.run(['git', '-C', root, 'check-ignore', '-q', name]).returncode == 0, name + ' is ignored'
    elif os.path.exists(inside):
        os.unlink(inside)


def main():
    test_secrets()
    test_multiline()
    test_thresholds()
    with tempfile.TemporaryDirectory() as folder:
        test_prompts(folder)
        test_script(folder, sys.argv[1] if len(sys.argv) > 1 else os.path.join(folder, 'out.bin'))
    print('OK: the counts of made-up prompts')


if __name__ == '__main__':
    main()
