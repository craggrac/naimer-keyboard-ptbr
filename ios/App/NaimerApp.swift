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
                    Text("2. Toque em Naimer e ligue Permitir Acesso Total: é por ele que as teclas vão ao PC.")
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
                    Text("Cada tecla vale pela coluna inteira dela, como no PC. Digite sem acento: ele coloca.")
                    Text("⇧ esquerdo e depois ⇧ direito: troca a última palavra. Direito e depois esquerdo: a linha inteira.")
                    Text("Segure os dois ⇧ e digite as teclas de uma palavra de antes: ela é corrigida.")
                    Text("Segure uma tecla: sai a letra dela. Um ⇧ sozinho: a próxima letra sai maiúscula.")
                    Text("Sem o PC o teclado não escreve: troque de teclado pelo 🌐.")
                }
                Section("Teste aqui") {
                    TextEditor(text: $sample).frame(minHeight: 140)
                }
            }
            .navigationTitle("Naimer")
        }
    }
}
