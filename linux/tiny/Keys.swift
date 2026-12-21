// The ten columns of the Portuguese keyboard on QWERTY, as the tiny model reads them (research/tiny/cols.py): each key
// named by its home key, each accented letter one more reading of its letter's column, and the shifted symbols of the
// columns that hold punctuation. Names start with NK so they never meet the model's own (tiny/*.swift).
import Foundation

enum NKKeys {
    static let home: String = "asetgynioh"
    static let homeSet: Set<Character> = Set(home)
    static let columns: [Character: String] = [
        "a": "qazáàâã", "s": "wsx", "e": "edcéêç", "t": "rfv", "g": "tgb",
        "y": "yhn", "n": "ujmúü", "i": "ik,í", "o": "ol.óôõ", "h": "p;/'",
    ]
    // a shifted symbol and the key's own character under it
    static let shiftedBase: [Character: Character] = [":": ";", "?": "/", "\"": "'", "<": ",", ">": "."]
    static let shiftOf: [Character: Character] = Dictionary(uniqueKeysWithValues: shiftedBase.map { ($0.value, $0.key) })

    static let keyOf: [Character: Character] = {
        var m: [Character: Character] = [:]
        for (k, chars) in columns {
            for c in chars {
                m[c] = k
                if c.isLetter { m[upper(c)] = k }
            }
        }
        for (s, b) in shiftedBase { m[s] = m[b] }
        return m
    }()

    // what a key reads as without Shift, and with it (capitals and the shifted symbols)
    static let plainReads: [Character: [Character]] = columns.mapValues { Array($0) }
    static let shiftReads: [Character: [Character]] = columns.mapValues { chars in
        chars.map { $0.isLetter ? upper($0) : shiftOf[$0] ?? $0 }
    }
    // with Caps Lock: capitals, and the punctuation as it is
    static let capsReads: [Character: [Character]] = columns.mapValues { chars in chars.map { $0.isLetter ? upper($0) : $0 } }

    static func upper(_ c: Character) -> Character {
        let u = c.uppercased()
        return u.count == 1 ? Character(u) : c
    }

    static func lower(_ c: Character) -> Character {
        let l = c.lowercased()
        return l.count == 1 ? Character(l) : c
    }

    static func isShifted(_ c: Character) -> Bool { shiftedBase[c] != nil || (c.isLetter && c.isUppercase) }
    static func shift(_ c: Character) -> Character { shiftOf[c] ?? upper(c) }
    static func unshift(_ c: Character) -> Character { shiftedBase[c] ?? lower(c) }

    /// the column string of a word (a character on no column stands as itself), case and Shift set aside
    static func code<S: Sequence>(_ word: S) -> String where S.Element == Character {
        String(word.map { keyOf[$0] ?? $0 })
    }

    /// the compact keys that type `text` (cols.compact): a key as its home-key letter, upper case when shifted
    static func compact(_ text: String) -> String {
        String(text.map { c -> Character in
            guard let k = keyOf[c] else { return c }
            return isShifted(c) ? upper(k) : k
        })
    }

    /// `c`, or the form of it `allowed` holds (its capital, its unshifted form...), else nil
    static func fit(_ c: Character, _ allowed: [Character]) -> Character? {
        if allowed.contains(c) { return c }
        for x in [shift(c), unshift(c), upper(c), lower(c)] where allowed.contains(x) { return x }
        return nil
    }
}
