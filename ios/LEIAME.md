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

No modo local:

- as dez colunas continuam inteiras, e cada toque mostra na hora a letra ou o sinal tocado;
- sob K, L e P ficam os sinais dessas teclas no PC: `,` `.` `;` e `/` `'` lado a lado (com ⇧, `<` `>` `:` `?` `"`).
  Como no PC, eles são a mesma tecla da coluna: o modelo escolhe entre letra e sinal, sem preferência pelo lugar
  tocado. Sinais exatos ficam no 123. Quando as letras viram teclas separadas (sem modelo, ou ao redigitar), os
  sinais saem da coluna e K, L e P vão até embaixo;
- o modelo (`tiny/*.swift`, o mesmo módulo do PC) relê a frase em andamento numa fila de fundo e reescreve só o que
  mudou;
- teclas digitadas enquanto ele lê entram na leitura seguinte: nenhuma se perde;
- uma resposta só vale para as teclas que ela leu, e só se o campo ainda estiver como o teclado deixou. Mexer no
  cursor, selecionar, corrigir ou trocar de app termina a frase, e o que ficou antes do cursor não muda mais;
- frases longas: as palavras mais antigas (além de 64 teclas) ficam fixas e viram contexto, com até 128 caracteres
  antes do cursor;
- o ⏎ espera a última palavra ser decidida (no máximo 1,5 s) antes de entrar, porque um app de chat pode enviar a
  mensagem na hora. O que você digita depois dele espera junto, na ordem;
- ⇧ dá maiúscula (num sinal, o de ⇧: `?` em vez de `/`), e ela fica mesmo que o modelo diga outra coisa. Números,
  pontuação e letras acentuadas do 123 ficam exatamente como foram digitados;
- se o modelo não carregar, aparece um aviso e o teclado volta a escrever a letra tocada;
- o modelo só é carregado na primeira tecla que o iPhone precisa decidir, não quando o teclado aparece: em
  Automático com o PC respondendo, ele nem sai do disco. Se o iOS avisar que falta memória, o teclado solta o
  modelo e o carrega de novo na próxima tecla.

**Perfil temporário:** as alternativas que você toca e as palavras que você redigita ficam numa lista na memória do
teclado, com no máximo 64 itens, e o modelo as prefere. A lista some quando o iOS fecha o teclado. Nada do que você
digita é gravado, registrado ou enviado.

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
Os testes do modo local usam um decodificador falso numa fila controlada à mão.

Os pesos são opcionais. Se `tiny/naimer.bin` (ou `NAIMER_TINY_MODEL=/caminho/modelo.bin`) existir, os testes também
digitam com o `TinyDecoder` real:

- uma pessoa sem PC e sem rede toca em pontos aleatórios das colunas, e cada linha tem de sair em PT-BR, com acentos;
- os sinais tocados nos lugares sob K, L e P (sem o 123) voltam como pontuação: `,` `.` `'` `/` e, com ⇧, `?` `:` `"`;
- uma alternativa escolhida à mão volta para as mesmas teclas;
- com o PC travado, as teclas que ele não respondeu viram PT-BR no iPhone;
- com o modelo lento, o ⏎ sai depois de 1,5 s e a resposta atrasada não mexe na linha já enviada.

Eles também medem carga, ms por tecla e memória (anônima e mapeada) em frases públicas.

`ios/scripts/check_project.py`, que o workflow roda depois do `xcodegen generate`, confere que a extensão e os
testes compilam exatamente `tiny/*.swift` da raiz (nada de `tiny/tests` ou `tiny/tools`), que o app não compila
nada de `tiny/` e que nenhum arquivo do projeto tem caminho absoluto ou é o `naimer.bin`.
