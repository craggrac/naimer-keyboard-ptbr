// The beam (TinyDecoder.best) against the plain algorithm it computes (tiny/py/ref.py's): every hypothesis times every
// reading scored token by token, all sorted (ties: the earlier hypothesis * readings + reading), the first beam of
// distinct last two tokens kept. On random beams: ties, unknown words, punctuation, readings of 0 to 5 tokens, with and
// without the personal list, beams of 32, 1, 2 and 0 (no limit); then beams of exact ties between different last two
// tokens (only unknown words and empty readings, whole-number scores), where the order of equal scores decides what is
// kept. Each failed check is one message; [] means all passed.

import Foundation

func tinyReferenceBest(_ d: TinyDecoder, _ all: [[TinyDecoder.Cand]], line: String) -> String {
    let p = d.params, lm = d.lm, P = d.personal, lam = p.lam
    let ht = TinyText.lmTokens(line).suffix(2).map(d.tokId)
    var A: [Int32] = [ht.count == 2 ? ht[0] : TinyLM.BOS]
    var B: [Int32] = [ht.last ?? TinyLM.BOS]
    var S0: [Double] = [0]
    var back: [[(parent: Int, cand: Int)]] = []
    for cs in all {
        let H = A.count, C = cs.count
        var sc = [Double](repeating: 0, count: H * C)
        var na = [Int32](repeating: 0, count: H * C), nb = na
        for h in 0..<H {
            for c in 0..<C {
                var s = S0[h] + cs[c].extra
                var a = A[h], b = B[h]
                for w in cs[c].toks {
                    if w == TinyLM.UNK {
                        s += p.oov
                    } else {
                        var pr = lm.prob(ctx: lm.triContext(a, b), b, w)
                        if let P = P {
                            pr = (1 - lam) * pr + lam * P.prob(P.context(a, b), w, p1: P.p1(w, pub: lm.p1(w)))
                        }
                        s += log(max(pr, 1e-30))
                    }
                    (a, b) = (b, w)
                }
                sc[h * C + c] = s
                na[h * C + c] = a
                nb[h * C + c] = b
            }
        }
        let order = (0..<(H * C)).sorted { sc[$0] != sc[$1] ? sc[$0] > sc[$1] : $0 < $1 }
        var seen = Set<UInt64>()
        var keep: [Int] = []
        for i in order where seen.insert(UInt64(UInt32(na[i])) << 32 | UInt64(UInt32(nb[i]))).inserted {
            keep.append(i)
            if keep.count == p.beam { break }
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

func tinyBeamChecks(modelURL: URL) -> [String] {
    var fails: [String] = []
    let d: TinyDecoder
    do {
        d = try TinyDecoder(modelURL: modelURL)
    } catch {
        return ["load: \(error)"]
    }
    var s: UInt64 = 12345
    func rnd(_ n: Int) -> Int {
        s = s &* 6364136223846793005 &+ 1442695040888963407
        return Int((s >> 33) % UInt64(n))
    }
    let punct = Array(Set(d.punct.flatMap { $0.flatMap { [$0.plain, $0.glued] } })).sorted()
    let pers = ["oq vc acha disso", "vc viu oq ele falou", "rodei o wasm no QA de novo", "o wasm ficou rapido, ne?"]
    let saved = d.params
    for (round, beam) in [32, 32, 1, 2, 0].enumerated() {
        d.setPersonal(round % 2 == 1 ? pers : [])
        var p = saved
        p.beam = beam
        d.params = p
        let mine = d.personal.map { P in pers.flatMap(TinyText.lmTokens).compactMap(P.id) } ?? []
        let pool: [Int32] = (0..<12).map { _ in Int32(4 + rnd(2000)) } + mine
        func tok() -> Int32 {
            switch rnd(8) {
            case 0: return TinyLM.UNK
            case 1, 2: return punct[rnd(punct.count)]
            default: return pool[rnd(pool.count)]
            }
        }
        for _ in 0..<(beam == 0 ? 4 : 30) {
            let all: [[TinyDecoder.Cand]] = (0..<(1 + rnd(6))).map { _ in
                (0..<(1 + rnd(beam == 0 ? 12 : 90))).map { c in
                    TinyDecoder.Cand(toks: (0..<rnd(6)).map { _ in tok() }, text: "\(c)", extra: -Double(rnd(4)) * 0.25)
                }
            }
            let line = ["", "eu acho que", "vc viu"][rnd(3)]
            let got = d.best(all, line: line), want = tinyReferenceBest(d, all, line: line)
            if got != want { fails.append("beam \(beam), round \(round): \(got) != \(want)") }
        }
    }
    // oov -1 and whole extras: every score is a small whole number, the same for many (a, b), at the beam's edge too
    d.setPersonal([])
    for beam in [1, 2, 3, 0] {
        var p = saved
        p.beam = beam
        p.oov = -1
        d.params = p
        for _ in 0..<60 {
            let all: [[TinyDecoder.Cand]] = (0..<(1 + rnd(6))).map { _ in
                (0..<(1 + rnd(8))).map { c in
                    TinyDecoder.Cand(toks: [Int32](repeating: TinyLM.UNK, count: rnd(3)), text: "\(c)",
                                     extra: -Double(rnd(3)))
                }
            }
            let line = ["", "eu acho que", "vc viu"][rnd(3)]
            let got = d.best(all, line: line), want = tinyReferenceBest(d, all, line: line)
            if got != want { fails.append("ties, beam \(beam): \(got) != \(want)") }
        }
    }
    d.params = saved
    return fails
}
