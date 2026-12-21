// The commonest words for each run of keys, from the language's public word list (decoder/lang/pt/words-MODE.tsv:
// word, how often, place), for the other readings of a word (both Shift keys, or retyping it). Read on a thread of its
// own after the model loads: until then a word has only the readings of your own lines.
import Foundation

final class NKLexicon {
    static let perCode = 8
    // rarer words are left out: a third of the list, and its memory, holds the words that come as other readings
    static let minCount = 20
    private var byCode: [String: [String]] = [:]
    private var ready = false
    private let lock = NSLock()

    init() {}

    /// reads the list on a thread of its own
    func load(_ url: URL) {
        let t = Thread { [weak self] in
            let m = Self.read(url)
            guard let self else { return }
            self.lock.lock()
            self.byCode = m
            self.ready = true
            self.lock.unlock()
        }
        t.qualityOfService = .utility
        t.start()
    }

    /// reads the list now (tests)
    func loadNow(_ url: URL) {
        let m = Self.read(url)
        lock.lock()
        byCode = m
        ready = true
        lock.unlock()
    }

    var isReady: Bool { lock.lock(); defer { lock.unlock() }; return ready }

    static func read(_ url: URL) -> [String: [String]] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        var by: [String: [(String, Int)]] = [:]
        for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            guard line.first != 0x23 else { continue }
            let f = line.split(separator: 0x09, maxSplits: 2, omittingEmptySubsequences: false)
            guard f.count >= 2, let w = String(data: Data(f[0]), encoding: .utf8), !w.isEmpty,
                  let n = Int(String(decoding: f[1], as: UTF8.self)), n >= minCount else { continue }
            let code = NKKeys.code(w.lowercased())
            var list = by[code, default: []]
            if list.count < perCode || n > list[list.count - 1].1 {
                list.append((w, n))
                list.sort { $0.1 > $1.1 }
                if list.count > perCode { list.removeLast() }
                by[code] = list
            }
        }
        return by.mapValues { $0.map { $0.0 } }
    }

    func words(code: String) -> [String] {
        lock.lock(); defer { lock.unlock() }
        return byCode[code] ?? []
    }
}
