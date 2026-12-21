// beamab MODEL LINES.txt PERSONAL.txt: the beam's (TinyDecoder.best) answers and time on public text, for comparing two
// builds of tiny/*.swift (tests/beam/ab.sh): the same answers, line by line, and stats.beam.
//
// Each line of LINES is read as the ten keys (alone; with the line before as context and PERSONAL as the personal list;
// key by key, as typed), as all 26 keys and as one hand (TinyDecoder.decode(allowed:), linux/tiny/Allowed.swift); then
// synthetic beams of random readings (ties, unknown words, punctuation, empty pieces) go to best directly, with and
// without the personal list. stdout: one answer per line; stderr: {"mode": ms of stats.beam, ...}.
import Foundation

let argv = CommandLine.arguments
guard argv.count == 4 else {
    FileHandle.standardError.write("usage: beamab MODEL LINES.txt PERSONAL.txt\n".data(using: .utf8)!)
    exit(2)
}
func textLines(_ p: String) -> [String] {
    ((try? String(contentsOfFile: p, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        .filter { !$0.isEmpty && !$0.hasPrefix("#") }
}
let d = try! TinyDecoder(modelURL: URL(fileURLWithPath: argv[1]))
let lines = textLines(argv[2])
let pers = textLines(argv[3])
let keyOf = tinyKeyOf(d)

// all 26 keys: a letter's key reads it and its accented forms; one hand: also the forms of its mirror's letter
let accents: [Character: String] = ["a": "áàâã", "e": "éê", "i": "í", "o": "óôõ", "u": "úü", "c": "ç"]
var base: [Character: Character] = [:]
for (b, s) in accents { for c in s { base[c] = b } }
let mirror: [Character: Character] = {
    var m: [Character: Character] = [:]
    for (l, r) in zip(Array("qwertasdfgzxcvb"), Array("poiuylkjhgmnçvb")) { m[l] = r; m[r] = l }
    return m
}()
func forms(_ b: Character, upper: Bool) -> [Character] {
    let f = [b] + Array(accents[b] ?? "")
    return upper ? f.map { Character($0.uppercased()) } : f
}
func allowed(_ line: String, hand: Bool) -> [[Character]] {
    line.map { c -> [Character] in
        let low = Character(c.lowercased())
        guard low.isLetter, low.lowercased().count == 1 else { return [c] }
        let b = base[low] ?? low
        var a = forms(b, upper: c.isUppercase)
        if hand, let m = mirror[b], m != b { a += forms(m, upper: c.isUppercase) }
        return a.filter { keyOf[$0] != nil }.isEmpty ? [c] : a
    }
}

var spent: [(String, Double)] = []
func mode(_ name: String, _ body: () -> Void) {
    let b0 = d.stats.beam
    body()
    spent.append((name, d.stats.beam - b0))
}
var answers = ""
func say(_ s: String) {
    answers += s
    answers += "\n"
}

mode("ten") {
    for l in lines { say(d.decode(tinyCompact(l, keyOf: keyOf), context: "", personal: [])) }
}
mode("ten_ctx_personal") {
    for (i, l) in lines.enumerated() {
        say(d.decode(tinyCompact(l, keyOf: keyOf), context: i > 0 ? lines[i - 1] : "", personal: pers))
    }
}
mode("ten_keys") {
    for l in lines.prefix(12) {
        var prefix = ""
        for c in tinyCompact(l, keyOf: keyOf) {
            prefix.append(c)
            say(d.decode(prefix, context: "", personal: pers))
        }
    }
}
mode("26") {
    for (i, l) in lines.enumerated() {
        say(d.decode(allowed: allowed(l, hand: false), context: i > 0 ? lines[i - 1] : "", personal: pers))
    }
}
mode("one_hand") {
    for (i, l) in lines.enumerated() {
        say(d.decode(allowed: allowed(l, hand: true), context: i > 0 ? lines[i - 1] : "", personal: pers))
    }
}

// synthetic beams: random tokens (public words, punctuation, unknown, the personal list's new words), many ties
struct Rng {
    var s: UInt64
    mutating func next() -> UInt64 {
        s &+= 0x9e3779b97f4a7c15
        var z = s
        z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
        z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
        return z ^ (z >> 31)
    }
    mutating func int(_ n: Int) -> Int { Int(next() % UInt64(n)) }
}
let punctToks = Array(Set(d.punct.flatMap { $0.flatMap { [$0.plain, $0.glued] } })).sorted()
func synthetic(_ seed: UInt64, personal: [String]) {
    d.setPersonal(personal)
    var r = Rng(s: seed)
    // a small pool of words so that readings share tokens, as a piece's readings do (+ the personal list's own words)
    let pool: [Int32] = (0..<40).map { _ in Int32(4 + r.int(min(d.lm.V - 4, 3000))) }
        + Array(personal.flatMap(TinyText.lmTokens).map(d.tokId).filter { Int($0) >= d.lm.V }.prefix(5))
    func tok() -> Int32 {
        switch r.int(10) {
        case 0: return TinyLM.UNK
        case 1, 2: return punctToks[r.int(punctToks.count)]
        default: return pool[r.int(pool.count)]
        }
    }
    for _ in 0..<60 {
        let pieces = 1 + r.int(12)
        var all: [[TinyDecoder.Cand]] = []
        for _ in 0..<pieces {
            let C = r.int(10) == 0 ? 1 : 1 + r.int(260)
            all.append((0..<C).map { c in
                let n = r.int(12) == 0 ? 0 : 1 + r.int(4)
                // coarse extras: equal scores are common, their order decides
                return TinyDecoder.Cand(toks: (0..<n).map { _ in tok() }, text: "\(c)", extra: -Double(r.int(6)) * 0.5)
            })
        }
        say(d.best(all, line: r.int(2) == 0 ? "" : "eu acho que"))
    }
}
mode("synthetic") { synthetic(1, personal: []) }
mode("synthetic_personal") { synthetic(2, personal: pers) }

FileHandle.standardOutput.write(answers.data(using: .utf8)!)
let out = spent.map { String(format: "\"%@\": %.3f", $0.0, $0.1) }.joined(separator: ", ")
FileHandle.standardError.write("{\(out)}\n".data(using: .utf8)!)
