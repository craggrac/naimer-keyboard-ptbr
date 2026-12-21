// The connection to naimer-keyboard on the PC (linux/phone.py, linux/naimer_linux.py): one JSON object a line both
// ways, over Tailscale. The PC greets a new connection with {"ready":B} before it has read the phone's hello; only its
// answer to hello (and its later news) carries "keys", and only that says whether its ten keys are on: a greeting
// alone never makes the phone send keys that the PC would then let through untouched. A PC that stops answering is
// "stalled" (the keyboard types by itself meanwhile) and, silent for long, dropped and dialled again.
import Foundation
#if canImport(Network) && canImport(UIKit)
import Network
#endif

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

/// Values read from the PC's JSON, the same on the phone (NSNumber) and in the Linux tests.
enum JSONValue {
    static func int(_ value: Any?) -> Int? {
        if let n = value as? Int { return n }
        if let n = value as? NSNumber { return n.intValue }
        return nil
    }

    static func bool(_ value: Any?) -> Bool? {
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.boolValue }
        return nil
    }
}

/// One connection's bytes: an NWConnection on the phone, a fake or a pipe in the tests.
protocol LinkTransport: AnyObject {
    var onReady: () -> Void { get set }
    var onData: (Data) -> Void { get set }
    var onClose: (String) -> Void { get set }
    func start()
    func send(_ data: Data)
    func cancel()
}

final class Link {
    enum State: Equatable {
        case connecting
        /// Connected; whether the PC types for the phone's ten keys now (model loaded, PC on ten keys).
        case ready(Bool)
        /// Connected, but a key went unanswered: until the PC is heard again the phone types by itself.
        case stalled
        case failed(String)
    }

    static let pingEvery: TimeInterval = 4
    static let silenceLimit: TimeInterval = 10
    static let probeWait: TimeInterval = 2.5
    static let retryAfter: TimeInterval = 2

    var host = ""
    var onMessage: ([String: Any]) -> Void = { _ in }
    var onState: (State) -> Void = { _ in }
    private(set) var connected = false
    private(set) var modelReady = false
    // the PC types with all 26 keys (three taps of its right Alt key): the phone's ten keys wait until it is back to ten
    private(set) var pcKeys26 = false
    private(set) var stalled = false
    /// Counts connections: what the PC was told on an earlier one (keys held down, ids) means nothing on this one.
    private(set) var generation = 0
    /// Keys go to the PC only now.
    var isReady: Bool { connected && modelReady && !stalled }

    private let scheduler: Scheduler
    private let makeTransport: (String, UInt16) -> LinkTransport
    private var transport: LinkTransport?
    private var buffer = Data()
    private var lastHeard: TimeInterval = 0
    private var ping: Scheduled?
    private var probeCheck: Scheduled?
    private var retry: Scheduled?
    private var wanted = false

    init(scheduler: Scheduler, makeTransport: @escaping (String, UInt16) -> LinkTransport) {
        self.scheduler = scheduler
        self.makeTransport = makeTransport
    }

    #if canImport(Network) && canImport(UIKit)
    convenience init() {
        self.init(scheduler: MainScheduler.shared) { host, port in NetworkTransport(host: host, port: port) }
    }
    #endif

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

    func send(_ obj: [String: Any]) {
        guard connected, let transport, var data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        data.append(10)
        transport.send(data)
    }

    /// A key went unanswered: the phone types by itself until the PC is heard again, and drops the PC if it stays silent.
    func probe() {
        guard connected, !stalled else { return }
        stalled = true
        onState(.stalled)
        send(["t": "ping", "id": 0])
        probeCheck?.cancel()
        probeCheck = scheduler.after(Self.probeWait) { [weak self] in
            guard let self, self.stalled else { return }
            self.lost("o PC parou de responder")
        }
    }

    private func close() {
        ping?.cancel()
        ping = nil
        probeCheck?.cancel()
        probeCheck = nil
        if let old = transport {
            transport = nil
            old.onReady = {}
            old.onData = { _ in }
            old.onClose = { _ in }
            old.cancel()
        }
        connected = false
        modelReady = false
        pcKeys26 = false
        stalled = false
        buffer = Data()
    }

    private func connect() {
        guard wanted, transport == nil else { return }
        guard !host.isEmpty else {
            onState(.failed("sem o endereço do PC (abra o app Naimer)"))
            return
        }
        let t = makeTransport(host, Shared.port)
        transport = t
        t.onReady = { [weak self, weak t] in
            guard let self, let t, t === self.transport else { return }
            self.opened()
        }
        t.onData = { [weak self, weak t] data in
            guard let self, let t, t === self.transport else { return }
            self.received(data)
        }
        t.onClose = { [weak self, weak t] why in
            guard let self, let t, t === self.transport else { return }
            self.lost(why)
        }
        onState(.connecting)
        t.start()
    }

    private func opened() {
        guard !connected else { return }
        connected = true
        generation += 1
        lastHeard = scheduler.now
        send(["t": "hello"])
        schedulePing()
    }

    private func schedulePing() {
        ping = scheduler.after(Self.pingEvery) { [weak self] in
            guard let self, self.connected else { return }
            if self.scheduler.now - self.lastHeard > Self.silenceLimit {
                self.lost("o PC parou de responder")
                return
            }
            self.send(["t": "ping", "id": 0])
            self.schedulePing()
        }
    }

    private func lost(_ why: String) {
        close()
        onState(.failed(why))
        guard wanted else { return }
        retry?.cancel()
        retry = scheduler.after(Self.retryAfter) { [weak self] in
            self?.retry = nil
            self?.connect()
        }
    }

    private func received(_ data: Data) {
        lastHeard = scheduler.now
        buffer.append(data)
        if stalled {
            stalled = false
            probeCheck?.cancel()
            probeCheck = nil
            onState(.ready(modelReady))
        }
        let current = transport
        while let newline = buffer.firstIndex(of: 10) {
            let line = Data(buffer[buffer.startIndex..<newline])
            buffer.removeSubrange(buffer.startIndex...newline)
            guard let message = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { continue }
            if let ready = JSONValue.bool(message["ready"]) {
                if let keys = JSONValue.int(message["keys"]) {
                    pcKeys26 = keys == 26
                    modelReady = ready
                    onState(.ready(ready))
                } else if !ready {
                    modelReady = false
                    onState(.ready(false))
                }
            }
            // a handler may have closed this connection (or opened the next one): its remaining lines are gone
            guard transport === current, transport != nil else { return }
            onMessage(message)
            guard transport === current, transport != nil else { return }
        }
    }
}

#if canImport(Network) && canImport(UIKit)
/// TCP to the PC over Tailscale, on the main queue.
final class NetworkTransport: LinkTransport {
    var onReady: () -> Void = {}
    var onData: (Data) -> Void = { _ in }
    var onClose: (String) -> Void = { _ in }
    private let connection: NWConnection
    private var open = false
    private var closed = false

    init(host: String, port: UInt16) {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 5
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 10
        connection = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port) ?? .any,
                                  using: NWParameters(tls: nil, tcp: tcp))
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, !self.closed else { return }
            switch state {
            case .ready:
                guard !self.open else { return }
                self.open = true
                self.onReady()
                self.receive()
            case let .failed(error):
                self.finish("\(error)")
            case let .waiting(error):
                self.finish("\(error)")
            default:
                break
            }
        }
        // the network went away under an open connection (Wi-Fi to cellular, Tailscale off): type here at once
        connection.viabilityUpdateHandler = { [weak self] viable in
            guard let self, self.open, !viable else { return }
            self.finish("a rede caiu")
        }
        connection.start(queue: .main)
    }

    func send(_ data: Data) {
        guard !closed else { return }
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            guard let self, let error else { return }
            self.finish("\(error)")
        })
    }

    func cancel() {
        guard !closed else { return }
        closed = true
        connection.cancel()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, done, error in
            guard let self, !self.closed else { return }
            if let data, !data.isEmpty { self.onData(data) }
            guard !self.closed else { return }
            if done || error != nil {
                self.finish(error.map { "\($0)" } ?? "o PC fechou a conexão")
                return
            }
            self.receive()
        }
    }

    private func finish(_ why: String) {
        guard !closed else { return }
        closed = true
        connection.cancel()
        onClose(why)
    }
}
#endif
