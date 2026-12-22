// How often the person writes each word and each run of two or three, counted on their PC from their own prompts
// (ios/scripts/build_personal.py; the format is there): TinyCounts reads the file, TinyStyle weighs the public trigram
// with it. Counts only, no text; a decoder without them reads as it always did.

import Foundation

/// The file's counts, by the place of each word in it.
final class TinyCounts {
    /// tokens as the n-gram has them (TinyText.lmTokens); the first two are <s> and </s>
    let words: [String]
    let counts: [Double]
    /// tokens counted in all, those of the words left out of the file too
    let total: Double

    struct Row {
        var from: Int32 = 0, to: Int32 = 0
        /// uses of what follows this history that the file does not have
        var others: Double = 0
        /// uses of this history
        var total: Double = 0
    }

    /// what follows a word: pairs[from..<to] of rows[word]
    private(set) var rows: [Row]
    private(set) var pairs: [(word: UInt16, count: UInt16)] = []
    /// what follows a pair, by the pair's place in `pairs`: triples[from..<to]; empty where nothing does
    private(set) var pairRows: [Row]
    private(set) var triples: [(word: UInt16, count: UInt16)] = []

    convenience init(url: URL) throws {
        try self.init(data: Data(contentsOf: url))
    }

    init(data: Data) throws {
        let bad = TinyError.badFormat("personal counts")
        let raw = [UInt8](data)
        guard raw.count >= 24, raw[..<4].elementsEqual("NMPV".utf8), raw[4] == 1 else { throw bad }
        func u16(_ i: Int) -> UInt16 { UInt16(raw[i]) | UInt16(raw[i + 1]) << 8 }
        func u32(_ i: Int) -> Int { Int(u16(i)) | Int(u16(i + 2)) << 16 }
        let n = u32(12), np = u32(16), nt = u32(20)
        total = Double(u32(8))
        guard total > 0, n >= 2, n <= 0xFFFF else { throw bad }
        var words: [String] = [], counts: [Double] = []
        words.reserveCapacity(n)
        counts.reserveCapacity(n)
        var at = 24
        for _ in 0..<n {
            guard at < raw.count, at + 3 + Int(raw[at]) <= raw.count else { throw bad }
            let end = at + 1 + Int(raw[at])
            words.append(String(decoding: raw[(at + 1)..<end], as: UTF8.self))
            counts.append(Double(u16(end)))
            at = end + 2
        }
        guard words[0] == "<s>", words[1] == "</s>", raw.count == at + 6 * np + 8 * nt else { throw bad }
        self.words = words
        self.counts = counts
        rows = counts.map { Row(total: $0) }
        pairs.reserveCapacity(np)
        triples.reserveCapacity(nt)
        pairRows = []
        pairRows.reserveCapacity(np)
        var last = -1
        for i in 0..<np {
            let a = Int(u16(at)), b = u16(at + 2), c = u16(at + 4)
            let key = a << 16 | Int(b)
            guard key > last, a < n, b < n else { throw bad }
            last = key
            if rows[a].to == 0 { rows[a].from = Int32(i) }
            rows[a].to = Int32(i + 1)
            rows[a].others -= Double(c)
            pairs.append((b, c))
            pairRows.append(Row(total: Double(c)))
            at += 6
        }
        last = -1
        for i in 0..<nt {
            let a = Int(u16(at)), b = u16(at + 2), w = u16(at + 4), c = u16(at + 6)
            let key = (a << 16 | Int(b)) << 16 | Int(w)
            guard key > last, a < n, w < n, let p = Self.find(b, in: pairs, rows[a]) else { throw bad }
            last = key
            if pairRows[p].to == 0 { pairRows[p].from = Int32(i) }
            pairRows[p].to = Int32(i + 1)
            pairRows[p].others -= Double(c)
            triples.append((w, c))
            at += 8
        }
        // a history is used at least as often as what follows it
        func close(_ r: inout Row) {
            r.others = max(0, r.total + r.others)
            r.total = max(r.total, 0)
        }
        for i in rows.indices { close(&rows[i]) }
        for i in pairRows.indices { close(&pairRows[i]) }
    }

    /// where `word` is in `list` between the bounds of `row`
    @inline(__always)
    static func find(_ word: UInt16, in list: [(word: UInt16, count: UInt16)], _ row: Row) -> Int? {
        var lo = Int(row.from), hi = Int(row.to)
        let end = hi
        while lo < hi {
            let mid = (lo + hi) >> 1
            if list[mid].word < word { lo = mid + 1 } else { hi = mid }
        }
        return lo < end && list[lo].word == word ? lo : nil
    }
}

/// The public trigram weighed with the person's counts. Each history says what it saw and leaves the rest to the
/// shorter one, down to the public trigram of the whole history, mixed for the words that are their own (vc, blz) with how
/// often they use them: many uses decide, few only lean, and where they wrote nothing the public model speaks.
final class TinyStyle {
    /// Chosen on one person's prompts, each read without itself in the counts, among the weights that read held-out public
    /// lines no worse than no counts do, whole or typed a word at a time (ios/tests/personal_eval.py). Giving the
    /// person's words more reads the prompts up to one point better, and everybody else's lines a little worse.
    struct Weights {
        /// the share of the person's own words where the history says nothing
        var word = 0.02
        /// the uses a pair and a triple are held against
        var pair = 2000.0, triple = 8.0
        /// a word is the person's own when they use it this many times as often as people do; the others weigh as public
        var own = 40.0
    }

    /// the public vocabulary's words, then those only the person uses: ids from lm.V to `V`
    let V: Int
    let newWords: [String]
    private let newIds: [String: Int32]
    /// column code hash -> ids of the person's words that the public lexicon does not have, most used first
    let lexicon: [UInt64: [Int32]]
    var weights: Weights
    let counts: TinyCounts
    private let lm: TinyLM
    /// the place of each id in the file, `none` if it is not there
    private let place: [UInt16]
    private static let none = UInt16.max

    init(counts: TinyCounts, lm: TinyLM, weights: Weights = Weights(), code: (String) -> String?) {
        self.counts = counts
        self.lm = lm
        self.weights = weights
        var newWords: [String] = [], newIds: [String: Int32] = [:], lexicon: [UInt64: [Int32]] = [:]
        var place = [UInt16](repeating: Self.none, count: lm.V)
        for i in counts.words.indices.sorted(by: { (counts.counts[$0], $1) > (counts.counts[$1], $0) }) {
            let word = counts.words[i]
            let id: Int32
            if let known = lm.id(word) {
                id = known
                place[Int(id)] = UInt16(i)
            } else {
                id = Int32(place.count)
                newIds[word] = id
                newWords.append(word)
                place.append(UInt16(i))
            }
            guard !lm.isLex(id), word.unicodeScalars.allSatisfy(TinyText.isLetter), let c = code(word) else { continue }
            var h = TinyText.fnvStart
            for b in c.utf8 { h = TinyText.fnv(h, b) }
            lexicon[h, default: []].append(id)
        }
        V = place.count
        self.place = place
        self.newWords = newWords
        self.newIds = newIds
        self.lexicon = lexicon
    }

    func id(_ token: String) -> Int32? { newIds[token] }

    @inline(__always)
    private func at(_ id: Int32) -> UInt16 { id >= 0 && Int(id) < place.count ? place[Int(id)] : Self.none }

    /// the person uses this word
    func has(_ id: Int32) -> Bool { at(id) != Self.none }

    struct Context {
        fileprivate var pair: TinyCounts.Row?
        fileprivate var triple: TinyCounts.Row?
    }

    @inline(__always)
    func context(_ a: Int32, _ b: Int32) -> Context {
        let bi = at(b)
        guard bi != Self.none else { return Context() }
        var c = Context(pair: counts.rows[Int(bi)])
        let ai = at(a)
        if ai != Self.none, let p = TinyCounts.find(bi, in: counts.pairs, counts.rows[Int(ai)]), counts.pairRows[p].to > 0 {
            c.triple = counts.pairRows[p]
        }
        return c
    }

    /// P(w) with no history, given the public one's
    @inline(__always)
    func p1(_ w: Int32, pub: Double) -> Double { word(w, at(w), pub) }

    @inline(__always)
    private func word(_ w: Int32, _ i: UInt16, _ pub: Double) -> Double {
        guard i != Self.none else { return pub }
        let mine = counts.counts[Int(i)] / counts.total
        return mine >= weights.own * lm.p1(w) ? (1 - weights.word) * pub + weights.word * mine : pub
    }

    /// P(w | history), given the public trigram's
    @inline(__always)
    func prob(_ c: Context, _ w: Int32, pub: Double) -> Double {
        let i = at(w)
        var p = word(w, i, pub)
        if let r = c.pair { p = Self.over(p, i, counts.pairs, r, weights.pair) }
        if let r = c.triple { p = Self.over(p, i, counts.triples, r, weights.triple) }
        return p
    }

    @inline(__always)
    private static func over(_ p: Double, _ i: UInt16, _ list: [(word: UInt16, count: UInt16)], _ r: TinyCounts.Row,
                             _ held: Double) -> Double {
        let seen = i == none ? nil : TinyCounts.find(i, in: list, r)
        return ((seen.map { Double(list[$0].count) } ?? 0) + (r.others + held) * p) / (r.total + held)
    }
}
