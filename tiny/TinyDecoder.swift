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

    private var personalLines: [String] = []
    private var personalCounts = TinyPersonal.Counts()
    private var personal: TinyPersonal?
    /// readings of the pieces seen, by their keys; at most lexCacheLimit readings in all (~150 bytes each)
    var lexCache: [String: [LexCand]?] = [:]
    var lexCacheCount = 0
    let lexCacheLimit = 20000
    private var runCache: [RunKey: [Float]] = [:]
    private var last: (keys: String, context: String, out: String)?

    /// time spent so far (ms): the encoder, the readings of the pieces, the beam, rebuilding the personal n-gram
    struct Stats { var net = 0.0, cands = 0.0, beam = 0.0, personal = 0.0, calls = 0 }
    private(set) var stats = Stats()

    @inline(__always)
    private func ms() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }

    /// keep the encoder's weights expanded to Float32 in memory (fastest; 4 bytes per weight) or int8 in the mapped
    /// file, expanded per matrix product (about 1/4 of the memory, a little slower). Read when a decoder is made; by
    /// default expanded everywhere but on iOS, whose keyboard extensions have a tight memory limit.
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

    init(modelURL: URL) throws {
        file = try TinyFile(url: modelURL)
        lm = try TinyLM(file: file)
        params = TinyParams(file.meta["decode"] as? [String: Any] ?? [:])
        keyLetters = Array(try file.string("keys"))
        guard keyLetters.count == 10, let rs = file.meta["reads"] as? [String], rs.count == 20,
              let ko = file.meta["key_of"] as? [String: [NSNumber]], let up = file.meta["upper"] as? [String: String]
        else { throw TinyError.badFormat("column tables") }
        reads = rs.map(Array.init)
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
        setPersonal(personal)
        if let l = last, l.keys == keys, l.context == context { return l.out }
        let out = run(keys, context: context)
        last = (keys, context, out)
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
            personalCounts.add(lines, lm: lm)
        } else {
            personalCounts.add(lines[n...], lm: lm)
        }
        personalLines = lines
        personal = lines.isEmpty ? nil : TinyPersonal(counts: personalCounts, lm: lm, code: { [keyOf, keyLetters] w in
            var s = ""
            for c in w {
                guard let k = keyOf[c] else { return nil }
                s.append(keyLetters[k.0])
            }
            return s
        })
        lexCache.removeAll()
        lexCacheCount = 0
        last = nil
    }

    private func keyPositions(_ keys: [Character]) -> [Pos] {
        keys.map { ch in
            if ch == " " { return .space }
            if let i = keyLetters.firstIndex(of: ch) { return .key(i, false) }
            if ch.isUppercase, ch.lowercased().count == 1, let i = keyLetters.firstIndex(of: Character(ch.lowercased())) {
                return .key(i, true)
            }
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
        case .key(let k, let s): return UInt8(2 + 2 * k + (s ? 1 : 0))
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

    private func run(_ keys: String, context: String) -> String {
        let kc = Array(keys)
        let kp = keyPositions(kc)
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
        let all = pieces.map { pieceCands(String(kc[$0.off..<($0.off + $0.pos.count)]), $0.pos, lp, $0.off) }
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
        let lam = p.lam
        let P = personal
        for cs in all {
            let H = A.count, C = cs.count
            var sc = [Double](repeating: 0, count: H * C)
            var na = [Int32](repeating: 0, count: H * C), nb = na
            for h in 0..<H {
                let a0 = A[h], b0 = B[h]
                let ctx0 = lm.triContext(a0, b0)
                let pc0 = P?.context(a0, b0)
                for c in 0..<C {
                    var s = S0[h] + cs[c].extra
                    var a = a0, b = b0
                    for (t, w) in cs[c].toks.enumerated() {
                        if w == TinyLM.UNK {
                            s += p.oov
                        } else {
                            var pr = lm.prob(ctx: t == 0 ? ctx0 : lm.triContext(a, b), b, w)
                            if let P = P {
                                let pp = P.prob(t == 0 ? pc0! : P.context(a, b), w, p1: P.p1(w, pub: lm.p1(w)))
                                pr = (1 - lam) * pr + lam * pp
                            }
                            s += log(max(pr, 1e-30))
                        }
                        a = b
                        b = w
                    }
                    let i = h * C + c
                    sc[i] = s
                    na[i] = a
                    nb[i] = b
                }
            }
            let order = (0..<(H * C)).sorted { sc[$0] != sc[$1] ? sc[$0] > sc[$1] : $0 < $1 }
            var seen = Set<UInt64>()
            var keep: [Int] = []
            for i in order {
                if seen.insert(UInt64(UInt32(na[i])) << 32 | UInt64(UInt32(nb[i]))).inserted {
                    keep.append(i)
                    if keep.count == p.beam { break }
                }
            }
            A = keep.map { na[$0] }
            B = keep.map { nb[$0] }
            S0 = keep.map { sc[$0] }
            back.append(keep.map { ($0 / C, $0 % C) })
        }
        var best = 0
        var bestS = -Double.infinity
        for h in 0..<A.count {
            var pr = lm.prob(ctx: lm.triContext(A[h], B[h]), B[h], TinyLM.EOS)
            if let P = P {
                pr = (1 - lam) * pr + lam * P.prob(P.context(A[h], B[h]), TinyLM.EOS, p1: P.p1(TinyLM.EOS, pub: lm.p1(TinyLM.EOS)))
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
        lm.id(t) ?? personal?.id(t) ?? TinyLM.UNK
    }

    func isWord(_ w: String) -> Bool {
        if let i = lm.id(w), lm.isLex(i) { return true }
        return personal?.words.contains(w) ?? false
    }

    @inline(__always)
    func logp1(_ i: Int32) -> Double {
        let pu = lm.p1(i)
        if let P = personal { return log((1 - params.lam) * pu + params.lam * P.p1(i, pub: pu)) }
        return log(pu)
    }

    func wordText(_ i: Int32) -> String {
        Int(i) < lm.V ? lm.word(i) : personal!.newWords[Int(i) - lm.V]
    }

    /// lexicon words of a code: the personal ones first, then the public ones, per_word at most
    func lookup(_ h: UInt64) -> [Int32] {
        let pub = lm.lexicon(hash: h)
        let n = params.perWord
        guard let mine = personal?.lexicon[h], !mine.isEmpty else { return pub.prefix(n).map { Int32($0) } }
        var out = Array(mine.prefix(n))
        let s = Set(mine)
        for i in pub where out.count < n && !s.contains(Int32(i)) { out.append(Int32(i)) }
        return out
    }

    /// decode.candidates: the readings of a piece by words, punctuation and literals, the cap likeliest by unigram;
    /// nil if none
    private func lexCands(_ pos: [Pos]) -> [LexCand]? {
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
            if case .lit = pos[i] {
                var j = i
                var lit = ""
                while j < L, case .lit(let c) = pos[j] { lit.append(c); j += 1 }
                var t2 = toks
                for (n, t) in TinyText.findall(lit).enumerated() {
                    t2.append(tokId(TinyText.lmToken(t, glued: i > 0 || n > 0)))
                }
                rec(j, .lit, t2, text + lit, ridx + [UInt8](repeating: 255, count: j - i), score)
                return
            }
            guard case .key(let k, let sh) = pos[i] else { return }
            let ks = 2 * k + (sh ? 1 : 0)
            for q in punct[ks] {
                let tk = i > 0 ? q.glued : q.plain
                rec(i + 1, .punct(q.ch), toks + [tk], text + String(q.ch), ridx + [q.r], score + logp1(tk))
            }
            switch prev {
            case .word: return
            case .punct(let c) where noWordAfter.contains(c): return
            default: break
            }
            var h = TinyText.fnvStart
            for j in (i + 1)...L {
                guard case .key(let kj, _) = pos[j - 1] else { break }
                h = TinyText.fnv(h, keyLetters[kj].asciiValue!)
                for w in lookup(h) {
                    let wt = Array(wordText(w))
                    guard wt.count == j - i else { continue }
                    var cased = ""
                    var ri = ridx
                    var ok = true
                    for (n, c) in wt.enumerated() {
                        guard case .key(let kk, let ss) = pos[i + n] else { ok = false; break }
                        let cc = ss ? (upper[c] ?? c) : c
                        cased.append(cc)
                        ri.append(readIndex[2 * kk + (ss ? 1 : 0)][cc] ?? 255)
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

    /// the k likeliest spellings by the encoder alone, as reading indices (255 for literals)
    private func spellings(_ pos: ArraySlice<Pos>, _ lp: [Float], _ off: Int, _ k: Int) -> [[UInt8]] {
        var beams: [(r: [UInt8], s: Double)] = [([], 0)]
        for (j, q) in pos.enumerated() {
            guard case .key(let kk, let sh) = q else {
                for b in beams.indices { beams[b].r.append(255) }
                continue
            }
            let n = reads[2 * kk + (sh ? 1 : 0)].count
            var next: [(r: [UInt8], s: Double)] = []
            next.reserveCapacity(beams.count * n)
            for b in beams {
                for r in 0..<n { next.append((b.r + [UInt8(r)], b.s + Double(lp[(off + j) * 8 + r]))) }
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
            case .lit(let c): s.append(c)
            case .space: s.append(" ")
            }
        }
        return s
    }

    /// phase1.piece_cands: the lexicon readings and the encoder's spellings, each with alpha * encoder score
    /// (+ gamma * doubt for spellings with words the lexicon lacks)
    private func pieceCands(_ key: String, _ pos: ArraySlice<Pos>, _ lp: [Float], _ off: Int) -> [Cand] {
        let p = params
        let lex: [LexCand]
        if let c = lexCache[key] {
            lex = c ?? []
        } else {
            let c = lexCands(Array(pos))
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
        for r in spellings(pos, lp, off, p.k) {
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
            let r = spellings(pos, lp, off, 1)[0]
            out = [Cand(toks: [TinyLM.UNK], text: spelled(pos, r), extra: p.alpha * nnScore(r, lp, off))]
        }
        return out
    }
}
