// Offline Naimer decoder: reads the ten-column keys back to text with the column encoder of naimer.bin, the public
// word trigram and a trigram of the caller's own phrases. The same file and code run on the PC (Linux) and the iPhone.
//
//     let d = try TinyDecoder(modelURL: url)              // tiny/naimer.bin, from tiny/py/export.py
//     d.decode("Gneo genH", context: "", personal: [])    // "Tudo bem?"
//
// keys is the compact column form (research/tiny cols.compact): each key is its home letter a s e t g y n i o h, upper
// case when shift was down; spaces and any other character are taken as they are. The answer has one Character per
// Character of keys. context is the clear text right before the keys; personal is the phrases the user allows the
// decoder to learn from (kept in memory, rebuilt only when the list changes).
//
// TinyDecoder(modelURL:counts:) starts from the person's own counts (TinyCounts.swift): their words read too, and theirs
// likelier, the context still deciding. The phrases then count over that as they do over the public n-gram.
//
// Letters only (the keyboards' ten keys: the iPhone's TinyDecoder(modelURL:lettersOnly: true), the PC's naimer-tiny
// with decode(..., letters: true)): every key reads only the letters of its column (capitals with Shift), never its
// punctuation, in the lexicon's words, the encoder's spellings and the fallback alike; a character of a column given as
// itself in keys (a mark or an accented letter typed exactly, "," "é" "?") stays that character, the encoder reading it
// as its column's key, as cols.py wrote it. Off by default, as tiny/py/ref.py reads: every reading of the keys.
//
// tiny/py/ref.py is the same algorithm in numpy; tiny/tests checks both give the same answers.

import Foundation

struct TinyParams {
    var alpha = 0.2, oov = -30.0, lam = 0.9, gamma = 0.5
    var beam = 32, k = 4, perWord = 60, cap = 200, maxTokens = 6
    var full = 64, block = 16, left = 16, right = 16, ctxChars = 32, recBudget = 20000

    init(_ m: [String: Any]) {
        func d(_ k: String, _ v: inout Double) { if let x = m[k] as? NSNumber { v = x.doubleValue } }
        func i(_ k: String, _ v: inout Int) { if let x = m[k] as? NSNumber { v = x.intValue } }
        d("alpha", &alpha); d("oov", &oov); d("lam", &lam); d("gamma", &gamma)
        i("beam", &beam); i("k", &k); i("per_word", &perWord); i("cap", &cap); i("max_tokens", &maxTokens)
        i("full", &full); i("block", &block); i("left", &left); i("right", &right); i("ctx_chars", &ctxChars)
        i("rec_budget", &recBudget)
    }
}

final class TinyDecoder {
    enum Pos: Equatable {
        case space
        case key(Int, Bool)
        case lit(Character)
        /// letters only: a character of column k (Shift s) typed exactly; the encoder reads the key, the text keeps it
        case fixed(Int, Bool, Character)

        /// what the lexicon takes as written text: a literal, or a mark typed exactly (letters only)
        var mark: Character? {
            switch self {
            case .lit(let c): return c
            case .fixed(_, _, let c) where !c.isLetter: return c
            default: return nil
            }
        }
    }

    /// one reading of a piece from the lexicon side: n-gram tokens, text, the reading index of each character
    /// (255 for literals)
    struct LexCand {
        let toks: [Int32]
        let text: String
        let ridx: [UInt8]
    }

    struct Cand {
        let toks: [Int32]
        let text: String
        let extra: Double
    }

    private struct RunKey: Hashable {
        let ids: [UInt8]
        let from: Int
        let to: Int
    }

    let file: TinyFile
    let net: TinyNet
    let lm: TinyLM
    var params: TinyParams {
        didSet {
            lexCache.removeAll()
            lexCacheCount = 0
            runCache.removeAll()
            last = nil
        }
    }

    // internal, not private: the Linux decoder process reads with what each key may read (linux/tiny/Allowed.swift)
    let keyLetters: [Character]
    let reads: [[Character]]
    let readIndex: [[Character: UInt8]]
    /// punctuation readings of each (key, shift): (reading index, character, token alone, token glued)
    let punct: [[(r: UInt8, ch: Character, plain: Int32, glued: Int32)]]
    let keyOf: [Character: (Int, Bool)]
    let upper: [Character: Character]
    private let literals: [Character: UInt8]
    private let other: UInt8
    let noWordAfter: Set<Character>
    /// whether each reading of each (key, shift) is a letter: the only readings with letters only
    private let letterReading: [[Bool]]
    /// what decode(_:context:personal:) reads: letters only, or every reading of the keys
    let lettersOnly: Bool

    private var personalLines: [String] = []
    private var personalCounts = TinyPersonal.Counts()
    private(set) var personal: TinyPersonal?
    /// the person's own counts of words and runs, weighed with the public trigram; nil: the public one alone
    let style: TinyStyle?
    /// readings of the pieces seen, by their keys; at most lexCacheLimit readings in all (~150 bytes each)
    var lexCache: [String: [LexCand]?] = [:]
    var lexCacheCount = 0
    let lexCacheLimit = 20000
    private var runCache: [RunKey: [Float]] = [:]
    private var last: (keys: String, context: String, letters: Bool, out: String)?

    /// time spent so far (ms): the encoder, the readings of the pieces, the beam, rebuilding the personal n-gram
    struct Stats { var net = 0.0, cands = 0.0, beam = 0.0, personal = 0.0, calls = 0 }
    private(set) var stats = Stats()

    @inline(__always)
    private func ms() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }

    /// keep the encoder's weights expanded to Float32 in memory (fastest; 4 bytes per weight) or int8 in the mapped
    /// file, expanded per matrix product (about 1/4 of the memory, a little slower). Read when a decoder is made; by
    /// default expanded everywhere but on iOS, whose keyboard extensions have a tight memory limit. Accelerate only:
    /// the SIMD kernels (Linux) always keep them int8, repacked once into panels (TinyNet.swift).
    #if os(iOS)
    static var expandWeights = false
    #else
    static var expandWeights = true
    #endif

    /// the encoder's threads for large matrix products where Accelerate is absent
    var threads: Int {
        get { net.threads }
        set { net.threads = max(1, newValue) }
    }

    init(modelURL: URL, lettersOnly: Bool = false, counts: TinyCounts? = nil,
         weights: TinyStyle.Weights = TinyStyle.Weights()) throws {
        self.lettersOnly = lettersOnly
        file = try TinyFile(url: modelURL)
        lm = try TinyLM(file: file)
        params = TinyParams(file.meta["decode"] as? [String: Any] ?? [:])
        keyLetters = Array(try file.string("keys"))
        guard keyLetters.count == 10, let rs = file.meta["reads"] as? [String], rs.count == 20,
              let ko = file.meta["key_of"] as? [String: [NSNumber]], let up = file.meta["upper"] as? [String: String]
        else { throw TinyError.badFormat("column tables") }
        reads = rs.map(Array.init)
        letterReading = reads.map { r in r.map(\.isLetter) }
        readIndex = reads.map { r in
            var m: [Character: UInt8] = [:]
            for (i, c) in r.enumerated() where m[c] == nil { m[c] = UInt8(i) }
            return m
        }
        var kof: [Character: (Int, Bool)] = [:]
        for (c, v) in ko where c.count == 1 && v.count == 2 { kof[Character(c)] = (v[0].intValue, v[1].intValue != 0) }
        keyOf = kof
        var u: [Character: Character] = [:]
        for (a, b) in up where a.count == 1 && b.count == 1 { u[Character(a)] = Character(b) }
        upper = u
        let outChars = Array(try file.string("out"))
        var outId: [Character: Int] = [:]
        for (i, c) in outChars.enumerated() { outId[c] = i }
        var lits: [Character: UInt8] = [:]
        for (i, c) in Array(try file.string("literals")).enumerated() { lits[c] = UInt8(2 + 20 + i) }
        literals = lits
        let inV = try file.int("in_v")
        other = UInt8(inV - 1)
        noWordAfter = Set(try file.string("no_word_after"))
        var byInput = [[Int]](repeating: [], count: inV)
        for ks in 0..<20 { byInput[2 + ks] = try reads[ks].map { c in
            guard let o = outId[c] else { throw TinyError.badFormat("reading \(c)") }
            return o
        } }
        net = try TinyNet(file: file, outChars: outChars, readsByInput: byInput, expand: TinyDecoder.expandWeights)
        net.threads = TinyMath.accelerate ? 1 : min(4, ProcessInfo.processInfo.activeProcessorCount)
        let lm = self.lm
        style = counts.map { [keyOf, keyLetters] c in
            TinyStyle(counts: c, lm: lm, weights: weights, code: { Self.code($0, keyOf, keyLetters) })
        }
        punct = reads.map { r in
            r.enumerated().filter { !$0.element.isLetter }.map { (i, c) in
                (UInt8(i), c, lm.id(String(c)) ?? TinyLM.UNK, lm.id("+" + String(c)) ?? TinyLM.UNK)
            }
        }
    }

    /// what this decoder holds in memory besides the mapped file: dequantized weights and scratch
    var residentBytes: Int { net.residentBytes }
    var fileBytes: Int { file.size }

    // MARK: - decode

    func decode(_ keys: String, context: String, personal: [String]) -> String {
        decode(keys, context: context, personal: personal, letters: lettersOnly)
    }

    /// decode, letters only (or not) for this reading alone, whatever the decoder's own policy
    func decode(_ keys: String, context: String, personal: [String], letters: Bool) -> String {
        setPersonal(personal)
        if let l = last, l.keys == keys, l.context == context, l.letters == letters { return l.out }
        let out = run(keys, context: context, letters: letters)
        last = (keys, context, letters, out)
        return out
    }

    func setPersonal(_ lines: [String]) {
        guard lines != personalLines else { return }
        let t = ms()
        defer { stats.personal += ms() - t }
        // phrases appended to the list: only the new ones are read; anything else: read the list again
        let n = personalLines.count
        if n == 0 || lines.count <= n || !lines[..<n].elementsEqual(personalLines) {
            personalCounts = TinyPersonal.Counts()
            personalCounts.add(lines, lm: lm, style: style)
        } else {
            personalCounts.add(lines[n...], lm: lm, style: style)
        }
        personalLines = lines
        personal = lines.isEmpty ? nil : TinyPersonal(counts: personalCounts, lm: lm, style: style, code: { [keyOf, keyLetters] in
            Self.code($0, keyOf, keyLetters)
        })
        lexCache.removeAll()
        lexCacheCount = 0
        last = nil
    }

    /// the home-key letters of a word's columns, nil if a character is on none
    private static func code(_ word: String, _ keyOf: [Character: (Int, Bool)], _ keyLetters: [Character]) -> String? {
        var s = ""
        for c in word {
            guard let k = keyOf[c] else { return nil }
            s.append(keyLetters[k.0])
        }
        return s
    }

    private func keyPositions(_ keys: [Character], letters: Bool = false) -> [Pos] {
        keys.map { ch in
            if ch == " " { return .space }
            if let i = keyLetters.firstIndex(of: ch) { return .key(i, false) }
            if ch.isUppercase, ch.lowercased().count == 1, let i = keyLetters.firstIndex(of: Character(ch.lowercased())) {
                return .key(i, true)
            }
            if letters, let k = keyOf[ch] { return .fixed(k.0, k.1, ch) }
            return .lit(ch)
        }
    }

    private func textPositions<C: Collection>(_ text: C) -> [Pos] where C.Element == Character {
        text.map { ch in
            if ch == " " { return .space }
            if let k = keyOf[ch] { return .key(k.0, k.1) }
            return .lit(ch)
        }
    }

    @inline(__always)
    func inputId(_ p: Pos) -> UInt8 {
        switch p {
        case .space: return 1
        case .key(let k, let s), .fixed(let k, let s, _): return UInt8(2 + 2 * k + (s ? 1 : 0))
        case .lit(let c): return literals[c] ?? other
        }
    }

    /// the last line of the context (after the last line break)
    func lastLine(_ context: String) -> String {
        let sc = context.unicodeScalars
        if let i = sc.lastIndex(where: { $0 == "\n" || $0 == "\r" }) {
            return String(sc[sc.index(after: i)...])
        }
        return context
    }

    /// the encoder's input: the context's tail (up to ctx_chars, from a word start) + a space if needed + the keys;
    /// c0 is where the keys start
    func encoderInput(_ kp: [Pos], _ line: String) -> (S: [Pos], c0: Int) {
        let lc = Array(line)
        var st = 0
        if lc.count > params.ctxChars {
            st = lc.count - params.ctxChars
            if lc[st - 1] != " ", let j = lc[st...].firstIndex(of: " ") { st = j + 1 }
        }
        var S = textPositions(lc[st...])
        if let l = S.last, l != .space, let f = kp.first, f != .space { S.append(.space) }
        let c0 = S.count
        return (S + kp, c0)
    }

    /// the encoder's log-probabilities of each key position's readings (8 per position, -1e4 unused), for the
    /// parity tests
    func readingLogp(_ keys: String, context: String) -> [Float] {
        let kp = keyPositions(Array(keys))
        let (S, c0) = encoderInput(kp, lastLine(context))
        return netLogp(S.map(inputId), isSpace: S.map { $0 == .space }, c0: c0)
    }

    private func run(_ keys: String, context: String, letters: Bool) -> String {
        let kc = Array(keys)
        let kp = keyPositions(kc, letters: letters)
        if !kp.contains(where: { if case .key = $0 { return true }; return false }) { return keys }
        let line = lastLine(context)
        let (S, c0) = encoderInput(kp, line)
        var t = ms()
        let lp = netLogp(S.map(inputId), isSpace: S.map { $0 == .space }, c0: c0)
        stats.net += ms() - t
        stats.calls += 1
        // pieces
        var pieces: [(off: Int, pos: ArraySlice<Pos>)] = []
        var o = 0
        for (j, q) in kp.enumerated() where q == .space {
            pieces.append((o, kp[o..<j]))
            o = j + 1
        }
        pieces.append((o, kp[o..<kp.count]))
        t = ms()
        let all = pieces.map {
            pieceCands(String(kc[$0.off..<($0.off + $0.pos.count)]), $0.pos, lp, $0.off, letters: letters)
        }
        stats.cands += ms() - t
        return best(all, line: line)
    }

    /// the likeliest reading of a line from its pieces' readings, with the trigram (public and personal) over them: the
    /// pieces' texts joined by spaces
    func best(_ all: [[Cand]], line: String) -> String {
        let t = ms()
        defer { stats.beam += ms() - t }
        let p = params
        // history from the context's last two tokens
        let ht = TinyText.lmTokens(line).suffix(2).map(tokId)
        var A: [Int32] = [ht.count == 2 ? ht[0] : TinyLM.BOS]
        var B: [Int32] = [ht.last ?? TinyLM.BOS]
        var S0: [Double] = [0]
        var back: [[(parent: Int, cand: Int)]] = []
        let lam = p.lam, oov = p.oov
        let P = personal
        /// the log of P(w | a b), public and personal, given the history's contexts and b (w not UNK)
        @inline(__always)
        func logp(_ ctx: BaseContext, _ pc: TinyPersonal.Context?, _ b: Int32, _ w: Int32) -> Double {
            var pr = baseProb(ctx, b, w)
            if let P = P {
                pr = (1 - lam) * pr + lam * P.prob(pc!, w, p1: P.p1(w, pub: baseP1(w)))
            }
            return log(max(pr, 1e-30))
        }
        // A reading's tokens 2.. have their history within the reading: their terms are the same for every hypothesis,
        // taken once per piece. Token 0 depends on the hypothesis (a, b) and the token alone, token 1 on b and the
        // reading's first two tokens: taken once per distinct token (pair) and hypothesis (b). Each score is still the
        // same sum, term by term in the same order, so it is the same Double.
        struct Reading {
            var n = 0, first = 0, pair = 0, tail = 0, tailEnd = 0
            var a: Int32 = 0, b: Int32 = 0
            var extra = 0.0
        }
        /// a kept hypothesis: score, last two tokens (key), its parent and reading
        struct Kept {
            var s: Double
            var key: UInt64
            var a: Int32, b: Int32
            var h: Int, c: Int
        }
        let limit = p.beam > 0 ? p.beam : Int.max
        var reading: [Reading] = []
        var firsts: [Int32] = [], firstAt: [Int32: Int] = [:]
        var pairs: [(Int32, Int32)] = [], pairAt: [UInt64: Int] = [:]
        var tail: [Double] = []
        var t0: [Double] = [], t1: [Double] = [], t1Of: [Int32] = []
        var kept: [Kept] = []
        for cs in all {
            let H = A.count, C = cs.count
            reading.removeAll(keepingCapacity: true)
            firsts.removeAll(keepingCapacity: true)
            firstAt.removeAll(keepingCapacity: true)
            pairs.removeAll(keepingCapacity: true)
            pairAt.removeAll(keepingCapacity: true)
            tail.removeAll(keepingCapacity: true)
            for c in cs {
                let toks = c.toks
                var r = Reading()
                r.n = toks.count
                r.extra = c.extra
                if r.n >= 1 {
                    let w = toks[0]
                    if let u = firstAt[w] { r.first = u } else {
                        r.first = firsts.count
                        firstAt[w] = r.first
                        firsts.append(w)
                    }
                    r.b = w
                }
                if r.n >= 2 {
                    let key = UInt64(UInt32(toks[0])) << 32 | UInt64(UInt32(toks[1]))
                    if let u = pairAt[key] { r.pair = u } else {
                        r.pair = pairs.count
                        pairAt[key] = r.pair
                        pairs.append((toks[0], toks[1]))
                    }
                    r.a = toks[r.n - 2]
                    r.b = toks[r.n - 1]
                }
                r.tail = tail.count
                if r.n >= 3 {
                    for t in 2..<r.n {
                        let a = toks[t - 2], b = toks[t - 1], w = toks[t]
                        tail.append(w == TinyLM.UNK ? oov : logp(baseContext(a, b), P?.context(a, b), b, w))
                    }
                }
                r.tailEnd = tail.count
                reading.append(r)
            }
            // token 1's terms by hypothesis b: t1[slot * pairs.count + pair]
            t1.removeAll(keepingCapacity: true)
            t1Of.removeAll(keepingCapacity: true)
            kept.removeAll(keepingCapacity: true)
            for h in 0..<H {
                let a0 = A[h], b0 = B[h], s0 = S0[h]
                let ctx0 = baseContext(a0, b0)
                let pc0 = P?.context(a0, b0)
                t0.removeAll(keepingCapacity: true)
                for w in firsts { t0.append(w == TinyLM.UNK ? oov : logp(ctx0, pc0, b0, w)) }
                var o1 = 0
                if !pairs.isEmpty {
                    if let slot = t1Of.firstIndex(of: b0) {
                        o1 = slot * pairs.count
                    } else {
                        o1 = t1.count
                        t1Of.append(b0)
                        for (w0, w1) in pairs {
                            t1.append(w1 == TinyLM.UNK ? oov : logp(baseContext(b0, w0), P?.context(b0, w0), w0, w1))
                        }
                    }
                }
                for c in 0..<C {
                    let r = reading[c]
                    var s = s0 + r.extra
                    var a = a0, b = b0
                    if r.n >= 1 {
                        s += t0[r.first]
                        a = b0
                        b = r.b
                        if r.n >= 2 {
                            s += t1[o1 + r.pair]
                            a = r.a
                            for i in r.tail..<r.tailEnd { s += tail[i] }
                        }
                    }
                    // the beam best first (ties: the earlier h * C + c), one per (a, b): only beam are kept, the rest
                    // can never come in
                    if kept.count == limit && !(s > kept[limit - 1].s) { continue }
                    let key = UInt64(UInt32(a)) << 32 | UInt64(UInt32(b))
                    if let j = kept.firstIndex(where: { $0.key == key }) {
                        if !(s > kept[j].s) { continue }
                        kept.remove(at: j)
                    } else if kept.count == limit {
                        kept.removeLast()
                    }
                    var at = kept.count
                    while at > 0 && kept[at - 1].s < s { at -= 1 }
                    kept.insert(Kept(s: s, key: key, a: a, b: b, h: h, c: c), at: at)
                }
            }
            A = kept.map { $0.a }
            B = kept.map { $0.b }
            S0 = kept.map { $0.s }
            back.append(kept.map { ($0.h, $0.c) })
        }
        var best = 0
        var bestS = -Double.infinity
        for h in 0..<A.count {
            var pr = baseProb(baseContext(A[h], B[h]), B[h], TinyLM.EOS)
            if let P = P {
                pr = (1 - lam) * pr + lam * P.prob(P.context(A[h], B[h]), TinyLM.EOS, p1: P.p1(TinyLM.EOS, pub: baseP1(TinyLM.EOS)))
            }
            let s = S0[h] + log(max(pr, 1e-30))
            if s > bestS { bestS = s; best = h }
        }
        var texts = [String](repeating: "", count: all.count)
        var h = best
        for n in stride(from: all.count - 1, through: 0, by: -1) {
            let (parent, cand) = back[n][h]
            texts[n] = all[n][cand].text
            h = parent
        }
        return texts.joined(separator: " ")
    }

    // MARK: - encoder windows

    /// [(window start, end, first output, end of output)] (ref.Model.runs)
    private func runs(_ isSpace: [Bool], _ c0: Int) -> [(Int, Int, Int, Int)] {
        let n = isSpace.count, p = params
        func ws(_ x0: Int) -> Int {
            let x = max(0, x0)
            var q = x
            while q >= max(x - 16, 0) {
                if q == 0 || isSpace[q - 1] { return q }
                q -= 1
            }
            return x
        }
        if n <= p.full { return [(0, n, c0, n)] }
        let kc = max(0, (n - p.right) / p.block)
        let t0 = kc * p.block
        var out: [(Int, Int, Int, Int)] = []
        for k in 0..<kc {
            let lo = k * p.block, hi = (k + 1) * p.block
            if hi <= c0 { continue }
            out.append((ws(lo - p.left), hi + p.right, max(lo, c0), hi))
        }
        out.append((ws(t0 - p.left), n, max(t0, c0), n))
        return out
    }

    /// log-probabilities of every reading of positions c0.. of S, 8 per position
    func netLogp(_ ids: [UInt8], isSpace: [Bool], c0: Int) -> [Float] {
        var lp = [Float](repeating: -1e4, count: (ids.count - c0) * 8)
        for (a0, b, o0, o1) in runs(isSpace, c0) where o1 > o0 {
            let a = min(o0, max(a0, b - net.maxLen))
            let key = RunKey(ids: Array(ids[a..<b]), from: o0 - a, to: o1 - a)
            let r: [Float]
            if let c = runCache[key] {
                r = c
            } else {
                r = net.forward(ids[a..<b], from: o0 - a, to: o1 - a)
                if runCache.count >= 256 { runCache.removeAll(keepingCapacity: true) }
                runCache[key] = r
            }
            lp.replaceSubrange(((o0 - c0) * 8)..<((o1 - c0) * 8), with: r)
        }
        return lp
    }

    // MARK: - readings of a piece

    @inline(__always)
    func tokId(_ t: String) -> Int32 {
        lm.id(t) ?? style?.id(t) ?? personal?.id(t) ?? TinyLM.UNK
    }

    // the n-gram before the caller's phrases: the public one, weighed with the person's counts if there are any

    struct BaseContext {
        fileprivate let tri: Int
        fileprivate let style: TinyStyle.Context?
    }

    @inline(__always)
    func baseContext(_ a: Int32, _ b: Int32) -> BaseContext {
        BaseContext(tri: lm.triContext(a, b), style: style?.context(a, b))
    }

    /// P(w | a b) given baseContext(a, b)
    @inline(__always)
    func baseProb(_ c: BaseContext, _ b: Int32, _ w: Int32) -> Double {
        let pub = lm.prob(ctx: c.tri, b, w)
        guard let style, let mine = c.style else { return pub }
        return style.prob(mine, w, pub: pub)
    }

    @inline(__always)
    func baseP1(_ w: Int32) -> Double {
        let pub = lm.p1(w)
        return style?.p1(w, pub: pub) ?? pub
    }

    func isWord(_ w: String) -> Bool {
        if let i = lm.id(w) ?? style?.id(w), lm.isLex(i) || style?.has(i) ?? false { return true }
        return personal?.words.contains(w) ?? false
    }

    @inline(__always)
    func logp1(_ i: Int32) -> Double {
        let pu = baseP1(i)
        if let P = personal { return log((1 - params.lam) * pu + params.lam * P.p1(i, pub: pu)) }
        return log(pu)
    }

    func wordText(_ i: Int32) -> String {
        if Int(i) < lm.V { return lm.word(i) }
        if let style {
            return Int(i) < style.V ? style.newWords[Int(i) - lm.V] : personal!.newWords[Int(i) - style.V]
        }
        return personal!.newWords[Int(i) - lm.V]
    }

    /// lexicon words of a code: the personal ones first, then those only the person's counts have, then the public ones,
    /// per_word at most
    func lookup(_ h: UInt64) -> [Int32] {
        let pub = lm.lexicon(hash: h)
        let n = params.perWord
        var mine = personal?.lexicon[h] ?? []
        if let own = style?.lexicon[h] { mine += own.filter { !mine.contains($0) } }
        guard !mine.isEmpty else { return pub.prefix(n).map { Int32($0) } }
        var out = Array(mine.prefix(n))
        let s = Set(mine)
        for i in pub where out.count < n && !s.contains(Int32(i)) { out.append(Int32(i)) }
        return out
    }

    /// a word's character c at position p, as Shift has it, and its reading index (255: none); nil if p cannot read it
    @inline(__always)
    private func wordChar(_ c: Character, _ p: Pos, _ letters: Bool) -> (Character, UInt8)? {
        switch p {
        case .key(let k, let s):
            let cc = s ? (upper[c] ?? c) : c
            if letters && !cc.isLetter { return nil }
            return (cc, readIndex[2 * k + (s ? 1 : 0)][cc] ?? 255)
        case .fixed(_, let s, let f):
            let cc = s ? (upper[c] ?? c) : c
            return cc == f ? (cc, 255) : nil
        default:
            return nil
        }
    }

    /// decode.candidates: the readings of a piece by words, punctuation and literals, the cap likeliest by unigram;
    /// nil if none. Letters only: no punctuation of a key, no word with a character other than a letter.
    private func lexCands(_ pos: [Pos], letters: Bool) -> [LexCand]? {
        let L = pos.count, p = params
        var out: [(score: Double, c: LexCand)] = []
        var budget = p.recBudget
        enum Prev { case start, lit, word, punct(Character) }
        func rec(_ i: Int, _ prev: Prev, _ toks: [Int32], _ text: String, _ ridx: [UInt8], _ score: Double) {
            budget -= 1
            if budget < 0 || toks.count > p.maxTokens { return }
            if i == L {
                out.append((score, LexCand(toks: toks, text: text, ridx: ridx)))
                return
            }
            if pos[i].mark != nil {
                var j = i
                var lit = ""
                while j < L, let c = pos[j].mark { lit.append(c); j += 1 }
                var t2 = toks
                for (n, t) in TinyText.findall(lit).enumerated() {
                    t2.append(tokId(TinyText.lmToken(t, glued: i > 0 || n > 0)))
                }
                rec(j, .lit, t2, text + lit, ridx + [UInt8](repeating: 255, count: j - i), score)
                return
            }
            switch pos[i] {
            case .key(let k, let sh):
                if !letters {
                    for q in punct[2 * k + (sh ? 1 : 0)] {
                        let tk = i > 0 ? q.glued : q.plain
                        rec(i + 1, .punct(q.ch), toks + [tk], text + String(q.ch), ridx + [q.r], score + logp1(tk))
                    }
                }
            case .fixed:
                break // a letter typed exactly: only words with it
            default:
                return
            }
            switch prev {
            case .word: return
            case .punct(let c) where noWordAfter.contains(c): return
            default: break
            }
            var h = TinyText.fnvStart
            for j in (i + 1)...L {
                let kj: Int
                switch pos[j - 1] {
                case .key(let k, _): kj = k
                case .fixed(let k, _, let c) where c.isLetter: kj = k
                default: return
                }
                h = TinyText.fnv(h, keyLetters[kj].asciiValue!)
                for w in lookup(h) {
                    let wt = Array(wordText(w))
                    guard wt.count == j - i else { continue }
                    var cased = ""
                    var ri = ridx
                    var ok = true
                    for (n, c) in wt.enumerated() {
                        guard let x = wordChar(c, pos[i + n], letters) else { ok = false; break }
                        cased.append(x.0)
                        ri.append(x.1)
                    }
                    if ok { rec(j, .word, toks + [w], text + cased, ri, score + logp1(w)) }
                }
            }
        }
        rec(0, .start, [], "", [], 0)
        if out.isEmpty { return nil }
        let order = out.indices.sorted { out[$0].score != out[$1].score ? out[$0].score > out[$1].score : $0 < $1 }
        var seen = Set<String>()
        var res: [LexCand] = []
        for i in order where seen.insert(out[i].c.text).inserted {
            res.append(out[i].c)
            if res.count >= p.cap { break }
        }
        return res
    }

    @inline(__always)
    func nnScore(_ ridx: [UInt8], _ lp: [Float], _ off: Int) -> Double {
        var s = 0.0
        for (j, r) in ridx.enumerated() where r != 255 {
            let v = lp[(off + j) * 8 + Int(r)]
            if v > -1e3 { s += Double(v) }
        }
        return s
    }

    /// the k likeliest spellings by the encoder alone, as reading indices (255 for literals and characters typed
    /// exactly); letters only: of each key's letters
    private func spellings(_ pos: ArraySlice<Pos>, _ lp: [Float], _ off: Int, _ k: Int, letters: Bool) -> [[UInt8]] {
        var beams: [(r: [UInt8], s: Double)] = [([], 0)]
        for (j, q) in pos.enumerated() {
            guard case .key(let kk, let sh) = q else {
                for b in beams.indices { beams[b].r.append(255) }
                continue
            }
            let ks = 2 * kk + (sh ? 1 : 0)
            let n = reads[ks].count
            let isLetter = letterReading[ks]
            var next: [(r: [UInt8], s: Double)] = []
            next.reserveCapacity(beams.count * n)
            for b in beams {
                for r in 0..<n where !letters || isLetter[r] {
                    next.append((b.r + [UInt8(r)], b.s + Double(lp[(off + j) * 8 + r])))
                }
            }
            let order = next.indices.sorted { next[$0].s != next[$1].s ? next[$0].s > next[$1].s : $0 < $1 }
            beams = order.prefix(k).map { next[$0] }
        }
        return beams.map { $0.r }
    }

    private func spelled(_ pos: ArraySlice<Pos>, _ r: [UInt8]) -> String {
        var s = ""
        for (q, ri) in zip(pos, r) {
            switch q {
            case .key(let k, let sh): s.append(reads[2 * k + (sh ? 1 : 0)][Int(ri)])
            case .lit(let c), .fixed(_, _, let c): s.append(c)
            case .space: s.append(" ")
            }
        }
        return s
    }

    /// phase1.piece_cands: the lexicon readings and the encoder's spellings, each with alpha * encoder score
    /// (+ gamma * doubt for spellings with words the lexicon lacks)
    private func pieceCands(_ keys: String, _ pos: ArraySlice<Pos>, _ lp: [Float], _ off: Int, letters: Bool) -> [Cand] {
        let p = params
        // letters only reads the same keys otherwise: its readings are kept apart
        let key = letters ? "\u{3}" + keys : keys
        let lex: [LexCand]
        if let c = lexCache[key] {
            lex = c ?? []
        } else {
            let c = lexCands(Array(pos), letters: letters)
            if lexCacheCount + (c?.count ?? 0) > lexCacheLimit {
                lexCache.removeAll()
                lexCacheCount = 0
            }
            lexCache[key] = c
            lexCacheCount += c?.count ?? 0
            lex = c ?? []
        }
        var out: [Cand] = []
        out.reserveCapacity(lex.count + p.k)
        var seen = Set<String>()
        var best = -Double.infinity
        for c in lex {
            let nn = nnScore(c.ridx, lp, off)
            best = max(best, nn)
            out.append(Cand(toks: c.toks, text: c.text, extra: p.alpha * nn))
            seen.insert(c.text)
        }
        let doubt = lex.isEmpty ? 0.0 : -best
        for r in spellings(pos, lp, off, p.k, letters: letters) {
            let x = spelled(pos, r)
            if seen.contains(x) { continue }
            let pcs = TinyText.findall(x)
            var bad = false
            for (a, b) in zip(pcs, pcs.dropFirst()) where b.alpha && a.text.count == 1 && noWordAfter.contains(a.text.first!) {
                bad = true
                break
            }
            if bad { continue }
            var toks: [Int32] = []
            var nOov = 0
            for (i, t) in pcs.enumerated() {
                var k = tokId(TinyText.lmToken(t, glued: i > 0))
                if t.alpha && !isWord(t.text.lowercased()) {
                    k = TinyLM.UNK
                    nOov += 1
                }
                toks.append(k)
            }
            out.append(Cand(toks: toks, text: x, extra: p.alpha * nnScore(r, lp, off) + p.gamma * (nOov > 0 ? doubt : 0)))
            seen.insert(x)
        }
        if out.isEmpty {
            let r = spellings(pos, lp, off, 1, letters: letters)[0]
            out = [Cand(toks: [TinyLM.UNK], text: spelled(pos, r), extra: p.alpha * nnScore(r, lp, off))]
        }
        return out
    }
}
