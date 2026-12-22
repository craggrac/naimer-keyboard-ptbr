# Naimer tiny: decodificador offline (Fase 2)

Lê as 10 colunas de volta para texto sem GPU e sem rede: o encoder de caracteres da Fase 1 (`research/tiny`), o
trigrama público e um trigrama das suas frases. É o mesmo módulo Swift no PC (Linux) e no iPhone (iOS 16+), lendo o
mesmo arquivo `naimer.bin`.

```swift
let d = try TinyDecoder(modelURL: url)              // url de tiny/naimer.bin (fora do git)
d.decode("Gneo genH", context: "", personal: [])    // "Tudo bem?"
```

- **`keys`:** a forma compacta de `cols.py`.
  - Cada tecla é a letra da sua coluna (`a s e t g y n i o h`), maiúscula com shift.
  - Espaços e qualquer outro caractere (dígitos, `-`, `!`, emoji…) são literais e saem como entraram.
  - A resposta tem **um `Character` por `Character` de `keys`**. Cada tecla sai como uma das leituras da sua coluna,
    e o shift decide a caixa.
- **`context`:** o texto claro logo antes do cursor. Conta só a última linha:
  - os últimos 32 caracteres, a partir do início de uma palavra, entram no encoder antes das teclas;
  - as duas últimas palavras viram o histórico do trigrama.
- **`personal`:** as frases autorizadas, só em memória.
  - O trigrama pessoal é refeito só quando a lista muda.
  - Se a lista só ganhou frases no fim, lê só as novas: 591 frases levam 48 ms inteiras e 16 ms com uma frase a mais.

- **`counts`** (opcional, ao criar): `TinyDecoder(modelURL: url, counts: try TinyCounts(url: ...))` parte das contagens
  das suas palavras, sem frases. Só o iPhone usa, se o IPA as traz (`ios/LEIAME.md`). Sem elas, a leitura é a mesma.

`TinyDecoder` não é thread-safe: use uma instância por fila. Chamar `decode` a cada tecla com a linha inteira é o uso
previsto. O resultado depende só de (keys, context, personal); os caches só aceleram.

**Erros de dedo** (um `naimer.bin` com as cabeças de edição, de `tiny/noisy`; `d.readsSlips`):

```swift
let r = d.decodeEdits(keys, context: "", personal: [], closed: false)
// r.text: o mesmo de decode
// r.edits: [Edit(range: teclas da palavra em keys, keys: as teclas pretendidas, text: a palavra, margin, touch)]
// r.open: o que a palavra ainda aberta no fim de keys seria, se fechasse agora com um erro
```

- Cada palavra fechada (por espaço, por sinais digitados logo depois dela ou, com `closed`, pelo fim de `keys`) pode
  sair como uma palavra do léxico a um erro de dedo das suas colunas: coluna vizinha, tecla omitida, repetida ou duas
  trocadas.
- **`margin`** diz o quanto (log) a linha com ela é mais provável que a melhor leitura das teclas como digitadas: rede,
  trigrama, suas contagens e, com `touches`, onde cada tecla foi tocada (`touch` é essa última parte). Trocar ou não é
  decisão de quem chama: o teclado só troca com margem alta (`TypoCorrector.trusts`).
- Com um modelo sem as cabeças, `edits` é sempre vazio. Como decidem, o treino e os números: `noisy/README.md`.

## Arquivos

| arquivo | o que é |
|---|---|
| `TinyDecoder.swift` | API, janelas do encoder, leituras de cada pedaço, feixe com o trigrama, caches |
| `TinyNet.swift` | o transformer (int8 → Float32): Accelerate no iOS, kernel SIMD em Swift no resto, threads |
| `TinyLM.swift` | tokens do n-grama, vocabulário/léxico/Kneser-Ney públicos mapeados do arquivo, trigrama pessoal |
| `TinyCounts.swift` | contagens das suas palavras e sequências curtas (`ios/scripts/build_personal.py`), pesadas com o trigrama público |
| `TinyFile.swift` | `mmap` do `naimer.bin`, seções e metadados |
| `py/export.py` | gera `naimer.bin` a partir de um checkpoint (`model.pt`) + texto público (`py/pub.py`); o formato está no docstring |
| `py/ref.py` | o mesmo decodificador em numpy, como referência executável |
| `py/parity.py` | paridade Swift × numpy × torch, só texto público |
| `py/eval_private.py` | acerto nos seus prompts, latência por tecla; só totais, dados fora do repositório |
| `tools/tinybench/` | CLI usada por esses scripts (`decode`, `logp`, `mem`, `personal`, `edits`, `type`) |
| `tests/` | testes em Swift (`TinyChecks.swift` serve também a um XCTest; `TinyBeamChecks.swift` compara o beam com o algoritmo direto) e o stub do Accelerate |
| `tests/beam/ab.sh` | A/B do beam contra outra revisão (`BASE`, padrão `HEAD`): respostas idênticas e `stats.beam` |
| `noisy/` | o modelo que lê erros de dedo: ruído, cabeças de edição, treino no Colab, piloto, validação (`noisy/README.md`) |
| `build.sh`, `check.sh` | compila; roda testes e paridade |

`*.swift` na raiz de `tiny/` não tem `main` e não importa nada além de Foundation e Dispatch (Accelerate no iOS).
Entra direto nos targets. Os tipos auxiliares começam com `Tiny` para não colidir com os dos apps.

## Gerar o modelo

```
P=~/.cache/naimer-tiny/venv/bin/python
$P tiny/py/export.py f8m                # → tiny/naimer.bin (29,1 MiB); --out para outro caminho
```

- **Rede:** lê `~/.cache/naimer-tiny/runs/f8m/model.pt`.
- **Texto público:**
  - `decoder/lang/pt`, que está no repositório;
  - `~/.cache/naimer-tiny/os_ptbr_head.txt`, OpenSubtitles pt_br (CC BY-SA). `NAIMER_OS_TEXT` muda o caminho.
- **Cache:** a parte pública fica em `~/.cache/naimer-tiny/phase2/lm-pub.npz`; a primeira vez leva ~2 min.
- **Nenhum texto pessoal entra no arquivo.** Para ajustar os pesos de decodificação: `--set alpha=…,lam=…,full=…`.

O conteúdo:
- a rede em int8, com uma escala por linha de saída;
- o trigrama Kneser-Ney (2 M palavras de legendas + tweets): 763 mil trigramas e 337 mil bigramas, probabilidades em
  log com 16 bits;
- o vocabulário de 337 mil palavras e o léxico por código de coluna (hash FNV-1a → palavras).

Tudo é lido no lugar via `mmap`: o n-grama não ocupa memória suja.

## Compilar e testar (Linux)

```
tiny/build.sh                 # build/tinybench, build/tinytests, build/kerneltests (swiftc -O -swift-version 5)
tiny/check.sh [MODELO.bin]    # testes + paridade nos dois ramos de matriz e nos dois modos de pesos
LOCK=ARQ tiny/tests/beam/ab.sh [MODELO.bin] [REPETIÇÕES]   # beam atual × BASE em texto público; falha se mudar resposta
python3 tiny/tests/kernel/serve_compare.py MODELO.bin A=naimer-tiny B=outro-naimer-tiny   # respostas e ms lado a lado
```

- **`build.sh stub`:** compila contra `tests/AccelerateStub`, um `cblas_sgemm` com a assinatura do SDK do iOS. Assim o
  ramo Accelerate de `TinyNet.swift` (layout, transposições, `ld*`) roda e é comparado aqui.
- **O que não testei:** o SDK real do iOS não existe nesta máquina, então a compilação com ele não foi testada.

## Integração

### PC (Linux)
- **Pesos:** ficam em int8, reempacotados uma vez em painéis de 8 colunas (8,2 MB com os buffers, contra 29,3 MB
  expandidos para Float32). Cada painel vira Float32 uma vez por produto, num bloco de até 64 KB que cabe no L2, e a
  escala da linha entra no fim: `s[n]·Σ x·q + b[n]`. Vale com ou sem `expandWeights`.
- **Threads:** 4 por padrão; `decoder.threads` muda.
- **Compilação:** `tiny/build.sh` e `linux/tiny/build.sh` compilam também os kernels para x86-64-v3 (AVX2 com FMA) e
  os ligam quando o loader desta máquina tem esse nível. `TINY_X86_64_V3=1` liga sempre; `0` nunca.
  - **Na execução,** esses kernels só rodam se o loader da glibc disser que a CPU tem x86-64-v3. Senão, rodam os
    portáteis (SSE2). `TINY_SIMD=portable` força os portáteis.
  - **Resultado:** o FMA arredonda uma vez por passo, então os log p mudam até 5e-5. As leituras são as mesmas.
  - **Medido no i5-10400F,** com `TinyNet.forward` na janela inteira e 4 threads, p95 em L16/32/64: 6,2/12,3/24,4 ms
    antes (SSE2, pesos Float32); 3,4/6,4/12,7 ms agora.
- **26 teclas e uma mão:** `linux/tiny/Allowed.swift` acrescenta, só no Linux, `decode(allowed:context:personal:)`: o
  que cada posição pode ler em vez das colunas. Por isso as tabelas, os caches e os passos de `TinyDecoder` que ele usa
  não são `private`, e o feixe é `best(_:line:)`; `decode` lê exatamente o que lia (paridade conferida tecla a tecla).

### iPhone
- **Matrizes:** Accelerate (`cblas_sgemm`).
- **Pesos:** ficam em int8 no arquivo mapeado (`TinyDecoder.expandWeights = false`, o padrão em iOS) e são expandidos
  por produto num rascunho de 1,6 MB.
- **Memória suja:** +7 MB em vez de +35 MB, o que importa no limite da extensão de teclado.
- **Arquivo:** vai no bundle ou no App Group e entra por URL.

## Como decide

1. **Encoder:** lê a cauda do contexto e as teclas, e dá a cada tecla o log-prob de cada leitura da sua coluna.
   - **Janela limitada:** linhas de até 64 posições são lidas inteiras.
   - **Acima de 64,** as posições são fechadas em blocos de 16, cada um com 16 de contexto à esquerda (a partir de
     início de palavra) e 16 à direita. Cada bloco é calculado uma vez e guardado; por tecla, só a cauda é refeita.
   - **Última camada:** só para as linhas que serão lidas.
2. **Leituras de cada pedaço** (entre espaços), como na Fase 1:
   - palavras do léxico com aquele código de colunas, **as suas palavras primeiro** (nunca são cortadas pelo limite de
     60 por código);
   - a pontuação das colunas e os literais;
   - as 4 melhores grafias da própria rede, que é como saem siglas e palavras fora do léxico (uma palavra desconhecida
     custa `oov`).
   - A caixa vem do shift. Os literais ficam como estão.
   - **Só letras** (`TinyDecoder(modelURL:lettersOnly: true)` no iPhone, `decode(..., letters: true)` no
     `naimer-tiny`, para as dez teclas do PC e do iPhone): sem a pontuação das colunas, nem nas palavras, nem nas
     grafias da rede, nem no fallback. Um caractere de coluna dado como ele mesmo (`,` `?` `é` digitados exatamente)
     fica como está; o encoder o lê como a tecla da coluna, como o `cols.py` escreve. Sem a opção, o decoder lê como
     o `ref.py`.
3. **Feixe de 32 estados:** pontua `α · rede + log[(1 − λ) P_público + λ P_pessoal]` (trigrama), com o histórico
   inicial vindo do contexto.
   - **Pesos:** α 0,2, λ 0,85, oov −25 e γ 0,5, escolhidos por validação cruzada aninhada nos seus folds.

## Resultados

### Métrica

Os números são dos seus dados, só totais. Os scripts gravam entradas e respostas em
`~/.cache/naimer-tiny/phase2/private`, fora do repositório.

- **Prompts usados:** só os `typed`. Ficam de fora 19 `voice`, 260 `other`, 1 repetido e todo prompt que repete 6
  palavras de uma linha de teste ou contém uma inteira.
- **Folds:** 375 linhas e 4.628 palavras.
  - O pessoal de cada fold são os outros prompts, sem os que se sobrepõem às linhas do fold.
  - A CV aninhada escolhe os pesos de cada fold nos outros quatro.
- **Teste:** 60 linhas e 673 palavras, lido com os pesos escolhidos nos folds. O pessoal são os 591 prompts.

### Acerto: palavras / linhas, %

| | **f8m (7,5 M), escolhido** | p3m (3,3 M) |
|---|---|---|
| folds, CV aninhada | **96,15 / 68,8** | 95,59 / 65,3 |
| folds, pesos do arquivo (os melhores nos 5 folds) | 96,20 / 69,1 | 95,66 / 65,9 |
| teste 60 | **96,29 / 65,0** | 95,99 / 63,3 |
| folds sem lista pessoal | 89,91 / 36,5 | 88,48 / 31,2 |
| teste sem lista pessoal | 91,53 / 40,0 | 90,64 / 35,0 |
| metade da linha dada como contexto (295 linhas): com / sem contexto | 95,74 / 75,3 · 95,30 / 73,2 | 95,07 / 72,9 · 94,89 / 71,9 |

**Comparações:**
- **f8m × p3m, pareado nos folds:** 34 palavras certas só no f8m contra 9 só no p3m (McNemar p = 0,0002). Por linha,
  15 contra 3 (p = 0,008). No teste, 4 contra 2 (p = 0,69).
- **Fase 1 em Python:** f8m CV 95,99 / 67,3 e teste 96,43 / 66,7. A Fase 1 ainda incluía os prompts `other` no
  pessoal.
- **Llama 3.2 1B no teste:** 97,33 / 73,3.

**Erros do f8m nos folds:**
- **outra palavra (97):** sobretudo q/a e oq/lá, nos dois sentidos;
- **só acento (40):** ai/aí, dá/da, to/tô, ta/tá;
- **pontuação (39).**

**O que não mudou o resultado:**
- **λ entre 0,85 e 0,99:** os números ficam iguais. Esses erros são escolhas entre duas palavras que você usa, e o
  trigrama não as separa. Fechar isso exige ajuste fino da rede no seu texto, que esta fase não permite.
- **Siglas em maiúsculas:** já saem certas em 115 de 119 palavras.
- **Palavras suas que o resultado troca por uma que você nunca usou:** são só 8 erros. Por isso não pus um bônus
  extra para elas.

**Janela do encoder (f8m, folds):**

| janela | palavras / linhas |
|---|---|
| inteira até 64 posições (padrão) | 96,20 / 69,1 |
| `full=32` | 96,09 / 68,3 |
| `full=32,block=8,right=8` | 96,11 / 68,8 |

No p3m, ler a linha inteira (até 256) deu 95,68 / 65,3, contra 95,64 / 65,6 com o padrão. A janela custa ~0,1 ponto
e corta o pior caso.

### Latência por tecla

As 60 linhas de teste digitadas tecla a tecla (3.451 chamadas a `decode` com a linha inteira e o pessoal carregado),
no i5-10400F.

| | f8m média / p95 (ms) | p3m média / p95 (ms) |
|---|---|---|
| 1 thread, `-O` | 22,3 / 41,6 | 10,5 / 20,1 |
| 4 threads, `-O` (padrão) | **12,3 / 23,7** | 6,3 / 12,3 |
| 4 threads, `-O -Xcc -march=x86-64-v3` | **9,1 / 16,8** | 4,7 / 9,3 |
| 4 threads, pesos int8 expandidos por produto (antes dos painéis int8) | 16,1 / 27,6 | 7,8 / 14,0 |
| 4 threads, `full=32` (−0,1 ponto nos folds) | 11,4 / 20,9 | |
| 6 threads | 10,8 / 19,9 | |

**Onde vai o tempo (f8m, 4 threads):**
- a rede, ~11 ms;
- o feixe, ~0,95 ms;
- as leituras dos pedaços, ~0,2 ms, porque ficam em cache por pedaço.

**No iPhone,** a conta passa pelo Accelerate. [INFERÊNCIA] Deve ficar abaixo do PC, mas não medi: não há aparelho nem
SDK aqui.

### Tamanho e memória

| | f8m | p3m |
|---|---|---|
| `naimer.bin` | 30,5 MB (rede 7,7 + n-grama/léxico 22,8) | 26,1 MB (rede 3,3 + 22,8) |
| memória suja após 60 linhas, pesos expandidos (PC) | +34,7 MB | +17,9 MB |
| memória suja após 60 linhas, pesos int8 (iPhone) | +7,3 MB | +6,3 MB |
| páginas do arquivo tocadas (limpas, mapeadas) | ~33 MB | ~28 MB |
| carregar: pesos expandidos / int8 | 13,5 ms / 1,6 ms | 7,1 ms / 1,6 ms |

"Memória suja" é o `RssAnon` do processo menos o do processo vazio: é o que conta no limite de uma extensão de teclado.
As páginas do arquivo mapeado são limpas e o sistema pode descartá-las.

### Escolha

**`tiny/naimer.bin` = f8m.**
- **Por que não o p3m:** é o menor, mas é pior de forma significativa nos seus folds (−0,56 ponto em palavras, −3,5 em
  linhas, p = 0,0002) e não fica competitivo.
- **Custo do f8m no iPhone:** com os pesos em int8 ele cabe com folga, ~7 MB de memória suja.
- **Custo no PC:** dobra o tempo da rede. Fica em 12 ms por tecla, ou 9 ms com AVX2.
- **Para trocar para o p3m:** `py/export.py p3m`. O código é o mesmo.

## Paridade

Comparações com `py/parity.py`, em 131 casos públicos:
- linhas de `tools/ptbr`, algumas com contexto de várias linhas e frases públicas como lista pessoal;
- linhas longas, literais, dígitos e maiúsculas.

| comparação | resultado |
|---|---|
| rede: Swift × numpy com os mesmos pesos int8 | diferença máxima de log-prob ≤ 3·10⁻⁵ (p3m e f8m; kernel SIMD e ramo Accelerate; pesos expandidos e int8) |
| int8 × torch fp32 | mesma melhor leitura em 99,91 % (p3m) e 100 % (f8m) das teclas |
| decodificador: Swift × `ref.py` | 131/131 textos idênticos (p3m e f8m); 71/71 com pesos int8; 51/51 em cada modo do ramo Accelerate |

Os testes em Swift cobrem:
- contagem de `Character` com literais, emoji, marcas combinantes, espaços repetidos, entrada vazia e linha com mais de
  256 posições;
- caixa e leituras válidas;
- frases pessoais: `oq vc acha do wasm`, cache trocado e frases acrescentadas;
- resposta igual tecla a tecla e de uma vez;
- contexto de várias linhas;
- arquivo inválido ou ausente.

## Riscos e limites

- **iOS não foi compilado de verdade.** O ramo Accelerate passou pela paridade com o stub, que tem a assinatura de
  `cblas_sgemm` do SDK.
  - `cblas_sgemm` está marcado como obsoleto a partir do iOS 16.4, em favor da nova interface LAPACK. É só aviso.
  - A medição de latência e de memória no aparelho continua pendente.
- **Latência no PC:** sem AVX2, a média do f8m é 12 ms e o p95 24 ms. As linhas longas são as mais caras.
  - Se for preciso, `full=32` corta tempo por 0,1 ponto.
  - Com AVX2, os kernels x86-64-v3 entram sozinhos: veja "PC (Linux)".
- **Tamanho:** o n-grama e o léxico ocupam 22,8 MB do arquivo.
  - Isso pode cair: ids em 24 bits (~1,4 MB), hash de 32 bits no léxico (~1,1 MB), poda de trigramas vistos uma vez.
    O efeito da poda no acerto não foi medido.
  - Como é tudo mapeado, isso não pesa na memória suja.
- **Não fecha a distância para o Llama** (−1,0 ponto no teste). O que sobra é o estilo pessoal: q/a, oq/lá, acentos
  opcionais. A próxima alavanca é o ajuste fino da rede no seu texto (Fase 1, seção 9), que precisa da sua
  autorização.
- **Caso extremo de custo:** linhas muito longas, de milhares de caracteres, refazem o feixe inteiro a cada tecla. A
  rede é limitada pela janela, o feixe não.
- **Arquivos privados:** as entradas e respostas privadas da avaliação ficam em `~/.cache/naimer-tiny/phase2/private`,
  com modo 0700.

## Reproduzir

```
P=~/.cache/naimer-tiny/venv/bin/python
$P tiny/py/export.py f8m && $P tiny/py/export.py p3m --out tiny/build/p3m.bin
tiny/check.sh                                     # público: testes + paridade
$P tiny/py/parity.py tiny/naimer.bin --run f8m    # + int8 × torch fp32
# seus dados (só totais na saída):
$P tiny/py/eval_private.py tiny/naimer.bin --grid "alpha=0.2,0.3,0.4;lam=0.85,0.93;oov=-25,-30"
$P tiny/py/eval_private.py tiny/naimer.bin --context --no-personal
$P tiny/py/eval_private.py tiny/naimer.bin --latency-only --threads 4 [--low-memory]
tiny/build/tinybench mem tiny/naimer.bin LINHAS.txt --threads 4 [--low-memory]
```
