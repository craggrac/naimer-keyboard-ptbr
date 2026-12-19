# Your prompts, sorted and fixed by DeepSeek (through the opencode Go subscription, the key opencode keeps): which ones
# you typed (the others were dictated, pasted or written by a tool) and, of the typed ones, the same text with only the
# typing mistakes fixed: your abbreviations, slang, lowercase and punctuation stay as they are.
# What comes back is kept in the support folder (prompts.jsonl), one line a prompt, so each prompt is sent once.
import concurrent.futures as cf
import hashlib
import json
import os
import time
import urllib.error
import urllib.request
import uuid

URL = 'https://opencode.ai/zen/go/v1/chat/completions'
MODEL = os.environ.get('NAIMER_FIX_MODEL') or 'deepseek-v4.1-flash'
AUTH = os.path.expanduser('~/.local/share/opencode/auth.json')
BATCH = 15
WORKERS = 8
KINDS = ('typed', 'voice', 'other')

PROMPT = """Você recebe mensagens que um brasileiro mandou para assistentes de programação (numeradas, em JSON).
Para cada uma decida a ORIGEM:
- "typed": ele digitou no teclado. Sinais: tudo minúsculo, sem acento, abreviações (vc, pq, q, n, ta, eh, mt, tb, sla, tlgd, dai, oq), gírias e palavrões, letras trocadas ou grudadas, pouca pontuação.
- "voice": foi ditada por reconhecimento de voz e colada. Sinais: frases com maiúscula, vírgulas e ponto, acentos certinhos, palavras por extenso, jeito de fala transcrita ("Tá, mas assim,", "tipo,", "né?"), quase nenhum erro de digitação.
- "other": não é escrita espontânea dele: texto gerado por ferramenta ou agente, modelo pronto, aprovação ou autorização formal padronizada ("Aprovo a revisão...", "Autorizo explicitamente..."), instrução técnica longa e certinha, texto em inglês, mensagem de teste.

Para as "typed", escreva também:
- "fixed": a MESMA mensagem só com os erros de digitação consertados: letra trocada, faltando ou sobrando, letras invertidas, palavras grudadas ou separadas por engano. Exemplos: "mionha" -> "minha", "funcioanndo" -> "funcionando", "temq ter" -> "tem q ter", "esem maisopcoes" -> "e sem mais opcoes", "playwwright" -> "playwright".
  NÃO mexa no estilo: mantenha minúsculas, a falta de acento, abreviações e gírias (vc, pq, q, n, ta, eh, mt, mto, sla, tlgd, dai, ai, aq, ent, vlw, blz, mano, porra, caceta), a pontuação, a ordem das palavras e as palavras em inglês. Não complete frases, não acrescente nem tire palavras, não troque palavras por sinônimos. Se não tiver erro, repita igual.
- "accented": o "fixed" com acento e cedilha só nas palavras escritas por extenso que levam acento ("nao" -> "não", "ta" -> "tá", "voce" -> "você", "ja" -> "já", "eh" fica "eh", "vc" fica "vc", "q" fica "q", "funcao" -> "função"). Nada além disso muda.

Responda só com JSON: {"items": [{"n": 1, "kind": "typed", "fixed": "...", "accented": "..."}, {"n": 2, "kind": "voice"}, ...]} com um item por mensagem, na mesma ordem."""


def key():
    with open(AUTH, encoding='utf-8') as f:
        return json.load(f)['opencode-go']['key']


def digest(text):
    return hashlib.sha256(text.encode()).hexdigest()[:16]


def ask(batch, k, session):
    body = dict(model=MODEL, response_format={'type': 'json_object'}, temperature=0,
                messages=[{'role': 'system', 'content': PROMPT},
                          {'role': 'user', 'content': json.dumps([{'n': i + 1, 'text': r['text']} for i, r in enumerate(batch)],
                                                                 ensure_ascii=False)}])
    req = urllib.request.Request(URL, data=json.dumps(body).encode(), headers={
        'Authorization': 'Bearer ' + k, 'Content-Type': 'application/json', 'x-opencode-session': session,
        'User-Agent': 'naimer-keyboard'})
    for attempt in range(4):
        try:
            with urllib.request.urlopen(req, timeout=180) as r:
                out = json.load(r)
            text = out['choices'][0]['message']['content']
            items = json.loads(text[text.find('{'):text.rfind('}') + 1])['items']
            return {int(x['n']): x for x in items if isinstance(x, dict) and 'n' in x}
        except (urllib.error.URLError, TimeoutError, KeyError, ValueError, TypeError, IndexError) as e:
            if isinstance(e, urllib.error.HTTPError) and e.code in (400, 401, 403):
                raise
            time.sleep(2 + 4 * attempt)
    return {}


def sane(orig, fixed):
    """a fix keeps the message: about the same words in the same order (else it was rewritten, not fixed)"""
    if not isinstance(fixed, str) or not fixed.strip():
        return False
    a, b = orig.split(), fixed.split()
    return abs(len(a) - len(b)) <= max(2, len(a) // 5)


def run(rows, store, progress=lambda done, total: None):
    """sorts and fixes the rows not in the store yet; the store (path of prompts.jsonl) gets one line for each"""
    have = {}
    if os.path.exists(store):
        with open(store, encoding='utf-8') as f:
            for ln in f:
                try:
                    r = json.loads(ln)
                    have[r['hash']] = r
                except (ValueError, KeyError):
                    pass
    todo = [r for r in rows if digest(r['text']) not in have]
    total = len(todo)
    progress(0, total)
    if not todo:
        return have
    k, session = key(), 'naimer-' + uuid.uuid4().hex[:12]
    batches = [todo[i:i + BATCH] for i in range(0, len(todo), BATCH)]
    done = 0
    os.makedirs(os.path.dirname(store), exist_ok=True)
    with open(store, 'a', encoding='utf-8') as out, cf.ThreadPoolExecutor(WORKERS) as pool:
        for batch, got in zip(batches, pool.map(lambda b: ask(b, k, session), batches)):
            for i, r in enumerate(batch, 1):
                x = got.get(i)
                if x is None:
                    continue    # no answer for it: asked again next time
                kind = x.get('kind') if x.get('kind') in KINDS else 'other'
                rec = dict(hash=digest(r['text']), id=r['id'], source=r['source'], time=r['time'], text=r['text'],
                           kind=kind, model=MODEL)
                if kind == 'typed':
                    fixed = x.get('fixed') if sane(r['text'], x.get('fixed')) else r['text']
                    acc = x.get('accented') if sane(fixed, x.get('accented')) else fixed
                    rec.update(fixed=fixed, accented=acc)
                have[rec['hash']] = rec
                out.write(json.dumps(rec, ensure_ascii=False) + '\n')
            out.flush()
            done += len(batch)
            progress(done, total)
    return have
