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

/// What each key of a request reads, by the name naimer-core gives it: the ten columns above, or one of naimer-core's
/// own maps (linux/core/KeyMaps.swift: all 26 keys, or one hand's 15 keys, each also its mirror on the other half).
struct NKMap {
    let plain: [Character: [Character]]
    let shifted: [Character: [Character]]
    let caps: [Character: [Character]]
    let keyOf: [Character: Character]
    /// the ten keys, read by the model as they are
    let ten: Bool

    static let tenKeys = NKMap(plain: NKKeys.plainReads, shifted: NKKeys.shiftReads, caps: NKKeys.capsReads,
                               keyOf: NKKeys.keyOf, ten: true)
    // one hand typing alone for a while within the ten keys (the requests' "hands"), as naimer-core's HandAlone.map
    static let left = NKMap(KeyMap.linux(hand: Hand.left.rawValue))
    static let right = NKMap(KeyMap.linux(hand: Hand.right.rawValue))

    init(plain: [Character: [Character]], shifted: [Character: [Character]], caps: [Character: [Character]],
         keyOf: [Character: Character], ten: Bool) {
        self.plain = plain
        self.shifted = shifted
        self.caps = caps
        self.keyOf = keyOf
        self.ten = ten
    }

    /// naimer-core's map: without Shift what it takes unshifted (one hand: its marks' shifted forms too), with Shift
    /// and with Caps Lock its sets for them
    init(_ m: KeyMap) {
        self.init(plain: m.unshifted.mapValues(Array.init), shifted: m.shiftedColumns.mapValues(Array.init),
                  caps: m.capsColumns.mapValues(Array.init), keyOf: m.keyOf, ten: false)
    }

    /// the keys for HOMEROW_HAND as naimer-core sets it (left, right, all; anything else: the ten keys)
    static func forHand(_ setting: String?) -> NKMap {
        guard let h = Hand(setting: setting) else { return tenKeys }
        return NKMap(KeyMap.linux(hand: h.rawValue))
    }
}
