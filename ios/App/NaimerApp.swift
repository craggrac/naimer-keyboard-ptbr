// The app that carries the keyboard: how to switch it on, the PC's address, a check that the PC answers, and a place
// to try it.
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

struct ContentView: View {
    @State private var host = Shared.host
    @State private var sample = ""
    @StateObject private var checker = Checker()

    var body: some View {
        NavigationStack {
            Form {
                Section("Ligar o teclado") {
                    Text("1. Ajustes › Geral › Teclado › Teclados › Adicionar Novo Teclado › Naimer.")
                    Text("2. Toque em Naimer e ligue Permitir Acesso Total: é por ele que as teclas vão ao PC. Sem ele, o teclado continua escrevendo literalmente e mostrando alternativas locais.")
                    Text("3. Deixe o Tailscale ligado no iPhone e o naimer-keyboard rodando no PC.")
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
                    Text("O teclado tem dez teclas altas, uma por coluna lógica do PC: QAZ, WSX, EDC, RFV, TGB, YHN, UJM, IK, OL e P, com as letras nos lugares das três fileiras QWERTY. Digite sem acento: o PC escolhe a palavra e os acentos.")
                    Text("Com o PC ligado, tocar em qualquer altura de uma coluna (entre as letras ou na parte vazia de IK, OL e P) acende a coluna inteira e manda o mesmo toque: Q, A e Z valem o mesmo, e viação e viadão usam as mesmas teclas. Sem o PC, ou ao redigitar, as letras viram teclas separadas nos mesmos lugares e cada uma escreve a própria letra.")
                    Text("Selecione uma palavra em qualquer app, mesmo antiga no texto: aparecem alternativas reais em PT-BR para aquela seleção (por exemplo viação ↔ viadão). Tocar numa alternativa substitui só a seleção. Toque em Redigitar para digitar as letras exatas quando faltar uma opção: a primeira letra substitui a seleção, e espaço, ⏎ ou Concluir terminam.")
                    Text("Na fileira de baixo: ⇧ esquerdo, 123, espaço, ⇧ direito, apagar e ⏎. ⇧ esquerdo e depois ⇧ direito: troca a última palavra. Direito e depois esquerdo: a linha inteira. Segure os dois ⇧ e digite as teclas de uma palavra de antes: ela é corrigida.")
                    Text("Segure uma tecla: sai a letra dela. Um ⇧ sozinho: a próxima letra sai maiúscula. 123 abre números, símbolos e letras acentuadas; 🌐 troca de teclado.")
                }
                Section("Teste aqui") {
                    TextEditor(text: $sample).frame(minHeight: 140)
                }
            }
            .navigationTitle("Naimer")
        }
    }
}
