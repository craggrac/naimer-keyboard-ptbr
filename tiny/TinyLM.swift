// Word side of the decoder: the n-gram tokens, the public vocabulary / lexicon / Kneser-Ney trigram mapped from
// naimer.bin, and the personal trigram built in memory from the phrases the caller allows.

import Foundation

/// Tokens as the n-gram counts them (research/tiny data.lm_tokens): runs of letters, runs of digits ("<num>") and any
/// other character alone; punctuation glued to what comes before it in a space-separated piece gets a "+".
enum TinyText {
    enum Kind { case letters, digits, other }

    struct Token {
        let text: String
        let kind: Kind
        /// letters only (Python str.isalpha)
        let alpha: Bool
    }

    @inline(__always)
    static func letterClass(_ s: Unicode.Scalar) -> Bool {
        switch s.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .letterNumber,
             .otherNumber:
            return true
        default:
            return false
        }
    }

    @inline(__always)
    static func isLetter(_ s: Unicode.Scalar) -> Bool {
        switch s.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: return true
        default: return false
        }
    }

    /// the regex [^\W\d_]+|\d+|\S over the scalars of s
    static func findall<S: StringProtocol>(_ s: S) -> [Token] {
        var out: [Token] = []
        let sc = Array(s.unicodeScalars)
        var i = 0
        while i < sc.count {
            let c = sc[i]
            if c.properties.isWhitespace { i += 1; continue }
            var j = i + 1
            var kind = Kind.other
            if letterClass(c) {
                while j < sc.count && letterClass(sc[j]) { j += 1 }
                kind = .letters
            } else if c.properties.generalCategory == .decimalNumber {
                while j < sc.count && sc[j].properties.generalCategory == .decimalNumber { j += 1 }
                kind = .digits
            }
            var t = String.UnicodeScalarView()
            t.append(contentsOf: sc[i..<j])
            let alpha = kind == .letters && sc[i..<j].allSatisfy(isLetter)
            out.append(Token(text: String(t), kind: kind, alpha: alpha))
            i = j
        }
        return out
    }

    /// the token of t in the n-gram ("<num>", lower case, "+" for glued punctuation)
    @inline(__always)
    static func lmToken(_ t: Token, glued: Bool) -> String {
        if t.kind == .digits { return "<num>" }
        let low = t.text.lowercased()
        if glued && !t.alpha { return "+" + low }
        return low
    }

    static func lmTokens(_ text: String) -> [String] {
        var out: [String] = []
        for piece in text.split(whereSeparator: { $0.unicodeScalars.allSatisfy { $0.properties.isWhitespace } }) {
            for (i, t) in findall(piece).enumerated() { out.append(lmToken(t, glued: i > 0)) }
        }
        return out
    }

    @inline(__always)
    static func fnv(_ h: UInt64, _ byte: UInt8) -> UInt64 {
        (h ^ UInt64(byte)) &* 0x100000001b3
    }

    static let fnvStart: UInt64 = 0xcbf29ce484222325
}

/// the public vocabulary, unigram, bigram and trigram tables and the lexicon, read in place from the mapped file
final class TinyLM {
    static let BOS: Int32 = 0, EOS: Int32 = 1, UNK: Int32 = 2

    let V: Int
    let unkFloor: Double
    private let voff: UnsafeBufferPointer<UInt32>, vstr: UnsafeRawBufferPointer
    private let uni: UnsafeBufferPointer<UInt16>
    private let boff: UnsafeBufferPointer<UInt32>, bw: UnsafeBufferPointer<UInt32>, bq: UnsafeBufferPointer<UInt16>,
                bg: UnsafeBufferPointer<UInt16>
    private let tctx: UnsafeBufferPointer<UInt64>, toff: UnsafeBufferPointer<UInt32>, tg: UnsafeBufferPointer<UInt16>,
                tw: UnsafeBufferPointer<UInt32>, tq: UnsafeBufferPointer<UInt16>
    private let lhash: UnsafeBufferPointer<UInt64>, loff: UnsafeBufferPointer<UInt32>, lids: UnsafeBufferPointer<UInt32>,
                lbits: UnsafeBufferPointer<UInt8>
    /// exp(-q / qscale) for every q
    let expq: [Double]
    let file: TinyFile

    init(file: TinyFile) throws {
        self.file = file
        V = try file.int("vocab")
        unkFloor = try file.double("unk_floor")
        let qs = try file.double("qscale")
        voff = try file.array("voff", UInt32.self)
        vstr = try file.bytes("vstr")
        uni = try file.array("uni", UInt16.self)
        boff = try file.array("boff", UInt32.self)
        bw = try file.array("bw", UInt32.self)
        bq = try file.array("bq", UInt16.self)
        bg = try file.array("bg", UInt16.self)
        tctx = try file.array("tctx", UInt64.self)
        toff = try file.array("toff", UInt32.self)
        tg = try file.array("tg", UInt16.self)
        tw = try file.array("tw", UInt32.self)
        tq = try file.array("tq", UInt16.self)
        lhash = try file.array("lhash", UInt64.self)
        loff = try file.array("loff", UInt32.self)
        lids = try file.array("lids", UInt32.self)
        lbits = try file.array("lbits", UInt8.self)
        guard voff.count == V + 1, uni.count == V, boff.count == V + 1, bg.count == V, bw.count == bq.count,
              toff.count == tctx.count + 1, tg.count == tctx.count, tw.count == tq.count, loff.count == lhash.count + 1,
              lbits.count == (V + 7) / 8, Int(voff[V]) == vstr.count, Int(boff[V]) == bw.count,
              Int(toff[tctx.count]) == tw.count, Int(loff[lhash.count]) == lids.count
        else { throw TinyError.badFormat("n-gram tables") }
        expq = (0..<65536).map { exp(-Double($0) / qs) }
    }

    /// bytes of the n-gram, vocabulary and lexicon sections (mapped, not copied)
    var mappedBytes: Int {
        vstr.count + 4 * (voff.count + boff.count + bw.count + toff.count + tw.count + loff.count + lids.count)
            + 2 * (uni.count + bq.count + bg.count + tg.count + tq.count) + 8 * (tctx.count + lhash.count) + lbits.count
    }

    // ---- vocabulary ----

    func word(_ i: Int32) -> String {
        let a = Int(voff[Int(i)]), b = Int(voff[Int(i) + 1])
        return String(decoding: UnsafeRawBufferPointer(rebasing: vstr[a..<b]), as: UTF8.self)
    }

    /// the id of a token, if the public vocabulary has it (ids 4.. are sorted by code point, i.e. by UTF-8 bytes)
    func id(_ tok: String) -> Int32? {
        switch tok {
        case "<s>": return 0
        case "</s>": return 1
        case "<unk>": return 2
        case "<num>": return 3
        default: break
        }
        var t = tok
        return t.withUTF8 { key -> Int32? in
            var lo = 4, hi = V
            while lo < hi {
                let mid = (lo + hi) >> 1
                let c = compare(mid, key)
                if c == 0 { return Int32(mid) }
                if c < 0 { lo = mid + 1 } else { hi = mid }
            }
            return nil
        }
    }

    @inline(__always)
    private func compare(_ i: Int, _ key: UnsafeBufferPointer<UInt8>) -> Int {
        let a = Int(voff[i]), b = Int(voff[i + 1])
        let n = min(b - a, key.count)
        let base = vstr.baseAddress!.assumingMemoryBound(to: UInt8.self) + a
        for j in 0..<n {
            let x = base[j], y = key[j]
            if x != y { return x < y ? -1 : 1 }
        }
        return (b - a) - key.count
    }

    @inline(__always)
    func isLex(_ i: Int32) -> Bool {
        i >= 0 && Int(i) < V && lbits[Int(i) >> 3] & (1 << UInt8(i & 7)) != 0
    }

    /// the lexicon words of a column code (by its FNV-1a hash), commonest first
    func lexicon(hash: UInt64) -> UnsafeBufferPointer<UInt32> {
        var lo = 0, hi = lhash.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            if lhash[mid] < hash { lo = mid + 1 } else { hi = mid }
        }
        guard lo < lhash.count, lhash[lo] == hash else { return UnsafeBufferPointer(start: nil, count: 0) }
        return UnsafeBufferPointer(rebasing: lids[Int(loff[lo])..<Int(loff[lo + 1])])
    }

    // ---- public Kneser-Ney ----

    @inline(__always)
    func p1(_ w: Int32) -> Double {
        Int(w) < V ? expq[Int(uni[Int(w)])] : unkFloor
    }

    /// where the trigram history (a, b) is, if seen
    @inline(__always)
    func triContext(_ a: Int32, _ b: Int32) -> Int {
        guard Int(a) < V, Int(b) < V else { return -1 }
        let key = UInt64(a) * UInt64(V) + UInt64(b)
        var lo = 0, hi = tctx.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            if tctx[mid] < key { lo = mid + 1 } else { hi = mid }
        }
        return lo < tctx.count && tctx[lo] == key ? lo : -1
    }

    @inline(__always)
    private func find(_ arr: UnsafeBufferPointer<UInt32>, _ lo0: Int, _ hi0: Int, _ w: UInt32) -> Int {
        var lo = lo0, hi = hi0
        while lo < hi {
            let mid = (lo + hi) >> 1
            if arr[mid] < w { lo = mid + 1 } else { hi = mid }
        }
        return lo < hi0 && arr[lo] == w ? lo : -1
    }

    /// P(w | a b) given the history's trigram context (triContext(a, b))
    @inline(__always)
    func prob(ctx: Int, _ b: Int32, _ w: Int32) -> Double {
        var p = p1(w)
        if Int(b) < V {
            var v = 0.0
            if Int(w) < V {
                let i = find(bw, Int(boff[Int(b)]), Int(boff[Int(b) + 1]), UInt32(w))
                if i >= 0 { v = expq[Int(bq[i])] }
            }
            p = v + expq[Int(bg[Int(b)])] * p
        }
        if ctx >= 0 {
            var v = 0.0
            if Int(w) < V {
                let i = find(tw, Int(toff[ctx]), Int(toff[ctx + 1]), UInt32(w))
                if i >= 0 { v = expq[Int(tq[i])] }
            }
            p = v + expq[Int(tg[ctx])] * p
        }
        return p
    }
}

/// the n-gram of the caller's phrases: an interpolated Kneser-Ney trigram (research/tiny lm.KN, order 3, beta 0.5)
/// over the public unigram, the words the public vocabulary lacks numbered from V on, and its own lexicon
final class TinyPersonal {
    let newWords: [String]
    private let newIds: [String: Int32]
    let words: Set<String>
    /// column code hash -> word ids, most used first
    let lexicon: [UInt64: [Int32]]
    private let cont: [Int32: Int32]
    private let contSum: Double
    private let tri: [UInt64: (gamma: Float, next: [Int32: Float])]
    private let bi: [Int32: (gamma: Float, next: [Int32: Float])]
    private let lm: TinyLM

    /// the raw counts of the phrases, kept so that phrases appended to the list are only read once
    struct Counts {
        var lines = 0
        var newIds: [String: Int32] = [:]
        var newWords: [String] = []
        /// alpha tokens: uses, first appearance
        var count: [String: Int] = [:]
        var order: [String: Int] = [:]
        /// trigram counts by history (a << 32 | b)
        var c3: [UInt64: [Int32: Int]] = [:]

        /// `style`: the person's counts the decoder has, whose words are numbered before the phrases' own
        mutating func add<S: Sequence>(_ phrases: S, lm: TinyLM, style: TinyStyle? = nil) where S.Element == String {
            let first = style?.V ?? lm.V
            for l in phrases {
                lines += 1
                var a = TinyLM.BOS, b = TinyLM.BOS
                for t in TinyText.lmTokens(l) {
                    var i = lm.id(t) ?? style?.id(t)
                    if i == nil {
                        i = newIds[t]
                        if i == nil {
                            i = Int32(first + newWords.count)
                            newIds[t] = i
                            newWords.append(t)
                        }
                    }
                    c3[UInt64(UInt32(a)) << 32 | UInt64(UInt32(b)), default: [:]][i!, default: 0] += 1
                    (a, b) = (b, i!)
                    if !t.isEmpty && t.unicodeScalars.allSatisfy(TinyText.isLetter) {
                        count[t, default: 0] += 1
                        if order[t] == nil { order[t] = order.count }
                    }
                }
                c3[UInt64(UInt32(a)) << 32 | UInt64(UInt32(b)), default: [:]][TinyLM.EOS, default: 0] += 1
            }
        }
    }

    init(counts: Counts, lm: TinyLM, style: TinyStyle? = nil, code: (String) -> String?) {
        self.lm = lm
        let newIds = counts.newIds, count = counts.count, order = counts.order
        self.newIds = newIds
        self.newWords = counts.newWords
        words = Set(count.keys)
        var lex: [UInt64: [Int32]] = [:]
        for t in count.keys.sorted(by: { (count[$0]!, order[$1]!) > (count[$1]!, order[$0]!) }) {
            guard let c = code(t) else { continue }
            var h = TinyText.fnvStart
            for b in c.utf8 { h = TinyText.fnv(h, b) }
            lex[h, default: []].append(lm.id(t) ?? style?.id(t) ?? newIds[t]!)
        }
        lexicon = lex
        // continuation counts of the bigrams and unigrams from the trigrams (each line is BOS BOS w.. EOS)
        let c3 = counts.c3
        var c2: [Int32: [Int32: Int]] = [:]
        for (ab, nx) in c3 {
            let b = Int32(bitPattern: UInt32(truncatingIfNeeded: ab))
            for (c, _) in nx { c2[b, default: [:]][c, default: 0] += 1 }
        }
        var cont: [Int32: Int32] = [:]
        var n2types = 0
        for (_, nx) in c2 {
            for (c, _) in nx { cont[c, default: 0] += 1; n2types += 1 }
        }
        self.cont = cont
        contSum = Double(n2types)
        func discount<K>(_ t: [K: [Int32: Int]]) -> Double {
            var n1 = 0, n2 = 0
            for (_, nx) in t { for (_, c) in nx { if c == 1 { n1 += 1 } else if c == 2 { n2 += 1 } } }
            return n1 > 0 ? Double(n1) / Double(n1 + 2 * n2) : 0.75
        }
        func table<K>(_ t: [K: [Int32: Int]], _ D: Double) -> [K: (gamma: Float, next: [Int32: Float])] {
            var out: [K: (gamma: Float, next: [Int32: Float])] = [:]
            out.reserveCapacity(t.count)
            for (k, nx) in t {
                var total = 0
                for (_, c) in nx { total += c }
                var next: [Int32: Float] = [:]
                next.reserveCapacity(nx.count)
                for (w, c) in nx { next[w] = Float(max(Double(c) - D, 0) / Double(total)) }
                out[k] = (Float(D * Double(nx.count) / Double(total)), next)
            }
            return out
        }
        tri = table(c3, discount(c3))
        bi = table(c2, discount(c2))
    }

    func id(_ tok: String) -> Int32? { newIds[tok] }

    @inline(__always)
    func p1(_ w: Int32, pub: Double) -> Double {
        0.5 * Double(cont[w] ?? 0) / contSum + 0.5 * pub
    }

    struct Context {
        let tri: (gamma: Float, next: [Int32: Float])?
        let bi: (gamma: Float, next: [Int32: Float])?
    }

    @inline(__always)
    func context(_ a: Int32, _ b: Int32) -> Context {
        Context(tri: tri[UInt64(UInt32(a)) << 32 | UInt64(UInt32(b))], bi: bi[b])
    }

    /// P(w | a b) for the history's context, given p1(w)
    @inline(__always)
    func prob(_ c: Context, _ w: Int32, p1: Double) -> Double {
        var p = p1
        if let t = c.bi { p = Double(t.next[w] ?? 0) + Double(t.gamma) * p }
        if let t = c.tri { p = Double(t.next[w] ?? 0) + Double(t.gamma) * p }
        return p
    }
}
