# Teclado do iPhone: modos e modelo local

## Quem escolhe as palavras

O app Naimer tem a opção **Quem escolhe as palavras**:

| modo | o que faz | precisa de |
|---|---|---|
| **Automático** (padrão) | O PC decide quando responde. Sem ele (sem Acesso Total, sem Tailscale, PC desligado ou travado), o iPhone decide. | modelo local no build, para a parte sem PC |
| **Só no iPhone** | Nunca chama o PC. Funciona sem Acesso Total, sem Tailscale e sem rede. | modelo local no build |
| **Anterior: PC ou literal** | O teclado de antes: o PC decide; sem ele, cada tecla escreve a letra tocada. | nada |

Se o build não traz o modelo local, Automático e Só no iPhone funcionam como Anterior. Sem Acesso Total, o iOS pode
não deixar o teclado ler a opção salva no app; nesse caso ele usa Automático, que sem Acesso Total já é o modo local.

## Layout: colunas e fileira de números

- **Uma tecla por coluna** (QAZ, WSX, EDC, RFV, TGB, YHN, UJM, IK, OL, P): a letra da fileira do meio fica grande
  (A S D F G H J K L, e o P) e as de cima e de baixo ficam pequenas, em cinza, juntas dela no centro da tecla. Não há
  separador entre as letras: um toque em qualquer altura da coluna vale o mesmo.
- **Fileira de números 1…0** sobre as colunas, cada número sobre a sua coluna. Ela aparece quando o PC ou o modelo
  do iPhone está lendo as colunas. Os números são as mesmas teclas do 123: vão ao PC como as teclas 1…0, nunca viram
  letra nem sinal e saem exatamente como tocados, mesmo com ⇧ (um ⇧ de um toque é gasto pelo número, como no 123).
  Sem PC, o modelo local os recebe como foram digitados.
- **Durante a digitação:** com uma palavra em andamento, até 3 opções dela ocupam o lugar dos números
  ([Sugestões](#sugestões-durante-a-digitação)). Sem palavra em andamento, os números voltam.
- **Palavra selecionada:** as alternativas ocupam o lugar dos números, sem mexer nas colunas; um número pressionado
  nesse momento é solto.
- **Sem a fileira de números:** no modo literal (sem PC e sem modelo, quando as letras viram teclas separadas), no
  ABC e no 123. Os números continuam no 123, e a altura do teclado é a mesma em todos os modos.

## Sugestões durante a digitação

Enquanto você digita uma palavra nas dez colunas, com o PC ou só no iPhone, a faixa dos números mostra até 3 opções,
como no teclado do iPhone. A altura do teclado não muda, e os números ficam no 123.

- **O que aparece:** a primeira é a leitura atual, a que já está no campo. As outras são as mais prováveis ali entre as
  palavras com as mesmas teclas (vê e vc, nos e nós) e as que estão a um toque errado de distância (a partir de três
  teclas). A palavra que você já escolheu à mão para essas teclas vem antes das outras. Se nada mais é plausível, aparece
  só a leitura.
- **Com o [seu vocabulário](#com-o-seu-vocabulário-opcional)** no app, o quanto você usa cada palavra também conta, e
  entre as de mesmas teclas as suas vêm antes das outras.
- **Onde o dedo caiu na coluna** também conta, com o PC ou sem ele: um toque perto da borda põe na frente as palavras da
  coluna vizinha, até nas de uma ou duas teclas ou com dois toques na beirada; um toque no meio as põe para trás. Essa
  posição não é gravada nem vai ao PC.
- **Tocar numa opção** troca só a palavra atual e põe um espaço. Essa palavra não muda mais. As anteriores continuam
  sendo relidas e podem mudar com o contexto, menos as que você também escolheu. Se as últimas teclas ainda estão sendo
  lidas, a troca espera por elas (no máximo 1,5 s), e o que você digita em seguida entra depois. Apagar antes de ela
  entrar a cancela.
- **Com o PC,** só o campo mostra a palavra escolhida: o PC relê a frase com a palavra como ele a leu. Digitar
  `;` ou `:` (que o PC não tem) ou mexer dentro da palavra escolhida faz o PC recomeçar dali, e o que ficou antes não
  muda mais.
- **O espaço que a opção pôs** some se a tecla seguinte for `.` `,` `?` `!` `:` `;` ou `)`, nas colunas, no 123 ou no
  ABC. O espaço que você digita nunca some, nem o da opção depois de qualquer outra tecla, de mexer no cursor ou de trocar
  de campo.
- **O que você escolhe** entra no perfil temporário, como uma alternativa de palavra selecionada. Tocar na primeira opção
  de uma palavra que ninguém escreve também impede que o corretor mexa nela.
- **O toque vale para a opção que estava lá quando ele começou.** As opções só mudam depois que a tecla foi lida, e
  nunca embaixo do dedo. Escorregar para fora da opção não escreve nada. Se outra tecla é tocada antes de o dedo
  levantar, a opção entra primeiro. Se nesse meio-tempo o cursor, o campo ou a palavra mudou, o toque não faz nada.
- **Um segundo toque no mesmo lugar,** até 0,3 s depois, não escreve o número que voltou para ali.
- **Quando não há opções:** no ABC, no modo literal, no meio de uma palavra, numa palavra começada antes de o cursor se
  mover, e junto de números, @, endereços e hífen: em 19h30 os números continuam na faixa.
- Nenhuma pontuação entra sozinha.

## 123 e #+=: caracteres especiais

Dois painéis, como no teclado do iPhone em português do Brasil, nos lugares das letras e com a mesma altura:

| | 123 | #+= |
|---|---|---|
| 1ª fileira | `1 2 3 4 5 6 7 8 9 0` | `[ ] { } # % ^ * + =` |
| 2ª fileira | `- / : ; ( ) R$ & @ "` | `_ \ \| ~ < > $ € £ •` |
| 3ª fileira | **#+=** `. , ? ! '` apagar | **123** `. , ? ! '` apagar |

- Embaixo ficam **ABC**, 🌐 (quando o iPhone não tem o dele), espaço e ⏎. **ABC** volta ao teclado de onde você veio,
  as dez colunas ou o normal, sem trocar de modo. 123 abre sempre nos números.
- Cada caractere sai exatamente como tocado, com PC, sem PC ou no teclado normal. ⇧ não muda nenhum: um ⇧ de um toque
  é gasto por ele, e a letra seguinte sai minúscula.
- O que ainda espera o PC entra antes do caractere, e o que vem depois dele entra depois. Uma letra do teclado normal
  ainda pressionada quando você toca em 123 é escrita antes.
- Apagar repete se segurado, mesmo que o painel mude. As letras acentuadas ficam no ABC: segure a letra.

## Só letras nas colunas

Em todos os modos, as colunas só viram letras, com ou sem acento (⇧ dá maiúscula). Vírgula, ponto, ?, ;, : e os
outros sinais nunca saem de uma coluna, nem quando o modelo acha que a frase terminou: eles entram só pelo 123,
exatamente onde foram tocados. Os números também nunca saem de uma coluna: só da fileira de números ou do 123.

- **Com o PC:** o PC lê as dez teclas do iPhone, e também as do teclado dele, só como letras. Um sinal do 123 vai ao
  PC como a tecla própria dele (`,` `.` `?` `/` `'` `"` `-`…) e fica como foi digitado. `;`, `:`, `R$`, `&` e os do
  #+= não vão ao PC: saem no iPhone mesmo, depois das teclas anteriores, e o PC recomeça a frase dali. A tecla P solta pelo PC sai `p` (não `;`). Se uma resposta do PC, ou uma correção que ele mande depois,
  trouxer um sinal que você não digitou, o teclado não aceita: escreve as teclas como foram tocadas e o PC lê o campo
  de novo.
- **Só no iPhone:** o modelo local lê as colunas só como letras, e o que vem do 123 vai para ele como foi digitado.
  Se ainda assim ele devolver um sinal (ou a letra de outra coluna) numa coluna, fica a letra tocada.

No modo local:

- as dez colunas continuam inteiras, e cada toque mostra na hora a letra tocada;
- o modelo (`tiny/*.swift`, o mesmo módulo do PC) relê a frase em andamento numa fila de fundo e reescreve só o que
  mudou;
- teclas digitadas enquanto ele lê entram na leitura seguinte: nenhuma se perde;
- uma resposta só vale para as teclas que ela leu, e só se o campo ainda estiver como o teclado deixou. Mexer no
  cursor, selecionar, corrigir ou trocar de app termina a frase, e o que ficou antes do cursor não muda mais;
- frases longas: as palavras mais antigas (além de 64 teclas) ficam fixas e viram contexto, com até 128 caracteres
  antes do cursor;
- o ⏎ espera a última palavra ser decidida (no máximo 1,5 s) antes de entrar, porque um app de chat pode enviar a
  mensagem na hora. O que você digita depois dele espera junto, na ordem;
- ⇧ dá maiúscula, e ela fica mesmo que o modelo diga outra coisa. Números (da fileira de cima ou do 123),
  pontuação e símbolos ficam exatamente como foram digitados;
- se o modelo não carregar, aparece um aviso e o teclado volta a escrever a letra tocada;
- o modelo só é carregado na primeira tecla que o iPhone precisa decidir, não quando o teclado aparece: em
  Automático com o PC respondendo, ele nem sai do disco. Se o iOS avisar que falta memória, o teclado solta o
  modelo e o carrega de novo na próxima tecla.

## Corretor de digitação

Um toque errado muda a sequência de colunas, e aí nem o PC nem o modelo acham a palavra. O teclado corrige isso no
próprio iPhone, com o PC ou sem ele, quando você **fecha a palavra**: espaço, `,` `!` `?` `;` `)` `"` ou ⏎ (antes de o ⏎
entrar). Depois de `.` `:` `/` `-` `@` ele espera o espaço ou o ⏎, porque pode ser um endereço.

- **O que ele conserta:** um erro por palavra de quatro toques ou mais: coluna vizinha, tecla faltando, tecla repetida
  ou duas trocadas de lugar.
- **Onde o dedo caiu, de um lado a outro da coluna** (só quando o iPhone decide): um toque perto da borda pode ter sido
  para a coluna vizinha; no meio, quase nunca. Assim ele também conserta palavras curtas, dois toques na beirada na mesma
  palavra e um erro que forma outra palavra comum, se a outra for bem mais provável ali. A altura do toque nunca conta para
  isso, a posição não é gravada e não vai ao PC.
- **Quando troca sozinho:** fora os toques na beirada, só se ninguém escreve o que foi digitado, e uma única palavra comum, a um erro de
  distância, é muito mais provável ali. Conta quanto se usa cada palavra e, se o build traz o modelo, as duas palavras
  anteriores. Repetir a última letra ou vogal (testee, nãoo) conta como de propósito, a não ser que outra palavra seja
  muito mais provável (coiaas → coisas). Uma palavra que troca uma das teclas digitadas também precisa ser muito mais
  usada que qualquer outra que aproveite todas elas e só tenha uma a mais no meio: por isso "o tecldo" não vira "o
  tecido". Fica como está, e "teclado" é a primeira opção ao selecionar.
- **Com um modelo que lê erros de dedo** (`tiny/noisy`; o `naimer.bin` atual não lê), quando só o iPhone decide: o modelo
  compara a palavra como digitada com a corrigida, pela frase, pelo seu vocabulário e por onde o dedo caiu. Só troca
  quando a corrigida é muito mais provável, ou quando o corretor daqui também tem certeza dela. Na dúvida, fica o que você digitou, e a corrigida aparece entre as 3 opções
  enquanto a palavra está aberta. Risadas e letras esticadas nunca mudam. O corretor daqui continua cuidando sozinho das palavras
  em que o modelo não viu erro, das curtas e dos toques na beirada.
- **Apagar logo depois** desfaz a troca: volta a palavra como foi digitada, com o espaço. O apagar seguinte apaga
  normalmente, e essa sequência de teclas não é mais corrigida até o iOS fechar o teclado. Começar outra palavra e
  fechá-la encerra a chance de desfazer.
- **Apagar antes de a troca aparecer** (o PC ainda não respondeu ao espaço, ou o ⏎ ainda espera o modelo) cancela o
  espaço, o sinal ou o ⏎, e a palavra fica aberta, sem troca. O que você digita em seguida entra na ordem. Se o campo
  mudou nesse meio-tempo, nada disso mexe no novo.
- **Na dúvida,** ele não mexe. Selecione a palavra: as que estão a um erro de distância aparecem entre as alternativas.
- **Se ele trocou pela palavra errada** e você já seguiu digitando, selecione-a: as outras palavras que aquelas teclas
  podiam ser vêm primeiro. Escolher uma delas também impede que essa sequência de teclas seja trocada de novo.
- **O que o corretor não toca:** palavras e gírias que as pessoas usam (a não ser por um toque na beirada), risadas (kkkk, hahaha), letras esticadas (nãoo,
  muuuito), nomes com maiúscula no meio da frase, siglas, endereços, @, #, números, palavras com hífen ou com letra
  acentuada do 123, as que você escolheu ou redigitou à mão, e tudo o que sai do ABC ou do modo literal.
- **Gírias com as teclas de outra palavra:** vc, vê e fé são as mesmas teclas, e blz e boa também. Nada no toque diz
  qual você quis: quem escolhe é o PC ou o modelo do iPhone, e ele pode errar. Selecione a palavra: a gíria está entre as
  alternativas. A que você escolhe ou redigita fica exatamente assim, com qualquer coisa digitada depois. Digitadas de
  novo, as mesmas teclas tendem a voltar como a sua escolha, mas isso não é garantido.
- **Limites:** sem toque na beirada, um erro que forma outra palavra comum não é corrigido, nem dois erros na mesma
  palavra; com o PC, nunca. Um nome raro em minúsculas pode ser trocado: apague para desfazer. Enviar pelo botão do app, sem espaço nem ⏎, não fecha a palavra.
- **Com o PC,** só o campo muda. O PC continua com a palavra que ele digitou, as respostas que já vinham são encaixadas
  em volta da correção, e ele lê o texto corrigido na próxima vez que ler o campo.

## Teclado normal (ABC)

Embaixo de K, L e P fica uma tecla larga **ABC** ("Corrigir com teclado normal"). Ela abre o teclado normal do
iPhone: Q a P, A a L meia tecla para dentro, ⇧ Z a M e apagar, cada letra uma tecla que escreve ela mesma. Na fileira
de baixo ficam 123, 🌐 (quando o iPhone não tem o dele), **10 colunas**, espaço e ⏎.

- nada passa pelo PC ou pelo modelo: as letras saem como tocadas. ⇧ dá maiúscula, apagar repete se segurado,
  segurar uma letra mostra os acentos (á à â ã, é ê, í, ó ô õ, ú ü, ç, ñ) e o 123 tem números, pontuação e símbolos;
- ele continua aberto depois de espaço, ⏎ e em outro campo, até você tocar em **10 colunas**;
- as últimas teclas das colunas, se o PC ou o modelo ainda estiver lendo, são decididas antes (no máximo 1,5 s);
  o que você toca no teclado normal enquanto isso espera e entra depois, na ordem. Depois, nada que o PC ou o modelo
  responda mexe no texto;
- **Redigitar** (numa palavra selecionada) e **ABC** com uma palavra selecionada abrem o mesmo teclado sem apagar nada.
  A primeira letra troca só a palavra: a pontuação e os espaços selecionados junto ficam, e o cursor fica antes
  deles. As alternativas da palavra continuam na faixa de cima. A palavra digitada assim entra no perfil temporário;
- sem nada selecionado, as letras entram no cursor, inclusive no meio da frase;
- ao tocar em **10 colunas**, o PC (ou o modelo) lê o campo de novo a partir do cursor, e o primeiro toque numa
  coluna já é dele.

**Perfil temporário:** as alternativas que você toca e as palavras que você redigita ficam numa lista na memória do
teclado, com no máximo 64 itens, e o modelo as prefere. As teclas das palavras corrigidas e das correções desfeitas
ficam em outras duas, do mesmo tamanho. As listas somem quando o iOS fecha o teclado e nunca são gravadas, registradas
ou enviadas.

## Pôr o modelo no IPA

Os pesos (`tiny/naimer.bin`) não ficam no git e o workflow público nunca os tem. Por isso o IPA do release
`ios-latest` sai sem modelo local, e o job `build` falha se encontrar `tiny/naimer.bin` no git ou no app.

### No Linux, com o IPA do workflow

1. Baixe o IPA: `gh release download ios-latest -p Naimer.ipa` (ou pelo navegador, ou o artifact `Naimer-ipa`).
2. Ponha o modelo dentro dele:

   ```
   python3 ios/scripts/add_model.py Naimer.ipa tiny/naimer.bin        # escreve Naimer-local.ipa
   python3 ios/scripts/add_model.py --check Naimer-local.ipa tiny/naimer.bin
   ```

   O script não usa nada além do Python. Ele:
   - copia o arquivo para `Payload/Naimer.app/PlugIns/NaimerKeys.appex/naimer.bin`;
   - refaz os selos ad hoc que o workflow gerou: o `CodeResources` da extensão e o do app, e o hash do selo de
     recursos no CodeDirectory de cada executável;
   - não mexe nas páginas de código nem nos entitlements, onde fica o app group que o SideStore lê.

   Antes de escrever, ele confere os selos do IPA de entrada com o mesmo código; depois, confere os do IPA que
   escreveu. `--check` faz só essa conferência.
3. Instale o `Naimer-local.ipa` como sempre: mande o arquivo para o iPhone (AirDrop, Arquivos, navegador) e abra no
   SideStore. O SideStore assina tudo de novo com a sua Apple Account na instalação, como faz com o IPA do workflow.
4. No app Naimer, a seção **Quem escolhe as palavras** deve dizer que o build traz o modelo local.

Se você assina com outra ferramenta (zsign, AltServer-Linux, Sideloadly), use o `Naimer-local.ipa` como entrada.
O perfil de provisionamento precisa ter os dois bundle IDs (`…naimer` e `…naimer.keys`) e o app group. O SideStore
cuida disso sozinho.

### Com o seu vocabulário (opcional)

O teclado do iPhone pode partir das palavras que você mais usa (gírias, abreviações, os nomes dos seus programas) em vez
de só do português geral. Só se você pedir, em dois passos, os dois no seu PC:

```
python3 ios/scripts/build_personal.py                   # escreve ~/.local/share/naimer-keyboard/support/iphone-personal.bin
python3 ios/scripts/add_model.py Naimer.ipa tiny/naimer.bin \
    --personal ~/.local/share/naimer-keyboard/support/iphone-personal.bin
```

- **De onde vem:** dos prompts que o teclado do PC já usa: só os digitados, já corrigidos. Nunca os ditados por voz, os
  de outro tipo nem os que você deixou de fora.
- **O que o arquivo tem:** quantas vezes você usa cada palavra e cada sequência de duas ou três. Não tem frases, datas
  nem a origem. O script só mostra totais, nunca uma palavra, e não envia nada.
- **O que nunca entra:** tudo o que tem número, @, barra, sublinhado, hífen ou ponto no meio (telefones, documentos,
  e-mails, endereços, caminhos, chaves, tokens), o que vem logo depois de palavras como senha, token, cpf ou nome, trechos
  entre crases, nomes e sobrenomes comuns, o seu usuário e o nome do PC. Uma sequência só entra se está em três prompts ou
  mais e só tem palavras de listas públicas; uma palavra que não está nelas, só em três ou mais; uma pública mas rara, em
  duas ou mais. Um texto colado várias vezes conta uma vez. É um filtro, não uma garantia: um apelido que você escreve muito pode ficar, sozinho.
- **O arquivo e o IPA com ele** têm permissão 600, e o git os ignora. O script se recusa a escrever num lugar que o git
  veria. Não publique nem mande a ninguém o `Naimer-local.ipa` feito assim. O workflow público falha se achar um.
- **O que muda:** o modelo local lê primeiro as suas palavras, e as vizinhas ainda decidem (vc ou vê). O corretor não
  mexe nelas, a não ser por um toque na borda da coluna, conserta um toque errado nelas, e elas vêm primeiro entre as de
  mesmas teclas, nas alternativas e nas opções durante a digitação. O que você escreveu uma ou duas
  vezes quase não pesa: ainda pode sair outra palavra das mesmas teclas. O que você escolhe à mão, o ABC,
  os sinais e o apagar que desfaz continuam iguais. Sem o arquivo, o teclado funciona como antes.
- **Para atualizar ou tirar:** rode os dois passos de novo, ou faça o IPA sem `--personal`, e instale.

`python3 ios/tests/personal_eval.py tiny/naimer.bin` mede o ganho nos seus prompts, cada um lido sem ele e sem repetições
dele nas contagens, e nos tweets públicos. Só mostra totais. `--only options` mede só as 3 opções, com a posição do toque
simulada: acerto sem tocar em nada, a certa entre as 3 e acerto escolhendo a certa. `--against OUTRO.bin` compara dois
modelos nessas mesmas medidas, com e sem a posição do toque; com `--lines ARQUIVO`, em linhas públicas, sem ler prompts.

### Num Mac, compilando

Com o arquivo em `tiny/naimer.bin`, ou com o argumento `NAIMER_MODEL=/caminho/naimer.bin` no `xcodebuild`, o build copia o modelo
para dentro da extensão e do pacote de testes. Sem o arquivo, ele avisa e segue sem modelo. Com o modelo, o teste
`testRealDecoderTypesAPhraseAndIsMeasured` digita uma frase pública no controller real do Simulador e grava
latência por tecla, tempo de carga e memória (`phys_footprint`) em `$NAIMER_SHOTS/local-metrics.json`:

```
cd ios && xcodegen generate
TEST_RUNNER_NAIMER_SHOTS=$PWD/shots xcodebuild test -project NaimerPhone.xcodeproj -scheme Naimer \
  -destination 'platform=iOS Simulator,name=iPhone 16' CODE_SIGNING_ALLOWED=NO NAIMER_MODEL=$PWD/../tiny/naimer.bin
```

## Testes

`ios/tests/run.sh` roda os testes portáveis (Linux ou macOS). Eles compilam o módulo real, `tiny/*.swift` (só os da
raiz de `tiny/`, como o projeto), e falham se ele não estiver lá; `NAIMER_TINY_DIR=/outra/pasta` aponta outra cópia.
Os testes do modo local usam um decodificador falso numa fila controlada à mão. `ios/tests/personal_test.py`, que ele
também roda, confere com prompts inventados o que `build_personal.py` lê e o que ele nunca deixa passar.

Os pesos são opcionais. Se `tiny/naimer.bin` (ou `NAIMER_TINY_MODEL=/caminho/modelo.bin`) existir, os testes também
digitam com o `TinyDecoder` real:

- uma pessoa sem PC e sem rede toca em pontos aleatórios das colunas, e cada linha tem de sair em PT-BR, com acentos;
- uma palavra redigitada no teclado normal (ABC) volta para as mesmas teclas;
- uma alternativa escolhida à mão volta para as mesmas teclas;
- com o PC travado, as teclas que ele não respondeu viram PT-BR no iPhone;
- com o modelo lento, o ⏎ sai depois de 1,5 s e a resposta atrasada não mexe na linha já enviada;
- nos mesmos tweets, digitados certos, com erros e por um dedo simulado, com e sem a posição do toque: quantas palavras
  saem certas sem tocar em nada, quantas vezes a certa está entre as 3 opções, quantas saem certas tocando nela, e quanto
  as opções custam por tecla (`ios/tests/SuggestionTests.swift`);
- tweets públicos que o modelo não viu (`tools/ptbr/tweets-test.txt`) são digitados com e sem erros de toque, com e sem
  o corretor (`ios/tests/TypoTests.swift`), e o teste mostra quantas palavras saem certas em cada caso;
- os mesmos tweets são digitados por um dedo **simulado**, que erra o meio da coluna com um desvio normal, com e sem a
  posição horizontal do toque (`ios/tests/TouchTests.swift`). Não são toques de gente. `NAIMER_TOUCH_SPREADS=0.15,0.2,0.3`
  escolhe os desvios (em colunas), `NAIMER_TOUCH_TEXT=/arquivo.txt` outro texto, uma frase por linha, e
  `NAIMER_TOUCH_LINES=500` quantas.

Eles também medem carga, ms por tecla e memória (anônima e mapeada) em frases públicas.

`ios/scripts/check_project.py`, que o workflow roda depois do `xcodegen generate`, confere que a extensão e os
testes compilam exatamente `tiny/*.swift` da raiz (nada de `tiny/tests` ou `tiny/tools`), que o app não compila
nada de `tiny/` e que nenhum arquivo do projeto tem caminho absoluto ou é o `naimer.bin`.
