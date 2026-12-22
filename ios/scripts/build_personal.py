#!/usr/bin/env python3
"""Counts the words and short word runs of your own typed prompts, for the iPhone keyboard to start from your
vocabulary (vc, blz and so on). Runs on this PC only, sends nothing, and prints only totals: never a word.

    python3 ios/scripts/build_personal.py [-o OUT]      # default: SUPPORT/iphone-personal.bin, mode 600
    python3 ios/scripts/add_model.py Naimer.ipa tiny/naimer.bin --personal OUT

SUPPORT is ~/.local/share/naimer-keyboard/support (--support). It reads the prompts the PC keyboard reads
(decoder/homerow/profiles.py): kind "typed" with your edits applied, never the ones spoken, of another kind or left out,
in the text the PC uses (fixed, with accents unless you turned them off).

What the file holds: lower-case words with how often you use them, and runs of two and three of them with theirs. No
sentence, no order between runs, no date, no source. What never goes in, and cuts the run it is in:
    - anything with a digit, @, /, \\, _, =, -, ' or a dot or colon inside: numbers, phones, documents, e-mails,
      addresses, paths, keys, tokens, file and host names; text between ` `, and words with capitals inside
    - the four words after one that announces a secret or personal data (senha, chave, token, cpf, nome, rua, ...)
    - given names and surnames, this account's name and this machine's; a capital in the middle of a sentence cuts too
    - three number words in a row (a phone or a code spelled out)
    - a word in fewer than MIN_WORD prompts, unless everybody uses it (EVERYBODY times in the public list); one no public
      list has, in fewer than MIN_UNLISTED or longer than 14 letters
    - a run in fewer than MIN_RUN prompts, or with a word no public list has
A stretch of six words another prompt already had counts once, so a text pasted many times is no habit of yours.

Format (little endian), read by tiny/TinyCounts.swift:
    "NMPV", version (1), 3 zeros; UInt32: tokens counted in all, words, pairs, triples
    words    each: length (UInt8), UTF-8, count (UInt16); the first two are <s> and </s> (a line's start and end), the
             others sorted by their bytes; a mark is written as the model's n-gram has it ("+," after a word)
    pairs    word, word, count (3 UInt16), sorted
    triples  word, word, word, count (4 UInt16), sorted
"""
import argparse
import collections
import json
import os
import pwd
import re
import socket
import struct
import subprocess
import sys
import unicodedata

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import build_word_index as index  # noqa: E402

MAGIC = b'NMPV'
VERSION = 1
SUPPORT = os.path.expanduser('~/.local/share/naimer-keyboard/support')
NAME = 'iphone-personal.bin'

MIN_WORD, MIN_UNLISTED, MIN_RUN = 2, 3, 3
EVERYBODY = 1000
UNLISTED_LENGTH = range(2, 15)
REPEAT = 6
BOS, EOS = '<s>', '</s>'

# a word that says what comes next is a secret or tells who someone is
CUES = frozenset('''
senha senhas password passwd pass passphrase pin token tokens chave chaves key keys secret secrets segredo credencial
credenciais login usuário usuario user username cpf rg cnpj cnh cep passaporte documento agência conta cartão pix
endereço endereco moro rua avenida av travessa bairro telefone celular cel tel fone whatsapp zap email emails gmail nome
nomes chamo chama sobrenome apelido
'''.split())
CUE_REACH = 4

NUMBER_WORDS = frozenset('''
zero um uma dois duas três tres quatro cinco seis meia sete oito nove dez onze doze treze quatorze catorze quinze
dezesseis dezessete dezoito dezenove vinte trinta quarenta cinquenta sessenta setenta oitenta noventa cem cento
'''.split())

# the commonest Brazilian given names and surnames, without accents: never counted
NAMES = frozenset('''
abner adriana adriano agatha alan alana alessandra alessandro alex alexandra alexandre alice aline amanda ana anderson
andre andrea andreia andressa angela angelica anthony antonia antonio ariana ariane arthur artur augusto barbara
beatriz benedito benicio benjamin bernardo bianca breno bruna bruno caio camila carla carlos carolina caroline caua
cecilia celia celso cesar cintia clara claudia claudio cleber cristiana cristiane cristiano cristina daiane daniel
daniela daniele danilo davi david debora denis denise diego diogo douglas edson eduarda eduardo elaine eliane elias elisa
elisabete elizabeth eliza eloa emanuel emanuelly emerson emilly enzo erica erick erik ester eva evelyn fabiana fabiano
fabio fabricio felipe fernanda fernando filipe flavia flavio francisca francisco gabriel gabriela gael geraldo giovana
giovanna giovanni gisele guilherme gustavo heitor helena heloisa henrique hugo iago igor inacio ingrid isaac isabel
isabela isabella isabelle isadora israel ivan jaqueline jean jeferson jefferson jessica joana joao joaquim jonas
jonathan jorge jose josefa joseph josue julia juliana juliano julio kaique karen karina kauan kelly kevin larissa laura
lavinia leandro leonardo leticia levi lia livia lorena lorenzo luan luana lucas lucia luciana luciano lucio luis luisa
luiz luiza magno maite manoel manuel manuela marcela marcelo marcia marcio marco marcos maria mariana marina mario
marisa marlene marli mateus matheus mauricio mauro maya melissa michel michele miguel milena mirela mirella miriam
monica murilo natalia nathalia nelson nicolas nicole noah olivia otavio pablo paola patricia paula paulo pedro pietro
priscila rafael rafaela raimundo raissa ramon raquel raul rebeca regina reginaldo reinaldo renan renata renato ricardo
rita roberta roberto robson rodrigo rogerio romulo ronaldo rosana rosangela rubens ruth sabrina samara samuel sandra
sandro sara sarah sebastiao sergio sheila silvia silvio simone sofia sonia sophia sophie stefany stella suelen susana
tainara tatiana tatiane thais thales theo thiago tiago valentina valeria vanessa vera veronica vicente victor vinicius
vitor vitoria viviane wagner walter wanderson washington wellington wesley william willian yago yasmin yuri
albuquerque almeida alves amaral andrade antunes aragao araujo arruda assis azevedo barbosa barreto barros bastos
batista bezerra borges braga brandao brito cabral caldas camargo campos cardoso carneiro carvalho castro cavalcante
cavalcanti chaves coelho conceicao cordeiro correa correia costa coutinho couto cruz cunha dantas dias diniz domingues
duarte esteves farias fagundes fernandes ferraz ferreira figueiredo fonseca franco freire freitas furtado galvao garcia
gomes goncalves guedes guerra guimaraes jesus leal leite lemos lima lopes macedo machado maciel magalhaes maia marques
martins matos medeiros meireles melo mello mendes mendonca menezes miranda monteiro moraes morais moreira mota moura
muniz nascimento neves nogueira novaes nunes oliveira pacheco padilha paiva peixoto pereira pessoa pimentel pinheiro
pinto pires porto prado queiroz ramos rangel reis rezende ribeiro rios rocha rodrigues rosa sales salles sampaio santana
santiago santos schmidt siqueira silva silveira simoes soares sousa souza tavares teixeira teles toledo torres trindade
valente vargas vasconcelos vaz viana vieira vilela xavier
'''.split())

MARKS = frozenset('.,?!;:…')
WORD = r'[^\W\d_]+'
# a word with the marks that may close it; quotes and brackets around it cut the run
CHUNK = re.compile(r'([("\'“”‘’«\[*]*)(%s)([.,?!;:…]*)([)"\'“”‘’»\]*]*)([.,?!;:…]*)' % WORD)
# a word, a comma (or ! ? ;) and another with no space between
GLUED = re.compile(r'(?<=[^\W\d_])([,!?;]+)(?=[^\W\d_])')


def load_lexicon(data_dir=None):
    """(the public lists' words, those of them everybody uses, slips of the dictionary's words)"""
    data_dir = data_dir or index.default_data_dir()
    freq = index.read_frequencies(os.path.join(data_dir, 'words-casual.tsv'))
    dictionary = index.read_word_list(os.path.join(data_dir, 'dictionary.txt'))
    misspelled = index.read_word_list(os.path.join(data_dir, 'misspelled-casual.tsv'))
    folds = {index.fold(w) for w in dictionary}
    listed = dictionary | {w for w, n in freq.items() if n >= index.COMMON_ENOUGH}
    # as the word index has it: a form without its accents is a slip of the dictionary's word, not one of yours
    slips = {w for w in misspelled if w not in dictionary and index.fold(w) in folds}
    return listed - slips, {w for w, n in freq.items() if n >= EVERYBODY} - slips, slips


def machine_names():
    """This account's name (and its owner's) and this machine's, in lower case without accents."""
    who = pwd.getpwuid(os.getuid())
    text = ' '.join([who.pw_name, who.pw_gecos, socket.gethostname(), os.path.basename(who.pw_dir)])
    return {index.fold(w.lower()) for w in re.findall(WORD, text)}


def load_prompts(support):
    """(the text of each prompt the PC reads, how many were left out by reason): profiles.memory_file and places."""
    def load(name, default):
        try:
            with open(os.path.join(support, name), encoding='utf-8') as f:
                return json.load(f)
        except FileNotFoundError:
            return default
    settings, edits = load('apps.json', {}), load('prompts-edits.json', {})
    accents = settings.get('accents', True) is not False
    sources = None
    if settings.get('memory') is False:
        # not in every app: only the sources picked for an app that is on
        sources = {s for app in settings.get('apps', {}).values() if app.get('on') is not False
                   for s in app.get('sources') or ()}
    out, dropped = [], collections.Counter()
    with open(os.path.join(support, 'prompts.jsonl'), encoding='utf-8') as f:
        for line in f:
            if not line.strip():
                continue
            row = json.loads(line)
            edit = edits.get(row.get('hash')) or {}
            kind = edit.get('kind') or row.get('kind')
            if kind != 'typed':
                dropped[kind if kind in ('voice', 'other') else 'unknown kind'] += 1
            elif edit.get('skip'):
                dropped['left out by you'] += 1
            elif sources is not None and row.get('source') not in sources:
                dropped['source not in use'] += 1
            else:
                text = edit.get('text') or (row.get('accented') if accents else None) or row.get('fixed') or row.get('text')
                if isinstance(text, str) and text.strip():
                    out.append(text)
    return out, dict(dropped)


def segments(text, never, listed):
    """The runs of the text that may be counted: lists of tokens as the model's n-gram has them, a line's first run
    starting with <s> and its last ending with </s>. A run is cut wherever something may not be counted."""
    text = unicodedata.normalize('NFC', text)
    text = re.sub(r'```.*?(```|\Z)', ' \x00 ', text, flags=re.S)
    text = re.sub(r'`[^`\n]*(`|$)', ' \x00 ', text, flags=re.M)
    out = []
    for line in text.splitlines():
        if not line.strip():
            continue
        run, begins, cued = [BOS], True, 0

        def cut():
            nonlocal run
            if [t for t in run if t != BOS]:
                out.append(run)
            run = []
        for piece in line.split():
            parts = [piece]
            if not re.search(r'[\d@/\\_=\-.:…]', piece.rstrip('.,?!;:…)"\'”’»]*')):
                parts = GLUED.sub(r'\1 ', piece).split(' ')
            for part in parts:
                m = CHUNK.fullmatch(part)
                if not m:
                    cued = max(0, cued - 1)
                    begins = False
                    cut()
                    continue
                opening, word, marks, closing, after = m.groups()
                low = word.lower()
                if opening:
                    cut()
                hidden = cued > 0
                cued = CUE_REACH if low in CUES else max(0, cued - 1)
                inner = word[1:] != word[1:].lower() and not (word.isupper() and low in listed)
                named = word[0].isupper() and not word.isupper() and not begins
                if hidden or inner or index.fold(low) in never or index.signature(low) is None:
                    cut()
                else:
                    if named:
                        cut()
                    run.append(low)
                    if named:
                        cut()
                if marks and run and run[-1] not in (BOS, EOS):
                    run += ['+' + c for c in marks]
                if closing:
                    cut()
                begins = bool(re.search(r'[.!?…]', marks + after))
        if run:
            run.append(EOS)
            cut()
    return [part for run in out for part in without_numbers(run)]


def without_numbers(run):
    """`run` cut around three number words in a row or more."""
    at = 0
    while at < len(run):
        end = at
        while end < len(run) and run[end] in NUMBER_WORDS:
            end += 1
        if end - at >= 3:
            return [r for r in [run[:at]] if r] + (without_numbers(run[end:]) if run[end:] else [])
        at = max(end, at + 1)
    return [run]


def is_word(token):
    return token[0] not in '<+'


def fresh(runs, seen):
    """`runs` without the stretches of REPEAT words a prompt before had (`seen`, which then has this one's too)."""
    out, new = [], set()
    for run in runs:
        words = [i for i, t in enumerate(run) if is_word(t)]
        again = set()
        for k in range(len(words) - REPEAT + 1):
            at = words[k:k + REPEAT]
            gram = tuple(run[i] for i in at)
            if gram in seen:
                again.update(range(at[0], at[-1] + 1))
            new.add(gram)
        # a whole short run said before is a habit (blz, pode ir): it counts
        part = []
        for i, token in enumerate(run):
            if i in again:
                if part:
                    out.append(part)
                part = []
            else:
                part.append(token)
        if part:
            out.append(part)
    seen |= new
    return out


class Counts:
    def __init__(self, total, words, runs, dropped):
        self.total = total      # tokens counted, those of the words left out too
        self.words = words      # token -> count
        self.runs = runs        # (a, b) or (a, b, c) -> count
        self.dropped = dropped  # totals of what the thresholds left out


def count(prompts, lexicon, never=None, min_word=MIN_WORD, min_unlisted=MIN_UNLISTED, min_run=MIN_RUN):
    listed, everybodys, slips = lexicon
    never = NAMES | machine_names() if never is None else never
    uses = collections.Counter()
    prompts_with = collections.Counter()
    seen = set()
    for text in prompts:
        mine = set()
        for run in fresh(segments(text, never | slips, listed), seen):
            for i, token in enumerate(run):
                grams = [(token,)] + [tuple(run[i - n:i + 1]) for n in (1, 2) if i >= n]
                for gram in grams:
                    uses[gram] += 1
                    mine.add(gram)
        prompts_with.update(mine)

    def keeps(gram):
        n = prompts_with[gram]
        plain = all(not is_word(t) or t in listed for t in gram)
        if len(gram) > 1:
            return plain and n >= min_run
        token = gram[0]
        return token in (BOS, EOS) or not is_word(token) or (
            n >= min_word or token in everybodys if plain else n >= min_unlisted and len(token) in UNLISTED_LENGTH)
    kept = {g: n for g, n in uses.items() if keeps(g)}
    words = {g[0]: n for g, n in kept.items() if len(g) == 1}
    words.setdefault(BOS, 0)
    words.setdefault(EOS, 0)
    runs = {g: n for g, n in kept.items() if len(g) > 1 and all(t in words for t in g)}
    # a triple needs its first two words' pair: the reader divides by it
    runs = {g: n for g, n in runs.items() if len(g) == 2 or g[:2] in runs}
    total = sum(n for g, n in uses.items() if len(g) == 1 and g[0] != BOS)
    dropped = collections.Counter()
    for g in uses:
        if (len(g) == 1 and g[0] not in words) or (len(g) > 1 and g not in runs):
            dropped[len(g)] += 1
    return Counts(total, words, runs, dropped)


def encode(counts):
    order = [BOS, EOS] + sorted((w for w in counts.words if w not in (BOS, EOS)), key=lambda w: w.encode())
    if len(order) > 0xFFFF:
        raise ValueError('too many words')
    at = {w: i for i, w in enumerate(order)}

    def table(n):
        rows = sorted(tuple(at[t] for t in g) + (min(c, 0xFFFF),) for g, c in counts.runs.items() if len(g) == n)
        return len(rows), b''.join(struct.pack('<%dH' % (n + 1), *r) for r in rows)
    pairs, pair_bytes = table(2)
    triples, triple_bytes = table(3)
    out = bytearray(MAGIC + bytes((VERSION, 0, 0, 0)) + struct.pack('<4I', counts.total, len(order), pairs, triples))
    for w in order:
        raw = w.encode()
        out += bytes((len(raw),)) + raw + struct.pack('<H', min(counts.words[w], 0xFFFF))
    return bytes(out) + pair_bytes + triple_bytes


def write_private(path, data):
    path = os.path.abspath(path)
    folder = os.path.dirname(path)
    os.makedirs(folder, mode=0o700, exist_ok=True)
    # inside a repository, only where git ignores it
    inside = subprocess.run(['git', '-C', folder, 'rev-parse', '--is-inside-work-tree'], capture_output=True)
    if inside.returncode == 0 and inside.stdout.strip() == b'true' and \
            subprocess.run(['git', '-C', folder, 'check-ignore', '-q', path]).returncode != 0:
        raise ValueError('git would see %s: write it outside the repository (default: %s)' % (path, NAME))
    tmp = path + '.tmp'
    try:
        os.unlink(tmp)
    except FileNotFoundError:
        pass
    with os.fdopen(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), 'wb') as f:
        f.write(data)
    os.replace(tmp, path)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    ap.add_argument('--support', default=SUPPORT, help='the PC keyboard\'s folder with prompts.jsonl')
    ap.add_argument('-o', '--out', help='default: SUPPORT/%s' % NAME)
    args = ap.parse_args()
    out = args.out or os.path.join(args.support, NAME)
    try:
        prompts, left = load_prompts(args.support)
        counts = count(prompts, load_lexicon())
        data = encode(counts)
        write_private(out, data)
    except (OSError, ValueError) as e:
        # an error in the prompts' JSON would quote them
        print('error: %s' % (e if not isinstance(e, json.JSONDecodeError) else 'a line of the prompts is not JSON'),
              file=sys.stderr)
        return 1
    print('%d prompts read%s' % (len(prompts), ''.join('; %s: %d left out' % x for x in sorted(left.items()))))
    print('%d words, %d pairs and %d triples kept; %d, %d and %d too rare or unlisted left out' % (
        len(counts.words) - 2, sum(len(g) == 2 for g in counts.runs), sum(len(g) == 3 for g in counts.runs),
        counts.dropped[1], counts.dropped[2], counts.dropped[3]))
    print('%s: %d bytes, mode 600' % (out, len(data)))
    return 0


if __name__ == '__main__':
    sys.exit(main())
