// Reading with what each position may read, for the keys other than the ten (linux/tiny/Bridge.swift): all 26 keys
// (each its own letter, and in Portuguese its accented forms) and one hand's keys (each key also its mirror on the other
// half), as naimer-core's own maps give them. The ten keys keep TinyDecoder.decode, untouched.
//
// A position whose characters all lie in one of the model's ten columns is read by the encoder as that key, its readings
// kept to those characters; one whose characters lie in two columns (one hand: a key and its mirror) is not given to the
// encoder, and is read by the word lists (yours and the public one) and the trigrams alone.
import Foundation

extension TinyDecoder {
    struct Slot {
        enum Kind: Equatable { case space, lit(Character), key }
        let kind: Kind
        let allowed: [Character]
        /// the encoder's input when every character is one column's (2 * column + shift), else nil
        let ks: Int?
        /// the columns the characters lie in, as the lexicon's codes spell them
        let columns: [Int]
    }

    /// longest run of two-column keys looked up as words: 2^12 codes
    static let codeLimit = 4096
    /// what the encoder is given for a key whose characters lie in two columns: a character no column or literal has
    static let twoColumns: Character = "\u{E000}"

    func slot(_ given: [Character]) -> Slot {
        if given == [" "] { return Slot(kind: .space, allowed: given, ks: nil, columns: []) }
        let a = given.filter { keyOf[$0] != nil }
        if a.isEmpty { return Slot(kind: .lit(given[0]), allowed: [given[0]], ks: nil, columns: []) }
        var cols: [Int] = []
        var shifted = true
        for c in a {
            let k = keyOf[c]!
            if !cols.contains(k.0) { cols.append(k.0) }
            if !k.1 { shifted = false }
        }
        return Slot(kind: .key, allowed: a, ks: cols.count == 1 ? 2 * cols[0] + (shifted ? 1 : 0) : nil, columns: cols)
    }

    /// the reading of a line whose position i may read only allowed[i] ([" "]: a space; one character: it stands), one
    /// Character a position. context and personal as in decode.
    func decode(allowed: [[Character]], context: String, personal: [String]) -> String {
        setPersonal(personal)
        let slots = allowed.map(slot)
        guard slots.contains(where: { $0.allowed.count > 1 }) else { return String(slots.map { $0.allowed[0] }) }
        let line = lastLine(context)
        let kp: [Pos] = slots.map { s in
            switch s.kind {
            case .space: return .space
            case .lit(let c): return .lit(c)
            case .key: return s.ks.map { .key($0 / 2, $0 % 2 == 1) } ?? .lit(Self.twoColumns)
            }
        }
        let (S, c0) = encoderInput(kp, line)
        let lp = netLogp(S.map(inputId), isSpace: S.map { $0 == .space }, c0: c0)
        var all: [[Cand]] = []
        var o = 0
        for j in 0...slots.count where j == slots.count || slots[j].kind == .space {
            all.append(allowedCands(slots[o..<j], lp, o))
            o = j + 1
        }
        return best(all, line: line)
    }

    /// pieceCands with what each position may read
    private func allowedCands(_ piece: ArraySlice<Slot>, _ lp: [Float], _ off: Int) -> [Cand] {
        let p = params
        let key = "\u{2}" + piece.map { String($0.allowed) }.joined(separator: "\u{1}")
        let lex: [LexCand]
        if let c = lexCache[key] {
            lex = c ?? []
        } else {
            let c = allowedLex(Array(piece))
            if lexCacheCount + (c?.count ?? 0) > lexCacheLimit {
                lexCache.removeAll()
                lexCacheCount = 0
            }
            lexCache[key] = c
            lexCacheCount += c?.count ?? 0
            lex = c ?? []
        }
        var out: [Cand] = []
        var seen = Set<String>()
        var best = -Double.infinity
        for c in lex where seen.insert(c.text).inserted {
            let nn = nnScore(c.ridx, lp, off)
            best = max(best, nn)
            out.append(Cand(toks: c.toks, text: c.text, extra: p.alpha * nn))
        }
        let doubt = lex.isEmpty ? 0.0 : -best
        for (x, r) in allowedSpellings(piece, lp, off, p.k) where !seen.contains(x) {
            let pcs = TinyText.findall(x)
            if zip(pcs, pcs.dropFirst()).contains(where: { a, b in
                b.alpha && a.text.count == 1 && noWordAfter.contains(a.text.first!)
            }) { continue }
            var toks: [Int32] = []
            var oov = false
            for (i, t) in pcs.enumerated() {
                var k = tokId(TinyText.lmToken(t, glued: i > 0))
                if t.alpha && !isWord(t.text.lowercased()) {
                    k = TinyLM.UNK
                    oov = true
                }
                toks.append(k)
            }
            out.append(Cand(toks: toks, text: x, extra: p.alpha * nnScore(r, lp, off) + p.gamma * (oov ? doubt : 0)))
            seen.insert(x)
        }
        if out.isEmpty {
            let (x, r) = allowedSpellings(piece, lp, off, 1)[0]
            out = [Cand(toks: [TinyLM.UNK], text: x, extra: p.alpha * nnScore(r, lp, off))]
        }
        return out
    }

    /// the k likeliest spellings by the encoder alone; a two-column key keeps its first character (its own letter)
    private func allowedSpellings(_ piece: ArraySlice<Slot>, _ lp: [Float], _ off: Int, _ k: Int)
        -> [(text: String, ridx: [UInt8])] {
        var beams: [(t: [Character], r: [UInt8], s: Double)] = [([], [], 0)]
        for (j, q) in piece.enumerated() {
            var opts: [(c: Character, r: UInt8, s: Double)] = []
            if let ks = q.ks {
                for c in q.allowed { if let r = readIndex[ks][c] { opts.append((c, r, Double(lp[(off + j) * 8 + Int(r)]))) } }
            }
            if opts.isEmpty { opts = [(q.allowed[0], 255, 0)] }
            var next: [(t: [Character], r: [UInt8], s: Double)] = []
            next.reserveCapacity(beams.count * opts.count)
            for b in beams { for o in opts { next.append((b.t + [o.c], b.r + [o.r], b.s + o.s)) } }
            let order = next.indices.sorted { next[$0].s != next[$1].s ? next[$0].s > next[$1].s : $0 < $1 }
            beams = order.prefix(k).map { next[$0] }
        }
        return beams.map { (String($0.t), $0.r) }
    }

    /// lexCands with what each position may read: a word's every letter one its position reads, its codes all those of
    /// the columns each position's characters lie in
    private func allowedLex(_ pos: [Slot]) -> [LexCand]? {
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
            if case .lit = pos[i].kind {
                var j = i
                var lit = ""
                while j < L, case .lit(let c) = pos[j].kind { lit.append(c); j += 1 }
                var t2 = toks
                for (n, t) in TinyText.findall(lit).enumerated() {
                    t2.append(tokId(TinyText.lmToken(t, glued: i > 0 || n > 0)))
                }
                rec(j, .lit, t2, text + lit, ridx + [UInt8](repeating: 255, count: j - i), score)
                return
            }
            for c in pos[i].allowed where !c.isLetter {
                guard let k = keyOf[c] else { continue }
                let ks = 2 * k.0 + (k.1 ? 1 : 0)
                guard let q = punct[ks].first(where: { $0.ch == c }) else { continue }
                let tk = i > 0 ? q.glued : q.plain
                rec(i + 1, .punct(c), toks + [tk], text + String(c), ridx + [pos[i].ks == ks ? q.r : 255], score + logp1(tk))
            }
            switch prev {
            case .word: return
            case .punct(let c) where noWordAfter.contains(c): return
            default: break
            }
            var codes: [UInt64] = [TinyText.fnvStart]
            for j in (i + 1)...L {
                let s = pos[j - 1]
                guard s.kind == .key, codes.count * s.columns.count <= Self.codeLimit else { break }
                codes = codes.flatMap { h in s.columns.map { TinyText.fnv(h, keyLetters[$0].asciiValue!) } }
                for h in codes {
                    for w in lookup(h) {
                        let wt = Array(wordText(w))
                        guard wt.count == j - i else { continue }
                        var cased = ""
                        var ri = ridx
                        var ok = true
                        for (n, c) in wt.enumerated() {
                            let a = pos[i + n].allowed
                            guard let cc = a.contains(c) ? c : upper[c].flatMap({ a.contains($0) ? $0 : nil }) else {
                                ok = false
                                break
                            }
                            cased.append(cc)
                            ri.append(pos[i + n].ks.flatMap { readIndex[$0][cc] } ?? 255)
                        }
                        if ok { rec(j, .word, toks + [w], text + cased, ri, score + logp1(w)) }
                    }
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
}
