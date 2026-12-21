# Naimer Keyboard em português (Linux)

Fork do [Naimer Keyboard](https://github.com/jackn11/naimer-keyboard) que escreve **português do Brasil** e roda no
**Linux**. Você digita só com as dez teclas da fileira do meio, e um modelo pequeno rodando no processador do seu PC
descobre as palavras, **com os acentos**: você nunca digita acento, ele põe sozinho.

```
gl hl lhkgjs dhdgl dj dda jkhjgls
↓
tô no ônibus chego em dez minutos
```

## O que mudou em relação ao original

- **Português.** Cada tecla também vale pelas letras acentuadas da sua coluna (`a` vale por q a z á à â ã, `d` por e
  d c é ê ç, e assim por diante). O modelo pequeno (`tiny/`, 30 MB, o mesmo do iPhone) escolhe a palavra com as suas
  próprias frases e um trigrama de legendas e tweets em português do Brasil.
- **Sem o Llama.** O modelo de linguagem do original (Llama 3.2 1B, placa de vídeo) não é mais baixado nem carregado.
  Quem já o tem instalado pode escolhê-lo com `naimer-keyboard motor llama`; é a única forma de escrever em inglês.
- **Modo casual e modo formal.** O casual escreve como numa conversa (vc, pq, tá, né, kkkk); o formal escreve texto
  cuidado e trata abreviação de chat como erro. O padrão é o casual.
- **Linux.** A lógica de digitação é a do próprio app de Mac (`app/Sources/Core`, compilada para Linux como
  `naimer-core`): o que cada tecla faz, quando a leitura aparece e muda, os dois Shifts, segurar uma tecla. Em volta
  dela, um serviço lê o teclado (evdev), escreve por um teclado virtual do Wayland (por isso sai acento em qualquer
  layout) e roda o modelo pequeno no processador, sem placa de vídeo.
- **Mais leve e rápido.** Traz as otimizações do fork do [sdraeger](https://github.com/sdraeger/naimer-keyboard)
  (atenção rápida, projeções juntas, menos memória de vídeo, sem espera ocupada no servidor).

## Precisão

O modelo pequeno, nos seus prompts digitados ([tiny/README.md](tiny/README.md)): 96,3% das palavras e 65% das linhas
inteiras certas nas 60 linhas de teste com as suas frases, 91,5% / 40% sem elas; 12 ms por tecla em média num i5-10400F.
O Llama acertou 97,3% / 73,3% nas mesmas linhas.

O resto desta seção é do Llama (legado), medido com `tools/eval_decoder.py`, digitando tecla por tecla numa GTX 1660:

| Conjunto | Modo | Palavras certas |
|---|---|---|
| 171 mensagens casuais (`tools/ptbr/casual-test.txt`), uma tecla a cada 150 ms | casual | 98,4% |
| 120 tweets reais (`tools/ptbr/tweets-test.txt`, com os erros de digitação de quem escreveu) | casual | 93% |
| 30 frases formais (`tools/ptbr/formal-test.txt`) | formal | 99,5% |

Cada tecla leva em média 42 ms para ser lida, e o modelo ocupa uns 2,8 GB de memória de vídeo.

Sem o texto de exemplo do modo casual no começo, o mesmo modelo acertava 78% das mensagens: é ele que diz ao modelo
que aquilo é uma conversa em português.

No seu próprio jeito de escrever: `tools/user_bench.py` separa 60 dos seus prompts digitados (que ficam fora de tudo
que o teclado lê) e `tools/bench.py` compara as variantes neles, a 150 ms por tecla:

| Variante | Palavras certas | Linhas inteiras certas | Tempo médio por tecla |
|---|---|---|---|
| Sem os seus prompts | 92,6% | 48% | 68 ms |
| Seus prompts na memória de palavras (todos os apps) | 96,9% | 72% | 70 ms |
| E o perfil do T3 Code, contexto "pouco" | 97,0% | 70% | 60 ms |
| Perfil do T3 Code, contexto "muito", sem a memória | 96,4% | 68% | 147 ms |

Com o original 1.0.12 por baixo (a linha inteira aberta, 26 teclas, uma mão só), nas mesmas 60 frases, medindo o tempo
que cada tecla espera pela resposta:

| | Perfil do T3 Code: palavras / linhas | Tempo médio / 5% mais lentas | App sem perfil: palavras / linhas |
|---|---|---|---|
| Este fork sobre o 1.0.9 | 97,0% / 70,0% | 141 / 323 ms | 96,9% / 71,7% |
| Sobre o 1.0.12, como o original vem | 96,1% / 65,0% | 163 / 625 ms | — |
| Sobre o 1.0.12, como fica instalado | 97,3% / 73,3% | 96 / 241 ms | 96,7% / 70,0% |

O 1.0.11 desligou a memória de palavras e a lista de palavras; em português elas continuam ajudando (sem elas, num app
sem perfil, 91,1% contra 95,6% em 12 frases), então ficam ligadas (`decoder/lang/pt/settings.env`). A releitura das
palavras de trás enquanto você para (`HOMEROW_SENT_BACK`) fica desligada: numa GTX 1660 ela fazia uma tecla esperar até
um segundo e não mudou nenhuma das 60 linhas. Num app sem perfil a primeira palavra de duas linhas sai trocada ("roda"
vira "foda") onde o 1.0.9 acertava; a causa ainda está sendo procurada.

Outros modelos, numa triagem de 12 dessas frases sem pausa entre as teclas: Qwen3 0.6B e Qwen2.5 1.5B acertaram menos
que o Llama 3.2 1B; o Qwen3 1.7B acertou um pouco mais (96,5% contra 95,6%), mas levou 45% mais tempo por tecla e, na
rodada completa, não coube na memória de vídeo de 6 GB junto com a área de trabalho. O modelo continua o Llama 3.2 1B.

## Instalar

Precisa de Linux com Wayland (testado no Hyprland), seu usuário no grupo `input`, `uv`, `curl`, systemd e o arquivo do
modelo pequeno, `naimer.bin` (fora do git: `tiny/py/export.py` gera). Não precisa de placa de vídeo.

```
git clone https://github.com/craggrac/naimer-keyboard-ptbr.git
cd naimer-keyboard-ptbr
linux/install.sh --modelo CAMINHO/naimer.bin
```

O instalador compila o núcleo de digitação e o leitor do modelo pequeno (baixa o Swift, uns 900 MB, se não houver) e
não baixa o Llama. Sem modelo, as teclas saem como digitadas até `naimer-keyboard motor modelo ARQUIVO`. Uma instalação
antiga com o Llama continua com ele guardado; como atualizar e voltar está em [linux/README.md](linux/README.md).
`linux/install.sh --llama` ainda instala o Llama, como antes.

Se o modelo não carregar, ou o leitor cair e não voltar, o teclado fica desligado e as teclas saem como digitadas:
nenhuma tecla se perde, e nada é carregado no lugar dele.

## Usar

- **Toque duas vezes no Alt da direita** para ligar ou desligar. Desligado, o teclado funciona normal.
- **26 teclas:** toque **três vezes** no Alt da direita para digitar com cada letra na sua própria tecla, como num
  teclado comum: ele só põe os acentos da mesma letra ("nao" vira "não"); erros de digitação ficam como você digitou.
  Mais três toques voltam às dez teclas. A troca leva um segundo; a escolha fica guardada.
- **Uma mão só por um tempo:** com as dez teclas, toque três vezes rápido num Shift para digitar só com aquela mão (cada
  tecla vale também pela do lado espelhado do teclado) até apertar uma tecla da outra metade. Com a mão esquerda, o Tab
  é o Enter, a tecla à esquerda do 1 é o Tab, e dois toques no Alt da esquerda desligam o teclado. Essa leitura não põe
  acentos, e acerta menos que as dez teclas: o modelo pequeno lê cada tecla de uma mão só pelas listas de palavras.
- **Uma mão sozinha, sem os toques:** como no app do Mac (1.0.16), o teclado também percebe sozinho quando as teclas
  vêm só de uma metade e passa a ler aquela mão, como acima. Só com as dez teclas, e nunca nas teclas do iPhone. Para
  desligar, ponha `"autoHand": false` no `apps.json` da pasta `support`; vale a partir da próxima vez que ligar o
  teclado. Ele guarda só quatro contagens das suas sequências numa metade (números, nada do texto), em
  `support/hand-odds`.
- Digite cada letra com a tecla da fileira do meio que fica na coluna dela:

  | Tecla | a | s | d | f | g | h | j | k | l | ; |
  |---|---|---|---|---|---|---|---|---|---|---|
  | Letras | q a z á à â ã | w s x | e d c é ê ç | r f v | t g b | y h n | u j m ú ü | i k , í | o l . ó ô õ | p ; / ' |

- **Palavra errada?** Aperte os dois Shifts juntos e solte: Shift esquerdo primeiro troca a última palavra, Shift direito
  primeiro troca a linha inteira. Repita para a próxima opção.
- **Uma palavra lá atrás?** Segure os dois Shifts e digite as teclas dela de novo: ao soltar, ela troca para a próxima
  leitura.
- **Senha no terminal** (`sudo`, `ssh`): enquanto o terminal pede a senha, as teclas passam sem mudança.
- Para uma letra exata, aperte a tecla dela (`e` dá sempre e) ou segure a tecla da fileira do meio um instante.
- Com as dez teclas (sem uma mão só), os sinais `,` `.` `/` `'` digitados com a própria tecla (com Shift, `<` `>` `?`
  `"`) saem sempre como digitados. O `;` é a tecla da coluna do p: segure-a um instante para `;` (com Shift, no começo
  da palavra, `:`), ou use as 26 teclas, em que `;` e `:` saem direto.
- Enter mantém o que está na tela. Cada linha terminada com Enter fica no seu PC e ensina o teclado a escrever como
  você.
- Depois de um atalho (Ctrl+A, colar, desfazer), das setas, de Home/End ou de um clique, ele lê de novo o texto em
  volta do cursor (onde o app deixa ler) e continua do que está de fato no campo.

## Um contexto para cada app

`naimer-keyboard config` abre as configurações no navegador. Para cada app dá para ligar um perfil próprio: modo
casual ou formal, quanto texto ele lê antes da sua linha (pouco, o padrão e o mais rápido; normal; muito) e de onde
vem esse texto:

- **Seus prompts dos agentes de código** (T3 Code, Claude Code, Codex, omp, opencode). O botão *Importar e corrigir*
  manda cada prompt uma vez ao DeepSeek (pela assinatura Go do opencode, com a chave que o opencode já guarda), que
  separa os que você digitou dos ditados por voz e dos gerados por ferramenta, e conserta só os erros de digitação:
  abreviações, gírias e minúsculas ficam. Só os digitados entram. Dá para ver cada um, editar ou deixar de fora.
- **O que você digitar naquele app** com o teclado.

Os seus prompts digitados também entram na memória de palavras de todos os apps (desligue em *seus prompts em todos os
apps*): é isso que mais ajuda, como mostra a tabela de precisão.

Cada perfil vale depois de *Aplicar*, que recarrega o modelo. Tudo fica em `~/.local/share/naimer-keyboard/support`.

**Texto da tela.** Ele lê, pela acessibilidade do Linux (AT-SPI), o texto antes e depois do cursor e o que aparece
acima do campo (a mensagem que você responde), só na memória. Nunca em campos de senha nem em gerenciadores de senha.
Apps feitos com Chromium ou Electron (navegadores, T3 Code, Claude) só mostram esse texto se abrirem com
`--force-renderer-accessibility`: a página de configurações acrescenta isso ao atalho do app e guarda o original.

## Comandos

```
naimer-keyboard on | off
naimer-keyboard modo casual | formal
naimer-keyboard lingua pt | en          (en só com o Llama instalado e escolhido)
naimer-keyboard teclas 10 | 26 | esquerda | direita
naimer-keyboard motor [pequeno | llama | modelo ARQUIVO | testar]
naimer-keyboard config
naimer-keyboard importar
naimer-keyboard status | logs | restart | uninstall
```

## De onde vêm os dados

- Contagem de palavras: [FrequencyWords](https://github.com/hermitdave/FrequencyWords) (legendas do OpenSubtitles,
  CC BY-SA 4.0) e os tweets do [ToLD-Br](https://github.com/JAugusto97/ToLD-Br) (CC BY-SA 4.0); refeitas com
  `tools/ptbr/build_data.py` e `tools/ptbr/tweets.py`.
- Dicionário: VERO, o corretor do LibreOffice (LGPL 3 / MPL 2).
- Modelo pequeno: rede própria (`research/tiny`), com o trigrama de legendas do OpenSubtitles (CC BY-SA) e tweets.
- Llama 3.2 1B (Llama 3.2 Community License), o do original, só para quem ainda o tem instalado.

O código continua sob a [PolyForm Noncommercial 1.0.0](LICENSE): uso, mudança e distribuição só para fins não
comerciais. Required Notice: Copyright Jack Naimer.
