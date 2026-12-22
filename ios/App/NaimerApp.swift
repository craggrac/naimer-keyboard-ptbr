// The app that carries the keyboard: how to switch it on, who reads the columns (PC, iPhone, or the keyboard as it
// was), the PC's address, a check that the PC answers, and a place to try it.
import SwiftUI

@main
struct NaimerApp: App {
    var body: some Scene {
        WindowGroup { ContentView() }
    }
}

final class Checker: ObservableObject {
    @Published var result = ""
    private let link = Link()
    private var done: DispatchWorkItem?

    func check(_ host: String) {
        link.stop()
        done?.cancel()
        result = "procurando o PC…"
        link.host = host
        link.onState = { [weak self] st in
            guard let self else { return }
            switch st {
            case .connecting: self.result = "procurando o PC…"
            case .ready(true): self.finish("O PC respondeu e o modelo está carregado.")
            case .ready(false):
                self.result = self.link.pcKeys26 ? "O PC respondeu, mas está com 26 teclas: 3 toques no Alt direito dele voltam a 10."
                    : "O PC respondeu; o modelo ainda está carregando."
            case .stalled: self.result = "O PC conectou mas não responde."
            case let .failed(why): self.finish("Não achei o PC (\(why)). Tailscale ligado nos dois? naimer-keyboard rodando?")
            }
        }
        link.start()
        let w = DispatchWorkItem { [weak self] in self?.finish(self?.result ?? "") }
        done = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: w)
    }

    private func finish(_ text: String) {
        result = text
        done?.cancel()
        link.stop()
    }
}

/// Whether this build's keyboard extension carries `file`: the decoder's weights (naimer.bin), the counts of the person's
/// own words (personal.bin).
private func keyboardHas(_ file: String) -> Bool {
    guard let plugins = Bundle.main.builtInPlugInsURL else { return false }
    return FileManager.default.fileExists(atPath: plugins.appendingPathComponent("NaimerKeys.appex/" + file).path)
}

struct ContentView: View {
    @State private var host = Shared.host
    @State private var mode = KeyboardMode.saved
    @State private var sample = ""
    @StateObject private var checker = Checker()
    private let localModel = keyboardHas("naimer.bin")
    private let vocabulary = keyboardHas("personal.bin")

    var body: some View {
        NavigationStack {
            Form {
                Section("Ligar o teclado") {
                    Text("1. Ajustes › Geral › Teclado › Teclados › Adicionar Novo Teclado › Naimer.")
                    Text("2. Para usar o PC, toque em Naimer e ligue Permitir Acesso Total: é por ele que as teclas vão ao PC. O modo Só no iPhone não precisa dele.")
                    Text("3. Para usar o PC, deixe o Tailscale ligado no iPhone e o naimer-keyboard rodando no PC.")
                }
                Section("Quem escolhe as palavras") {
                    Picker("Modo", selection: $mode) {
                        ForEach(KeyboardMode.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .onChange(of: mode) { Shared.defaults.set($0.rawValue, forKey: KeyboardMode.key) }
                    Text(localModel ? "Este build traz o modelo local (naimer.bin): o iPhone decide as palavras sozinho, sem rede."
                                    : "Este build não traz o modelo local: sem o PC, cada tecla escreve a letra tocada, como antes.")
                        .foregroundStyle(.secondary)
                    if vocabulary {
                        Text("Este build traz o seu vocabulário: quantas vezes você usa cada palavra e sequência curta, contadas no seu PC nos prompts que você digitou. Não tem frases e não sai do iPhone. Não passe este app a ninguém.")
                            .foregroundStyle(.secondary)
                    }
                    Text("Automático: o PC decide quando responde; sem ele (sem Acesso Total, sem Tailscale, PC desligado), o iPhone decide. Só no iPhone: nunca chama o PC; funciona sem Acesso Total e sem rede. Anterior: o teclado de antes, o PC ou a letra tocada.")
                    Text("No iPhone, cada toque mostra a letra tocada e, em seguida, o modelo reescreve a frase em andamento. Palavras mais antigas, as que você corrige e o que está antes do cursor não mudam mais. O ⏎ espera a última palavra ser decidida.")
                    Text("Alternativas que você toca e palavras que você redigita ficam numa lista na memória do teclado, só enquanto ele está aberto, para o modelo preferi-las. As teclas das palavras corrigidas também, para oferecer outra opção e não repetir uma troca desfeita. Nada do que você digita é gravado, e as teclas só saem do iPhone para o seu PC, quando ele decide.")
                    Text("Sem Acesso Total, o iOS pode não deixar o teclado ler esta escolha: ele usa Automático.")
                        .foregroundStyle(.secondary)
                }
                Section("PC") {
                    TextField("endereço do PC no Tailscale", text: $host)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Salvar e testar") {
                        let h = host.trimmingCharacters(in: .whitespacesAndNewlines)
                        Shared.defaults.set(h, forKey: "host")
                        checker.check(h)
                    }
                    if !checker.result.isEmpty { Text(checker.result).foregroundStyle(.secondary) }
                }
                Section("Como usar") {
                    Text("O teclado tem dez teclas altas, uma por coluna lógica do PC: QAZ, WSX, EDC, RFV, TGB, YHN, UJM, IK, OL e P. Cada tecla mostra em grande a letra da fileira do meio (A S D F G H J K L, e o P na mesma linha) e em pequeno as letras de cima e de baixo (E sobre o D, C embaixo). IK, OL e P vão até a segunda fileira; embaixo delas fica a tecla ABC. Digite sem acento: o PC (ou o modelo do iPhone) escolhe a palavra e os acentos.")
                    Text("As colunas só escrevem letras: vírgula, ponto, ? e os outros sinais nunca saem delas, só do 123, exatamente onde você tocou.")
                    Text("Tocar em qualquer altura de uma coluna (entre as letras ou nos espaços em volta) acende a coluna inteira e vale o mesmo toque: Q, A e Z valem o mesmo, e viação e viadão usam as mesmas teclas. Sem o PC e sem o modelo local, as letras viram teclas separadas nos mesmos lugares e cada uma escreve a própria letra.")
                    Text("Acima das colunas fica a fileira de números, de 1 a 0: cada número sai exatamente como está, nunca vira letra. Enquanto você digita uma palavra, ou quando seleciona uma, as opções dela aparecem no lugar dos números, que continuam no 123. Com o iPhone deitado, ou quando as letras viram teclas separadas, os números ficam só no 123.")
                    Text("Digitando uma palavra, aparecem até 3 opções: a primeira é a que já está no campo; as outras usam as mesmas teclas (vê e vc) ou estão a um toque errado de distância. Tocar numa delas troca só a palavra atual, põe um espaço, e a palavra não muda mais; as anteriores ainda podem mudar com a frase. Esse espaço some se você digitar . , ? ! : ; ou ) logo depois. Vale a opção que estava lá quando o toque começou.")
                    Text("ABC abre o teclado normal do iPhone: 26 letras, cada uma escreve ela mesma, sem PC e sem modelo. Segure uma letra para os acentos (á ã â, é ê, ç…). Ele continua aberto entre palavras e em outros campos, até você tocar em 10 colunas.")
                    Text("Selecione uma palavra em qualquer app, mesmo antiga no texto: aparecem alternativas reais em PT-BR para aquela seleção (por exemplo viação ↔ viadão), inclusive palavras a um toque errado de distância. Tocar numa alternativa substitui só a seleção. Se faltar uma opção, toque em Redigitar (ou em ABC): abre o teclado normal com a palavra ainda selecionada, nada é apagado antes, e a primeira letra troca só a palavra, sem mexer na pontuação em volta.")
                    Text("Na fileira de baixo: ⇧ esquerdo, 123, espaço, ⇧ direito, apagar e ⏎. ⇧ esquerdo e depois ⇧ direito: troca a última palavra. Direito e depois esquerdo: a linha inteira. Segure os dois ⇧ e digite as teclas de uma palavra de antes: ela é corrigida.")
                    Text("Segure uma tecla: sai a letra dela. Um ⇧ sozinho: a próxima letra sai maiúscula. 123 abre os números e a pontuação, e #+= ali abre os outros símbolos ([ ] { } # % * + = € …); ABC volta ao teclado em que você estava, colunas ou normal. 🌐 troca de teclado.")
                }
                Section("Correção de toques errados") {
                    Text("Se o dedo cai na coluna do lado, pula uma tecla, repete uma ou troca duas de lugar, o teclado corrige a palavra quando você a termina: com espaço, com , ! ? ; ) \" … ou com ⏎ (antes de o ⏎ entrar). Depois de ponto ou dois-pontos ele espera o espaço ou o ⏎, porque pode ser um endereço.")
                    Text("Para desfazer, toque em apagar logo depois da troca: volta a palavra como foi digitada, com o espaço ou o sinal. O apagar seguinte apaga normalmente, e essas teclas não são mais corrigidas enquanto o iOS mantiver o teclado aberto. Se você apagar antes de a troca aparecer, o espaço, o sinal ou o ⏎ é cancelado e a palavra fica como foi digitada.")
                    Text("Ele só troca quando uma palavra comum é muito mais provável que o que você digitou. Na dúvida, não mexe: selecione a palavra e escolha. Se trocou pela palavra errada e você já seguiu digitando, selecione-a também: as outras opções daquelas teclas vêm primeiro. A correção não toca em risadas (kkkk), letras esticadas (nãoo), nomes com maiúscula no meio da frase, endereços, números nem palavras que você escolheu ou redigitou. Gírias, outras palavras comuns e palavras de até três teclas só mudam por um toque na beirada da coluna.")
                    Text("Quando o iPhone decide, conta também onde o dedo caiu de um lado a outro da coluna: perto da borda, a coluna vizinha pode ter sido a certa; no meio, quase nunca. As opções durante a digitação contam com isso sempre. A altura do toque não conta. Essa posição não é gravada nem enviada ao PC.")
                    Text("Algumas gírias usam as mesmas teclas de outra palavra: vc, vê e fé, por exemplo. Aí o toque não diz qual você quis, e pode sair a outra. Selecione a palavra e toque na gíria, ou use Redigitar: o que você escolhe fica exatamente assim.")
                    Text("Vale com o PC (Automático e Anterior) e com o modelo no iPhone (Automático e Só no iPhone). Não vale no teclado ABC nem quando cada tecla escreve a própria letra, sem PC e sem modelo.")
                    Text("Enviar pelo botão do app, sem espaço nem ⏎, não corrige a última palavra.")
                        .foregroundStyle(.secondary)
                }
                Section("Teste aqui") {
                    TextEditor(text: $sample).frame(minHeight: 140)
                }
            }
            .navigationTitle("Naimer")
        }
    }
}
