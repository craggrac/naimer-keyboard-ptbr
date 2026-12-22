# Naimer tiny: ler as colunas com erros de dedo

O encoder da Fase 1 (`research/tiny`, `f8m`) lê cada tecla como uma das letras da sua coluna. Aqui ele aprende a ler
também as teclas digitadas com um erro de dedo, os quatro que o corretor do teclado conhece
(`ios/Keyboard/TypoCorrector.swift`):

| erro | exemplo (colunas) |
|---|---|
| coluna vizinha | `obrigado` digitado com o `i` na coluna do `o` |
| tecla omitida | `obrigdo` |
| tecla repetida | `obrrigado` |
| duas teclas trocadas | `obirgado` |

Treino só com texto público, no Colab. No teste do iOS (60 tweets públicos, 506 palavras, 56 com erro):

- **trocando tudo o que o modelo lê como erro:** com erros, 93,3 % das palavras certas, contra 89,1 % hoje (49 dos 56
  erros corrigidos, contra 27); sem erros, 94,1 %, contra 95,1 % ([Resultado](#resultado));
- **trocando só com alta confiança** (o teclado de agora): com erros, 90,7 % (35 dos 56); sem erros, 94,7 %
  ([Só trocar com confiança](#só-trocar-com-confiança)).

A meta de não piorar a digitação certa **não foi atingida** nessas 60 frases. Nos seus prompts, em 123 outros tweets e
em 1.305 tweets de validação, a digitação certa não piorou.

## Arquitetura: cabeças de edição

O encoder devolve um caractere por tecla, e omissão e repetição mudam o comprimento. Avaliei duas opções simples num
piloto (seção [Piloto](#piloto-a-ou-b)) e escolhi a **A**:

- **A, cabeças de edição** (`model.Edits`, a que vai no `naimer.bin`). O corpo da rede é o da Fase 1, com a mesma
  entrada. Duas cabeças leem o estado final de cada posição:
  - `out`, sobre os 88 caracteres de `net.OUT` mais **DEL**: o caractere pretendido naquela tecla, de qualquer coluna,
    ou nenhum (tecla repetida). As 88 primeiras linhas são a cabeça da Fase 1: restritas às leituras da coluna e
    normalizadas ali, são a leitura limpa que `decode` usa, com o mesmo código de antes.
  - `ins`, sobre os 88 caracteres mais **NONE**: o caractere omitido logo antes daquela posição, ou nenhum. Vale em
    toda posição, espaços incluídos, então a última letra omitida de uma palavra cai no espaço depois dela.
- **B, a rede pontua hipóteses editadas** (`model.Judge`, só no piloto): a cabeça da Fase 1 mais um logit por posição
  de "esta tecla não é a pretendida". Cada sequência de teclas a um erro de distância é lida por uma passada própria
  da rede, e vence a com maior P(como pretendido) + log p das leituras.

**Como o decodificador usa as cabeças de A** (`TinyDecoder.decodeEdits`, `ref.py decode_edits`):

1. Uma única passada da rede dá as leituras limpas e as duas cabeças.
2. O texto é o de `decode`, lido das teclas como foram digitadas.
3. Cada palavra fechada de `edit_min`…`edit_max` teclas (4…24) ganha, além das suas leituras, as palavras do léxico
   (e do pessoal) cujas colunas estão a um erro de distância das digitadas.
   - Fechada quer dizer: por espaço, por sinais digitados logo depois dela ou, com `closed`, pelo fim das teclas (o
     return que espera).
   - Só contam as palavras a partir da tecla `from`, as que o teclado ainda não olhou.
4. Em cada palavra assim, toda leitura é pontuada pelo melhor alinhamento com as cabeças (`align`): antes de cada
   tecla no máximo um caractere omitido (`ins`), e a tecla lê o próximo caractere ou nenhum (`out`, DEL); depois da
   última tecla, nada omitido ou o último caractere. A soma é Σ log p. Uma palavra a um erro paga `kappa` a mais.
   Peso da rede nessas palavras: `alpha_e`.
5. Um segundo feixe, com o trigrama, escolhe a leitura de cada pedaço. Toda palavra em que ele escolhe uma palavra a um
   erro vira uma `Edit`: as teclas daquela palavra, as teclas pretendidas e a margem (`margin`), que é o quanto a linha
   vale mais do que com a melhor leitura daquela palavra como digitada (um terceiro feixe).
   - Com `touches`, uma palavra com a coluna vizinha ganha ou perde o que a posição do toque diz (`TouchModel`).
   - A palavra ainda aberta passa pelo mesmo cálculo, sem a linha de `ins` depois da última tecla: `open` é a que ela
     seria se fechasse agora.
   - **Exceção** (`keep_margin`, a regra `overKept` do corretor): uma palavra com a coluna vizinha fica como digitada
     quando outra, que mantém todas as teclas e só ganha uma omitida no meio, é quase tão comum quanto ela (menos de
     2,5 de log do unigrama de diferença).

**No teclado** (`KeyboardSession`, `LocalDecoding`):
- Só uma edição de alta confiança é aplicada ([Só trocar com confiança](#só-trocar-com-confiança)). Nas outras, fica o
  digitado, e a palavra corrigida é uma das 3 opções enquanto a palavra está aberta.
- A edição é aplicada como já se fazia com o corretor: as teclas da palavra viram as pretendidas, a palavra aparece e
  o decodificador relê a linha. Backspace logo depois desfaz, como antes.
- O corretor continua olhando as palavras em que o decodificador não viu erro (`correctorAlongside`).
- Com um modelo que lê erros, o return relê a linha com a última palavra fechada antes de ser digitado.
- Com a correção desligada, ou com um modelo sem as cabeças, nada muda.

## Piloto: A ou B

`pilot_eval.py`, linhas de validação públicas (seção [Dados](#dados)), em minúsculas e só letras, como as dez teclas
digitam. Cada palavra de 4 letras ou mais do léxico público recebe um erro com probabilidade 1/3. Os candidatos são as
palavras da lista (30 por código) a um erro das teclas digitadas. Cada método escolhe por
`pontuação da rede + β · log(frequência) + κ · [teclas mudadas]`, com β e κ escolhidos nas linhas pares e medidos nas
ímpares. B0 é o `f8m` sem treino, pontuando as hipóteses só pelas leituras.

Duas rodadas na T4, a partir do `f8m`, com o mesmo orçamento para A e B:

| | slips certos | limpas mantidas | todas | omissão | vizinha | repetida | trocada |
|---|---|---|---|---|---|---|---|
| 12 M caracteres, LR 3e-4: A | 71,44 % | 96,84 % | 88,13 % | | | | |
| 12 M: B | 77,90 % | 96,87 % | 90,36 % | | | | |
| 40 M, LR 5e-4: A | 75,50 % | 97,18 % | 89,75 % | 313/550 | 406/480 | 242/262 | 173/210 |
| 40 M: B | 78,36 % | 96,98 % | 90,59 % | 330/550 | 415/480 | 245/262 | 187/210 |
| B0 (`f8m`, sem treino) | 76,36 % | 97,22 % | 90,07 % | 309/550 | 413/480 | 242/262 | 183/210 |

São 1.502 palavras com erro e 2.877 sem erro na metade medida.

**Escolha: A.**
- **Custo.** B precisa de uma passada da rede por hipótese. Nas linhas de validação, uma palavra de 4 letras ou mais tem
  em média 11,2 códigos a um erro com palavras do léxico (mediana 6, p90 33). A passada inteira domina o tempo de
  `decode` (~11 ms no PC com 4 threads), então B somaria ~120 ms por palavra fechada, ~360 ms no p90. A não acrescenta
  passada nenhuma: as cabeças custam 2 × 89 × 320 multiplicações por posição.
- **Curva.** De 12 M para 40 M caracteres, A subiu 1,6 ponto em "todas" e B, 0,2. A diferença caiu de 2,2 para 0,8
  ponto, e o treino longo tem 12 vezes mais dados.
- **Contra A:** no piloto, B ficou à frente nas duas rodadas, e A com 40 M ainda ficou abaixo de B0. O ponto fraco de
  A era a omissão: a cabeça `ins` acertava só 15 % das letras omitidas em 40 M.

## Dados

`pack.py` monta o pacote enviado ao Colab, só com as linhas públicas que a Fase 1 já tinha limpado
(`~/.cache/naimer-tiny/corpus`). Nenhum prompt, perfil, frase do usuário ou peso ajustado com eles foi enviado.

- **Fontes e mistura** (as do `f8m`): WildChat-4.8M, usuários no Brasil, 22 % (ODC-BY); `aug`, WildChat e tweets
  "chatificados", 12 %; respostas do assistente do WildChat, 14 %; Stack Overflow em Português, 22 % (CC BY-SA);
  oasst2 pt-BR, 5 % (Apache-2.0); tweets do ToLD-Br e as linhas de chat do repositório (`tw`), 6 %; OpenSubtitles
  2018 pt_br, 19 %.
- **Validação separada do treino:** as linhas que o `research/tiny/train.py` reservou de cada fonte (`Source.val`, até
  2.000) ficam em `dev/`. Nem o `f8m` nem este treino as viram.
- **Teste separado:** sai do treino e da validação toda linha que repete 6 palavras seguidas de uma linha de
  `tools/ptbr/tweets-test.txt` (as frases do teste do iOS) ou contém uma linha curta dele inteira. Foram 207 linhas
  de treino e 2 de validação.
- 135 M de caracteres de treino, 38 MB em xz.

**O `f8m` usou dados do usuário?** Não nos pesos.
- A mistura (`runs/f8m/config.json`) só tem fontes públicas. O `tw` é `memory-casual.txt` (ToLD-Br, CC BY-SA 4.0,
  `tools/ptbr/tweets.py`) e `front-casual.txt`, 121 frases genéricas que estão no repositório.
- Os prompts pessoais entraram só para tirar linhas públicas que se sobrepunham a eles e como validação registrada no
  log. O `model.pt` é o do último passo, sem escolha por essa validação.
- A escolha do tamanho (`f8m` contra `p3m`) e os pesos de decodificação usaram os folds pessoais, mas isso não está
  nos pesos da rede. Os pesos de decodificação do `naimer.bin` instalado também não foram enviados.

## Treino

`train.py`: AdamW (β 0,9/0,98, wd 0,1), aquecimento de 2 %, cosseno até 10 %, lotes de 16 mil posições, fp16 na T4.

- **Erros** (`noise.py`): 25 % das linhas ficam limpas. Nas outras, cada palavra recebe um erro com probabilidade 0,2.
  O tipo segue as prioris do corretor: vizinha e omissão 1/3 cada, repetida e trocada 1/6 cada. Em 30 % das linhas
  entra um espaço no fim, para a última palavra fechada.
- **Perda:** entropia cruzada de `out` nas teclas e de `ins` em toda posição.
- **Inicialização:** corpo e as 88 linhas de `out` do `f8m`. A linha DEL e a cabeça `ins` começam pequenas, com
  viés para "nenhum".

Duas etapas na T4 do Colab, com a franquia já paga da conta (sem compra nem mudança de plano). Cada VM foi
encerrada pelo próprio script, e `colab sessions` confirmou a saída:

| etapa | caracteres | LR | vazão | VM | unidades | validação no fim: `out` limpo / `out` com erro / `ins` |
|---|---|---|---|---|---|---|
| piloto 1 (A e B, 12 M cada) | | 3e-4 | 93–98 mil/s | 9,8 min | 0,21 | A: 97,07 / 40,28 / 1,95 % |
| piloto 2 (A e B, 40 M cada) | | 5e-4 | 99–101 mil/s | 21,3 min | 0,41 | A: 97,47 / 61,05 / 14,92 % |
| `n8m`, do `f8m` | 500 M | 5e-4 | 137 mil/s | 65,2 min | 1,36 | 98,20 / 76,83 / 44,40 % |
| upload que falhou (VM encerrada) | | | | 3,9 min | 0,04 | |
| **`n8m2`, do `n8m`** | 500 M | 3e-4 | 120 mil/s | 73,8 min | 1,59 | **98,34 / 79,57 / 48,49 %** |

- **Total:** saldo de 314,85 para 311,24 unidades, ou **3,61 unidades** das 40 autorizadas.
- **Validação do treino:** as linhas de `dev/` de `wc48_user`, `tw` e `subs` (400 de cada), com erros sorteados uma vez.
  As colunas são a acurácia do argmax nas teclas sem erro, nas teclas com erro e nas letras omitidas.
- **A segunda etapa** recomeçou o cosseno (aquecimento de 1 %, semente 2). Ela foi decidida porque o `n8m` ainda lia
  as frases certas 0,13 ponto abaixo do `f8m` (5 palavras de 3.900; seção seguinte) e a perda ainda caía.
- **Pesos:** `~/.cache/naimer-tiny/noisy/runs/n8m2/model.pt` (7.555.058 parâmetros, 28.890 a mais que o `f8m`), fora do
  git.

## Validação e pesos

Esta seção e a seguinte são de quando o teclado aplicava toda edição lida. A decisão de agora está em
[Só trocar com confiança](#só-trocar-com-confiança).

Toda escolha abaixo usou só linhas públicas de validação, nunca as frases do teste do iOS.

**No decodificador** (`tune.py`). São 300 linhas de `dev/` (`wc48_user` e `tw`), em minúsculas e só letras, com 3.900
palavras. Cada palavra de 4 letras ou mais recebe um erro com probabilidade 1/3, de tipo uniforme: 737 erros. As linhas
são digitadas como no iPhone (`tinybench type`): cada palavra é fechada por espaço (a última, por return) e a edição da
palavra recém-fechada entra no lugar. Palavras certas de 3.900:

| | linhas com erros | linhas certas |
|---|---|---|
| `f8m`, só `decode` (o atual, sem corretor) | 3.049 | 3.778 |
| `n8m2`, só `decode` | 3.053 | 3.779 |
| `n8m2` + edições, κ −4, α 0,35 | 3.627 | 3.762 |
| **`n8m2` + edições, κ −6, α 0,35 (o arquivo)** | **3.609** (549 de 737 erros) | **3.768** |
| `n8m2` + edições, κ −8, α 0,35 | 3.582 | 3.771 |
| `n8m2` + edições, κ −6, α 0,2 | 3.603 | 3.765 |
| `n8m` (1ª etapa) + edições, κ −6, α 0,35, sem a regra de manter as teclas | 3.609 | 3.763 |

- **κ e α:** testei κ de −4 a −10 no `n8m` e de −4 a −8 no `n8m2`, com α 0,2 e 0,35. Nenhum κ deixa as linhas certas
  no nível do `f8m`. Cada κ mais rígido perde mais erros corrigidos do que ganha em linhas certas: de −6 para −8, são
  3 palavras certas a mais e 28 erros corrigidos a menos. Escolhi κ −6, α 0,35.
- **O que não ajudou e saiu do código:**
  - uma margem sobre a segunda palavra a um erro: com κ −4 e margem 3, 545 erros e 3.759 certas, pior que κ −6 sozinho;
  - um κ próprio para a tecla omitida (de −6 a −10): na mesma fronteira de κ.
- **Uma regra que ficou, mesmo custando na validação: manter as teclas** (`keep_margin` 2,5, a `overKept` do corretor).
  Uma palavra com a coluna vizinha só vale se for muito mais comum (log do unigrama ≥ 2,5) que outra que mantém todas
  as teclas digitadas e só ganha uma omitida no meio.
  - Sem ela, `tecldo` vira `tecido`, um erro relatado (`TypoTests.testReportedSlips`); com ela, fica como digitado e
    `teclado` é oferecido.
  - No `n8m`, com κ −6, custou 10 erros corrigidos (553 para 543) e devolveu 2 palavras certas (3.763 para 3.765).
- **Erros corrigidos por tipo** (`n8m`, κ −6, sem a regra): trocada 133/159, repetida 199/224, vizinha 135/165,
  omitida 97/189.
- **Edições indevidas nas linhas certas:** 14 em 3.900 palavras, 8 delas de tecla omitida.

**No teclado** (`ios/tests`, com `NAIMER_TYPO_LINES`). É o mesmo teste do iOS, mas em três blocos de 60 linhas de
`dev/tw` que não são as do `tune.py`: `~/.cache/naimer-tiny/noisy/val-typos-{0,1,2}.txt`. O teste digita cada palavra
tocando qualquer letra da coluna e põe um erro em toda 3ª palavra de 5 letras ou mais.

| bloco | `f8m` + corretor (atual): certas / erros corrigidos / digitação certa | `n8m2` + edições + corretor |
|---|---|---|
| 0 (774 palavras, 100 erros) | 94,8 % / 67,0 % / 99,2 % | **98,8 % / 97,0 % / 99,2 %** |
| 1 (816, 102) | 94,5 % / 61,8 % / 99,6 % | **98,4 % / 90,2 % / 99,5 %** |
| 2 (699, 93) | 94,6 % / 62,4 % / 99,6 % | **97,9 % / 88,2 %** / 99,4 % |

- **Corretor junto ou só as edições** (`KeyboardSession.correctorAlongside`): com o `n8m`, o corretor olhando também as
  palavras que o decodificador deixou deu 98,6 / 98,3 / 98,0 %, contra 98,4 / 98,0 / 98,0 % sem ele. A digitação certa
  não mudou. Ficou ligado.

## Resultado

O teste do iOS (`ios/tests/run.sh`, `testTyposWithTheModel`: 60 tweets públicos de `tools/ptbr/tweets-test.txt`, 506
palavras, erro em 56). Foi lido uma vez com a configuração escolhida na validação, comparado ao `naimer.bin` atual
(`f8m`) com o mesmo código:

| | `f8m` + corretor (atual) | **`n8m2` + edições + corretor** |
|---|---|---|
| com erros, palavras certas sem correção nenhuma | 83,6 % | 83,6 % |
| **com erros, palavras certas** | 89,1 % | **93,3 %** |
| **erros corrigidos** | 48,2 % (27/56) | **87,5 % (49/56)** |
| sem erros, palavras certas sem correção | 95,1 % | 94,9 % |
| **sem erros, palavras certas com correção** | **95,1 %** (0 linhas mudadas) | 94,1 % (5 linhas mudadas) |
| fechar uma palavra (PC, mediana / p95) | 30,7 / 70,8 ms | 35,6 / 101,6 ms |
| memória anônima do teste (antes do teto do cache, abaixo) | +1,1 MB | +5,2 MB |

**Negativo:** a digitação certa piorou 1,0 ponto (5 palavras de 506), e a suíte do iOS falha num check com o `n8m2`:
`tiny typos: words typed right stay`, que só tolera uma palavra a menos.
- **De onde vêm as 5 palavras:** 4 da correção e 1 da leitura (sem correção, 94,9 % contra 95,1 %).
- **As 5 trocas:**
  - `resident` → `residente`;
  - `hahahahahhahah` → `hahahahahahah`;
  - `calar` → `falar`;
  - `grga` → `brota`;
  - `gramacho` → `tramando`.
- São quase todas palavras fora do léxico (inglês, risada, gíria ou erro do próprio tweet, nome de lugar), trocadas
  por uma palavra comum a um erro de distância. A exceção é `calar`, que está no léxico e virou `falar`.
- Na validação, a perda era menor: no teclado, 0,0 / 0,1 / 0,2 ponto nos três blocos. No decodificador, 10 palavras
  de 3.900 (14 edições indevidas: 9 de palavras do léxico, 5 de palavras fora dele).
- Nada foi ajustado depois de ler o teste. A configuração é a escolhida na validação.
- O teste foi lido uma segunda vez depois de uma mudança só de desempenho (edições apenas nas palavras que o teclado
  ainda não olhou). Os números de acerto foram idênticos.

Com o `f8m`, a suíte passa inteira com o código novo, e os números são os de antes.

**Tamanho e memória** (`bench.py`, i5-10400F, 4 threads, pesos em int8 como no iPhone, sob o lock de CPU):

| | `f8m` | `n8m2` |
|---|---|---|
| `naimer.bin` | 30.479.504 bytes | 30.509.312 bytes (+29,8 KB: as cabeças) |
| parâmetros da rede | 7.526.168 | 7.555.058 |
| pesos e buffers do decodificador (`residentBytes`) | 8,2 MB | 8,3 MB |
| fechar uma palavra, linhas de validação com erros (média / p50 / p95) | 8,05 / 7,24 / 17,6 ms | 12,2 / 9,6 / 35,1 ms |
| por tecla, `decode` (média / p95) | 2,71 / 5,67 ms | 2,73 / 5,75 ms |
| memória anônima, `casual-test.txt` tecla a tecla | +13,7 MB | +13,9 MB |
| memória anônima, teste de latência do iOS (`main.swift`, 145 teclas) | +4,1 MB | +4,1 MB |

- **Teto do cache:** cada janela lida com as cabeças guarda 2 × 89 números a mais por posição. Sem teto, o cache de
  256 janelas fazia o teste de latência do iOS crescer +6,6 MB contra +4,2 MB.
- **O teto:** 256 janelas ou 2 MB, o que vier antes. Um modelo sem as cabeças nunca chega aos 2 MB, então nada muda
  para ele.
- **Tempo:** fechar uma palavra custa ~1,5 vez a média e ~2 vezes o p95 do `f8m`. É o segundo feixe e as palavras a
  um erro.

## Só trocar com confiança

Aplicar toda edição lida troca palavras certas que o léxico não tem (gírias, nomes, risadas, estrangeirismos): para o
trigrama, qualquer palavra comum vale mais que uma desconhecida. Agora o decodificador diz a margem e o teclado decide
(`TypoCorrector.trusts`):

```
margem + 2 · toque + 3 · [tecla repetida ou duas trocadas] ≥ 7
```

- **Margem:** rede, trigrama, suas contagens, κ e a posição do toque, da frase corrigida contra a frase como digitada.
- **Toque:** o que a posição diz, além do que já está na margem. Vale 0 sem ela.
- **Nunca trocam sozinhas**, por regra geral e sem lista de palavras: risadas (só duas colunas: kkkk, hahaha) e a última
  letra ou vogal esticada (nãoo). As duas regras já eram do corretor.
- **Abaixo de 7,** a palavra só muda se o corretor, com as regras dele, também tem certeza das mesmas teclas.
- **Na dúvida** fica o digitado, e a correção entra nas 3 opções (no último lugar, se nada a pôs antes). Só com as opções
  de antes, 10 % das correções certas em dúvida não apareciam.
- **O corretor** continua sozinho nas palavras em que o modelo não viu erro. É ele quem lê dois toques na beirada e
  palavras curtas: nada disso sai do modelo.

**Validação** (`social.py`): tweets do ToLD-Br (CC BY-SA 4.0), do mesmo sorteio e com o mesmo filtro de `tweets-test.txt`.

- **Fora:** os 200 do teste, toda linha igual a uma de treino (todos os corpora) e quem repete 6 palavras seguidas do
  teste, de `memory-casual.txt` ou de `aug`.
- **Tamanho:** `choose.txt`, 2.005 linhas e 17,0 mil palavras, onde tudo foi escolhido; `confirm.txt`, 1.305 linhas e
  11,0 mil palavras, só para conferir.
- **Mais difícil que o teste:** as linhas com todas as palavras no dicionário e sem ofensa foram para o treino. Aqui toda
  linha tem uma palavra fora dele ou um xingamento; no sorteio inteiro são 44 % delas.
- **Limite:** a lista de frequências (`words-casual.tsv`) conta palavras de todos os tweets do ToLD-Br, os do teste
  também.

**Como foi escolhido.** Em `choose.txt`, digitado certo e com erros, com e sem a posição do toque (simulada, 0,2 coluna), e
por um dedo simulado com desvio de 0,25:

- Comparei a margem com 20 sinais a mais por regressão logística e árvores, em 5 partes por linha. A fórmula acima fica
  perto da regressão com todos, e as árvores não foram melhores.
- **O limiar 7** é o menor inteiro em que não se trocam mais palavras certas do que o corretor sozinho já troca.
- **O acordo com o corretor** entrou depois, sem mexer no limiar: sem ele, erros relatados que o teclado já conserta
  (escrebi, coiaas, obrigdo, obrugado) ficavam como digitados em alguns casos, e a suíte do iOS falhava.
- Usar as cabeças para reordenar as 3 opções não mudou o acerto (menos de 0,2 ponto) e ficou de fora.

| `choose.txt`, 16.983 palavras | corretor sozinho | só com margem ≥ 7 | **com o acordo (o de agora)** |
|---|---|---|---|
| certas trocadas, sem / com o toque | 26 / 35 | 24 / 35 | 34 / 45 |
| erros recuperados (2.110), sem / com o toque | 762 / 923 | 939 / 1.134 | 1.015 / 1.180 |
| dedo simulado (2.807) | 1.719 | 1.896 | 1.908 |

São contas sobre as decisões gravadas de uma passada só, todas com a leitura do `n8m2`. O acordo troca mais palavras certas
que o corretor sozinho, mas a leitura melhor do `n8m2` compensa: em `confirm.txt`, a digitação certa sobe. Boa parte das "certas
trocadas" é erro do autor do tweet (carlho → caralho, demai → demais).

**Medido no teclado** (`ios/tests/personal_eval.py --against`), o `f8m` atual → o `n8m2`, os dois com este código. Os
prompts são lidos com contagens feitas sem eles, os tweets do teste com as dos prompts, e `confirm.txt` sem contagens.

**As 60 frases foram lidas duas vezes.** A primeira, com tudo já fixado; a segunda, depois do acordo com o corretor. Sem erros
e com os 56 erros, as duas deram o mesmo; com o dedo simulado, 452 palavras certas na primeira e 455 na segunda.

| palavras certas sem tocar em nada | `confirm.txt` (11.043) | 60 frases (506) | outros 123 tweets (970) | seus prompts (9.797) |
|---|---|---|---|---|
| sem erros | 88,43 → 88,68 % | **95,06 → 94,47 %** | 93,20 → 93,20 % | 93,52 → 93,78 % |
| sem erros, sem o toque | 88,49 → 88,75 % | **95,06 → 94,47 %** | 93,30 → 93,30 % | 93,61 → 93,89 % |
| com erros | 82,41 → 84,54 % | 89,72 → 91,11 % | 88,04 → 89,90 % | 88,41 → 90,41 % |
| com erros, sem o toque | 81,51 → 83,63 % | 89,13 → 90,51 % | 87,53 → 89,38 % | 87,65 → 89,66 % |
| dedo simulado, 0,25 | 83,91 → 84,90 % | 89,92 → 89,92 % | 88,04 → 89,69 % | 88,76 → 90,21 % |
| **erros recuperados** | 535 → 729 de 1.324 | 30 → 38 de 56 | 57 → 70 de 109 | 481 → 649 de 1.030 |
| **sem o toque** | 430 → 623 de 1.324 | 27 → 35 de 56 | 52 → 65 de 109 | 401 → 570 de 1.030 |

| com a posição do toque | 60 frases | outros 123 tweets | seus prompts |
|---|---|---|---|
| certa entre as 3, sem erros | 97,83 → 97,43 % | 96,70 → 96,70 % | 97,49 → 97,52 % |
| certa entre as 3, com erros | 96,25 → 96,84 % | 95,36 → 95,77 % | 95,88 → 96,27 % |
| certa entre as 3, dedo simulado | 96,84 → 96,84 % | 94,95 → 95,46 % | 95,95 → 96,43 % |
| escolhendo a certa, sem erros | 96,44 → 96,44 % | 95,98 → 96,08 % | 96,56 → 96,43 % |
| escolhendo a certa, com erros | 94,86 → 95,85 % | 94,54 → 95,36 % | 95,07 → 95,35 % |
| escolhendo a certa, dedo simulado | 95,85 → 96,05 % | 93,81 → 94,95 % | 95,07 → 95,40 % |

- **O critério falhou nas 60 frases:** sem erros, 478 palavras certas contra 481. Na suíte do iOS, sem as suas contagens,
  são 479 contra 481: uma troca (gramacho) e uma leitura diferente. A diferença cabe no acaso (−0,59 ponto,
  95 % entre −1,77 e +0,59), mas o critério era não piorar.
- **A suíte do iOS passa** com os dois modelos. O teste dela sobre digitação certa compara cada modelo com ele mesmo sem
  correção, não com o outro.
- **Passou nos prompts:** +0,27 ponto sem erros (95 % entre +0,06 e +0,47), +1,99 com erros.
- **O preço da confiança:** nas 60 frases, sem o toque, 35 dos 56 erros em vez dos 49 de quando tudo era trocado.

**Tempo e memória** (`bench.py`, PC, 4 threads, sob o lock de CPU):

| | `f8m` | `n8m2` |
|---|---|---|
| por tecla (média / p95) | 6,9 / 11,9 ms | 8,7 / 15,5 ms |
| fechar uma palavra (média / p95) | 6,4 / 11,7 ms | 11,0 / 26,5 ms |
| memória anônima, `casual-test.txt` tecla a tecla | +13,9 MB | +13,8 MB |

## Paridade

`tiny/check.sh ~/.cache/naimer-tiny/noisy/naimer-n8m2.bin` passa inteiro. São os testes em Swift (com a seção 8,
de erros de dedo) e `py/parity.py` em quatro modos: kernel SIMD e ramo Accelerate, cada um com pesos expandidos e em
int8.

| comparação | resultado |
|---|---|
| rede, Swift × numpy | diferença máxima de log p de 3,8·10⁻⁵ (SIMD) e 2,2·10⁻⁵ (Accelerate) |
| int8 × torch fp32 (`--run`) | mesma melhor leitura em 100 % das teclas |
| `decode`, Swift × `ref.py` | 131/131 textos iguais |
| `decodeEdits`, Swift × `ref.decode_edits` | 70/70 casos iguais (texto, edições e palavra aberta), margens a 1,3·10⁻⁵. São linhas de `casual-test.txt` e `formal-test.txt` com erro em metade das palavras de 4 teclas ou mais, sinais depois de algumas palavras, `closed`, `from` e `touches` variados |

O `naimer.bin` atual (`f8m`, sem as cabeças) continua passando os testes em Swift. Com ele, `decodeEdits` não devolve
edições e o teclado segue com o corretor, como antes.

## Limites

- **A digitação certa piora nas 60 frases** (−0,6 ponto; −1,0 quando tudo era trocado). O `naimer.bin` instalado não foi
  trocado. Usar o `n8m2` é uma decisão sua.
- **O toque é simulado** em toda medida, e o peso dele na decisão foi escolhido assim.
- **Um erro por palavra**, só em palavras de 4 a 24 teclas, e só para palavras do léxico ou da lista pessoal. Dois
  erros na mesma palavra, palavras curtas e palavras desconhecidas ficam com o corretor ou como digitadas.
- **Shift** só na primeira tecla da palavra.
- **A tecla omitida é o ponto fraco:** na validação, 97 de 189 omissões foram corrigidas, contra 82–89 % dos outros
  tipos.
- **Return espera mais uma leitura** quando o modelo lê erros: o decodificador relê a linha com a última palavra
  fechada antes de o return ser digitado.
- **iPhone:** nada foi medido num aparelho; os tempos são do PC.
- **Pesos de decodificação:** α, λ, oov e γ são os do `f8m`, escolhidos nos seus folds na Fase 2, e os das suas contagens
  também foram escolhidos com ele.
- **Linhas de validação mais fáceis que o teste:** as linhas do teclado de `dev/tw` ficam em 99 % sem erros, contra
  95 % no teste.
- **Dados:** os mesmos do `f8m`. O WildChat pode ter nomes, e as legendas do OPUS não declaram licença.

## Reproduzir

```
P=~/.cache/naimer-tiny/venv/bin/python
$P tiny/noisy/pack.py                                   # pacote público, ~3 min
$P tiny/noisy/noise.py                                  # confere que os alvos refazem o texto
# piloto e treino no Colab (conta logada na CLI; custo em unidades de computação):
NAIMER_COLAB_OK=1 python3 tiny/noisy/colab_run.py JOB.sh --put BUNDLE.tar=bundle.tar --gpu T4 --max-cu 4
#   BUNDLE: tiny/py/{net,cols}.py em py/, tiny/noisy/*.py em noisy/, o pacote em pack/, words-casual.tsv e f8m.pt
#   ({'model', 'size'} do runs/f8m/model.pt); JOB.sh: tar xf bundle.tar; python3 noisy/train.py out/n8m --variant A
#   --init f8m.pt --pack pack --chars 5e8 --lr 5e-4 --workers 2 (o piloto: pilot_eval.py)
$P tiny/py/export.py RUN_DIR --out ~/.cache/naimer-tiny/noisy/naimer-n8m.bin
$P tiny/py/parity.py MODELO.bin --run RUN_DIR             # paridade Swift × numpy × torch, edições incluídas
$P tiny/noisy/tune.py MODELO.bin --grid "kappa=-4,-6,-8;alpha_e=0.2,0.35"   # validação pública
flock ../opt-cpu.lock $P tiny/noisy/bench.py MODELO.bin    # latência e memória
python3 tiny/noisy/social.py told.csv                    # tweets de validação, fora do git (~/.cache/naimer-tiny/social)
python3 ios/tests/personal_eval.py MODELO.bin --against ATUAL.bin [--lines ~/.cache/naimer-tiny/social/confirm.txt]
NAIMER_TINY_MODEL=MODELO.bin bash ios/tests/run.sh       # teste do iOS (NAIMER_TYPO_LINES: outras linhas)
```

Saídas do Colab (eventos, uso antes e depois, log, pesos): `~/.cache/naimer-tiny/noisy/colab-DATA/`, fora do git.
