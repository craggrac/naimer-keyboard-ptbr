// The connection to naimer-keyboard on the PC (linux/phone.py): one JSON object a line both ways, over Tailscale.
import Foundation
import Network

enum Shared {
    static let port: UInt16 = 47811
    // SideStore (as AltStore) renames the app group to one of your own and lists it under ALTAppGroups
    static var group: String {
        (Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String])?.first ?? "group.io.github.craggrac.naimer"
    }
    static var defaults: UserDefaults { UserDefaults(suiteName: group) ?? .standard }
    // the PC's address: the one saved in the app, else the one the build was made with
    static var host: String {
        let saved = defaults.string(forKey: "host")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !saved.isEmpty { return saved }
        return (Bundle.main.object(forInfoDictionaryKey: "NaimerHost") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

final class Link {
    enum State: Equatable {
        case connecting
        case ready(Bool)
        case failed(String)
    }

    var host = ""
    var onMessage: ([String: Any]) -> Void = { _ in }
    var onState: (State) -> Void = { _ in }
    private(set) var connected = false
    private(set) var modelReady = false
    // the PC types with all 26 keys (three taps of its right Alt key): the phone's ten keys wait until it is back to ten
    private(set) var pcKeys26 = false
    private var conn: NWConnection?
    private var buffer = Data()
    private var ping: Timer?
    private var retry: DispatchWorkItem?
    private var wanted = false

    func start() {
        wanted = true
        connect()
    }

    func stop() {
        wanted = false
        retry?.cancel()
        retry = nil
        close()
    }

    private func close() {
        ping?.invalidate()
        ping = nil
        conn?.cancel()
        conn = nil
        connected = false
        modelReady = false
        pcKeys26 = false
        buffer = Data()
    }

    private func connect() {
        guard wanted, conn == nil else { return }
        guard !host.isEmpty, let port = NWEndpoint.Port(rawValue: Shared.port) else {
            onState(.failed("sem o endereço do PC (abra o app Naimer)"))
            return
        }
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 5
        let c = NWConnection(host: NWEndpoint.Host(host), port: port, using: NWParameters(tls: nil, tcp: tcp))
        conn = c
        onState(.connecting)
        c.stateUpdateHandler = { [weak self, weak c] st in
            guard let self, let c, c === self.conn else { return }
            switch st {
            case .ready:
                self.connected = true
                self.send(["t": "hello"])
                self.receive(c)
                self.ping = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                    self?.send(["t": "ping", "id": 0])
                }
            case let .failed(e):
                self.lost("\(e)")
            case let .waiting(e):
                self.lost("\(e)")
            default:
                break
            }
        }
        c.start(queue: .main)
    }

    private func lost(_ why: String) {
        close()
        onState(.failed(why))
        guard wanted else { return }
        let w = DispatchWorkItem { [weak self] in
            self?.retry = nil
            self?.connect()
        }
        retry = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: w)
    }

    func send(_ obj: [String: Any]) {
        guard connected, let c = conn, var d = try? JSONSerialization.data(withJSONObject: obj) else { return }
        d.append(10)
        c.send(content: d, completion: .contentProcessed { _ in })
    }

    private func receive(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self, weak c] data, _, done, err in
            guard let self, let c, c === self.conn else { return }
            if let data {
                self.buffer.append(data)
                self.split()
            }
            if done || err != nil {
                self.lost(err.map { "\($0)" } ?? "o PC fechou a conexão")
                return
            }
            self.receive(c)
        }
    }

    private func split() {
        while let i = buffer.firstIndex(of: 10) {
            let line = Data(buffer[buffer.startIndex..<i])
            buffer.removeSubrange(buffer.startIndex...i)
            guard let m = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
            if let r = m["ready"] as? Bool {
                modelReady = r
                pcKeys26 = (m["keys"] as? NSNumber)?.intValue == 26
                onState(.ready(r))
            }
            onMessage(m)
        }
    }
}
