// A stand-in for the tiny model's TinyDecoder (tiny/*.swift), with the same interface, for the protocol tests only
// (linux/tiny/test/run.sh) while the real module is not there: it reads each word of the compact keys as the word
// among a few common ones, your lines and the words of the context that its keys type, else as the keys' own letters.
// Its "model" is a file that starts with NAIMER-TINY-DOUBLE; any other file fails to load, as a damaged model would.
import Foundation

final class TinyDecoder {
    struct BadModel: Error {}
    private static let columns: [Character: String] = [
        "a": "qazáàâã", "s": "wsx", "e": "edcéêç", "t": "rfv", "g": "tgb",
        "y": "yhn", "n": "ujmúü", "i": "ik,í", "o": "ol.óôõ", "h": "p;/'",
    ]
    private static let shifted: [Character: Character] = [";": ":", "/": "?", "'": "\"", ",": "<", ".": ">"]
    private static let common = ["olá", "oi", "tudo", "bem", "vamos", "testar", "o", "teclado", "novo", "hoje", "lá", "que",
                                 "não", "é", "de", "para", "com", "um", "uma", "você", "eu", "isso", "está", "como", "sim",
                                 "agora", "depois", "casa", "dia", "e", "a"]
    private static let keyOf: [Character: Character] = {
        var m: [Character: Character] = [:]
        for (k, cs) in columns { for c in cs { m[c] = k } }
        return m
    }()

    init(modelURL: URL) throws {
        let d = try Data(contentsOf: modelURL)
        guard d.starts(with: Data("NAIMER-TINY-DOUBLE".utf8)) else { throw BadModel() }
    }

    private static func up(_ c: Character) -> Character {
        if let s = shifted[c] { return s }
        let u = c.uppercased()
        return u.count == 1 ? Character(u) : c
    }

    private static func code(_ w: String) -> String? {
        var s = ""
        for c in w.lowercased() {
            guard let k = keyOf[c] else { return nil }
            s.append(k)
        }
        return s
    }

    /// letters: no mark read from a key after a word (the ten keys), as the real decoder's letters only; a mark typed as
    /// it is stays
    func decode(_ keys: String, context: String, personal: [String], letters: Bool = false) -> String {
        var score: [String: Int] = [:]
        for (i, w) in Self.common.enumerated() { score[w, default: 0] += Self.common.count - i }
        for l in personal { for w in l.split(separator: " ") { score[String(w).lowercased(), default: 0] += 100 } }
        for w in context.split(whereSeparator: { $0 == " " || $0 == "\n" }) {
            let t = String(w).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ",.?:;!\""))
            score[t, default: 0] += 50
        }
        var byCode: [String: (String, Int)] = [:]
        for (w, n) in score {
            guard let c = Self.code(w) else { continue }
            if let b = byCode[c], b.1 > n || (b.1 == n && b.0 < w) { continue }
            byCode[c] = (w, n)
        }
        var out = ""
        for (n, token) in keys.split(separator: " ", omittingEmptySubsequences: false).enumerated() {
            if n > 0 { out.append(" ") }
            out += read(Array(token), byCode, letters: letters)
        }
        return out
    }

    /// with what each position may read (all 26 keys, one hand): each word the likeliest of the same words that fits,
    /// else each position's first character
    func decode(allowed: [[Character]], context: String, personal: [String]) -> String {
        var score: [String: Int] = [:]
        for (i, w) in Self.common.enumerated() { score[w, default: 0] += Self.common.count - i }
        for l in personal { for w in l.split(separator: " ") { score[String(w).lowercased(), default: 0] += 100 } }
        let ranked = score.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map { Array($0.key) }
        var out: [Character] = []
        var a = 0
        for b in 0...allowed.count where b == allowed.count || allowed[b] == [" "] {
            let piece = allowed[a..<b]
            let fits = ranked.lazy.compactMap { w -> [Character]? in
                guard w.count == piece.count else { return nil }
                var y: [Character] = []
                for (c, can) in zip(w, piece) {
                    if can.contains(c) { y.append(c) } else if can.contains(Self.up(c)) { y.append(Self.up(c)) } else { return nil }
                }
                return y
            }.first
            out += fits ?? piece.map { $0[0] }
            if b < allowed.count { out.append(" ") }
            a = b + 1
        }
        return String(out)
    }

    private func read(_ t: [Character], _ byCode: [String: (String, Int)], letters: Bool) -> String {
        func cased(_ w: String, _ keys: ArraySlice<Character>) -> String {
            String(zip(w, keys).map { c, k in k.isUppercase ? Self.up(c) : c })
        }
        let low = String(t.map { Character($0.lowercased()) })
        if let w = byCode[low] { return cased(w.0, t[...]) }
        // a word, then a mark typed as it is, or (not letters only) a punctuation key
        if t.count > 1, let w = byCode[String(low.dropLast())] {
            let k = t[t.count - 1]
            var last: Character?
            if Self.columns[Character(k.lowercased())] == nil {
                last = k
            } else if !letters {
                switch k {
                case "i": last = ","
                case "o": last = "."
                case "H": last = "?"
                case "h": last = ";"
                default: last = k
                }
            }
            if let last { return cased(w.0, t.dropLast()) + String(last) }
        }
        return String(t.map { k -> Character in
            guard Self.columns[Character(k.lowercased())] != nil else { return k }
            return k.isUppercase ? Self.up(Character(k.lowercased())) : k
        })
    }
}
