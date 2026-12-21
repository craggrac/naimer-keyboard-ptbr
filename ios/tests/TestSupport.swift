// Fakes shared by the Linux tests (ios/tests/main.swift) and the Simulator tests of the real keyboard controller
// (ios/KeyboardTests): a hand-driven clock, a text field that behaves as UITextDocumentProxy does, and the PC's side
// of the connection.
import Foundation

/// Time moves only when a test says so; what is due runs in order.
final class ManualScheduler: Scheduler {
    private struct Task {
        let at: TimeInterval
        let order: Int
        let token: Scheduled
        let work: () -> Void
    }

    private(set) var now: TimeInterval = 1_000
    private var tasks: [Task] = []
    private var order = 0

    @discardableResult
    func after(_ seconds: TimeInterval, _ work: @escaping () -> Void) -> Scheduled {
        order += 1
        let token = Scheduled()
        tasks.append(Task(at: now + max(0, seconds), order: order, token: token, work: work))
        return token
    }

    func advance(_ seconds: TimeInterval) {
        let end = now + seconds
        while true {
            tasks.removeAll { $0.token.isCancelled }
            let due = tasks.filter { $0.at <= end }
            guard let next = due.min(by: { ($0.at, $0.order) < ($1.at, $1.order) }) else { break }
            tasks.removeAll { $0.order == next.order }
            now = max(now, next.at)
            next.work()
        }
        now = end
    }
}

/// A text field: text, a selection (empty: the cursor), a document id. Its context is what the proxy would give.
final class FakeTextHost: TextHost {
    private(set) var characters: [Character] = []
    private(set) var selection: Range<Int> = 0..<0
    var document: UUID? = UUID()
    private(set) var inserts: [String] = []

    var text: String { String(characters) }
    var cursor: Int { selection.lowerBound }

    var before: String? { String(characters[..<selection.lowerBound]) }
    var after: String? { String(characters[selection.upperBound...]) }
    var selected: String? { selection.isEmpty ? nil : String(characters[selection]) }

    func set(_ text: String, cursor: Int? = nil) {
        characters = Array(text)
        let at = min(cursor ?? characters.count, characters.count)
        selection = at..<at
    }

    /// Selects the first occurrence of `part` (characters, as the host would).
    @discardableResult
    func select(_ part: String) -> Bool {
        let wanted = Array(part)
        guard !wanted.isEmpty, wanted.count <= characters.count else { return false }
        for start in 0...(characters.count - wanted.count) where Array(characters[start..<(start + wanted.count)]) == wanted {
            selection = start..<(start + wanted.count)
            return true
        }
        return false
    }

    func placeCursor(_ at: Int) {
        let at = max(0, min(at, characters.count))
        selection = at..<at
    }

    func insert(_ text: String) {
        inserts.append(text)
        characters.replaceSubrange(selection, with: Array(text))
        let at = selection.lowerBound + text.count
        selection = at..<at
    }

    func deleteBackward() {
        if !selection.isEmpty {
            characters.removeSubrange(selection)
            selection = selection.lowerBound..<selection.lowerBound
        } else if selection.lowerBound > 0 {
            let at = selection.lowerBound - 1
            characters.remove(at: at)
            selection = at..<at
        }
    }

    /// Moves by UTF-16 units, as adjustTextPosition does, never inside a character.
    func moveCursor(by offset: Int) {
        var at = selection.lowerBound
        var left = abs(offset)
        while left > 0 {
            if offset < 0 {
                guard at > 0 else { break }
                left -= String(characters[at - 1]).utf16.count
                at -= 1
            } else {
                guard at < characters.count else { break }
                left -= String(characters[at]).utf16.count
                at += 1
            }
        }
        selection = at..<at
    }
}

/// One connection as the PC sees it: what the phone sent, and the PC's lines and failures on demand.
final class FakeTransport: LinkTransport {
    var onReady: () -> Void = {}
    var onData: (Data) -> Void = { _ in }
    var onClose: (String) -> Void = { _ in }
    private(set) var started = false
    private(set) var cancelled = false
    private(set) var sent: [[String: Any]] = []

    func start() { started = true }

    func send(_ data: Data) {
        for line in data.split(separator: 10) {
            if let message = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] {
                sent.append(message)
            }
        }
    }

    func cancel() { cancelled = true }

    // ---- the PC

    func open() { onReady() }

    func receive(_ message: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: message) else { return }
        data.append(10)
        onData(data)
    }

    func receiveRaw(_ text: String) { onData(Data(text.utf8)) }

    func drop(_ why: String = "a conexão caiu") { onClose(why) }

    /// The messages of type `t` the phone sent.
    func sent(_ t: String) -> [[String: Any]] { sent.filter { $0["t"] as? String == t } }

    func clearSent() { sent.removeAll() }
}

/// The PC end of the Link: every new connection is a new FakeTransport.
final class FakePC {
    private(set) var connections: [FakeTransport] = []
    var current: FakeTransport? { connections.last }

    func makeTransport(host: String, port: UInt16) -> LinkTransport {
        let transport = FakeTransport()
        connections.append(transport)
        return transport
    }

    /// Opens the current connection and answers hello as naimer_linux.py does: the greeting first, then the news.
    func connect(ready: Bool = true, keys: Int = 10) {
        guard let current else { return }
        current.open()
        current.receive(["ready": ready])
        current.receive(["ready": ready && keys == 10, "keys": keys])
    }

    /// The keys the phone sent on the current connection.
    var keys: [[String: Any]] { current?.sent("key") ?? [] }

    func answer(_ key: [String: Any], way: String, d: Int = 0, text: String = "", then: Bool = false) {
        guard let id = JSONValue.int(key["id"]) else { return }
        current?.receive(["id": id, "way": way, "d": d, "text": text, "then": then])
    }
}
