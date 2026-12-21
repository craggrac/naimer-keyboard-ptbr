// The PC's ten logical columns: QAZ, WSX, EDC, RFV, TGB, YHN, UJM, IK, OL, P. Every letter of a column is the
// same key for Naimer (the home-row key of that column on the PC); the QWERTY letters are what the iPhone shows.
import Foundation

enum NaimerColumns {
    static let count = 10
    // Mac key codes of the PC home row, one per column: a s d f g h j k l ;
    static let pcCodes: [UInt16] = [0, 1, 2, 3, 5, 4, 38, 40, 37, 41]
    // What the PC types when it lets a ten-key home-row key through unchanged.
    static let homeChars: [String] = ["a", "s", "d", "f", "g", "h", "j", "k", "l", ";"]

    // The three familiar QWERTY rows, with the logical column of each letter.
    static let letterRows: [[(letter: String, column: Int)]] = [
        [("q", 0), ("w", 1), ("e", 2), ("r", 3), ("t", 4), ("y", 5), ("u", 6), ("i", 7), ("o", 8), ("p", 9)],
        [("a", 0), ("s", 1), ("d", 2), ("f", 3), ("g", 4), ("h", 5), ("j", 6), ("k", 7), ("l", 8)],
        [("z", 0), ("x", 1), ("c", 2), ("v", 3), ("b", 4), ("n", 5), ("m", 6)],
    ]

    /// Each column's letters from the top row down, as the keyboard stacks them: q a z, w s x, … i k, o l, p.
    static let columnLetters: [[String]] = (0..<count).map { column in
        letterRows.compactMap { row in row.first { $0.column == column }?.letter }
    }

    // Accented letters, grouped exactly like the PC (é ê ç travel with d; ã with a; õ with o; ü with u).
    static let accentedLetters: [(letter: String, column: Int)] = [
        ("á", 0), ("à", 0), ("â", 0), ("ã", 0),
        ("é", 2), ("ê", 2), ("í", 7),
        ("ó", 8), ("ô", 8), ("õ", 8),
        ("ú", 6), ("ü", 6), ("ç", 2),
    ]

    /// The PC's punctuation on the keys of I K, O L and P (decoder/homerow/keymap.py COLUMNS and SHIFTED, the same as
    /// tiny/py/cols.py): the column it belongs to and the row whose empty place under K, L or P shows it while the
    /// columns are whole. Two marks of a row (/ and ') share that place, side by side.
    struct Mark: Equatable {
        let plain: Character
        let shifted: Character
        let column: Int
        let row: Int
    }

    static let marks: [Mark] = [
        Mark(plain: ",", shifted: "<", column: 7, row: 2),
        Mark(plain: ".", shifted: ">", column: 8, row: 2),
        Mark(plain: ";", shifted: ":", column: 9, row: 1),
        Mark(plain: "/", shifted: "?", column: 9, row: 2),
        Mark(plain: "'", shifted: "\"", column: 9, row: 2),
    ]

    /// The marks in the place of row `row` of `column`, left to right (none where a letter is).
    static func marks(column: Int, row: Int) -> [Mark] {
        marks.filter { $0.column == column && $0.row == row }
    }

    /// The column of a mark and whether it takes Shift (: ? " < >); nil for any other character.
    static func markColumn(for character: Character) -> (column: Int, shifted: Bool)? {
        for mark in marks {
            if mark.plain == character { return (mark.column, false) }
            if mark.shifted == character { return (mark.column, true) }
        }
        return nil
    }

    /// What a key of a column types with Shift: a letter's capital, a mark's shifted mark (, → <, / → ?, ' → ").
    static func shifted(_ text: String) -> String {
        if text.count == 1, let first = text.first, let mark = marks.first(where: { $0.plain == first }) {
            return String(mark.shifted)
        }
        return text.uppercased()
    }

    /// What a key of a column types without Shift: a letter in lower case, a shifted mark's plain one (? → /).
    static func unshifted(_ text: String) -> String {
        if text.count == 1, let first = text.first, let mark = marks.first(where: { $0.shifted == first }) {
            return String(mark.plain)
        }
        return text.lowercased()
    }

    static func column(for character: Character) -> Int? {
        switch character {
        case "q", "a", "z", "á", "à", "â", "ã": return 0
        case "w", "s", "x": return 1
        case "e", "d", "c", "é", "ê", "ç": return 2
        case "r", "f", "v": return 3
        case "t", "g", "b": return 4
        case "y", "h", "n": return 5
        case "u", "j", "m", "ú", "ü": return 6
        case "i", "k", "í": return 7
        case "o", "l", "ó", "ô", "õ": return 8
        case "p": return 9
        default: return nil
        }
    }

    /// The column sequence of a word, as digits 0-9 (hyphen is kept as a separator); nil if it has another character
    /// (the marks too: they are not part of a word).
    static func signature(for word: String) -> String? {
        let normalized = word.precomposedStringWithCanonicalMapping.lowercased()
        var out = String()
        out.reserveCapacity(normalized.count)
        var hasLetter = false
        for character in normalized {
            if character == "-" {
                out.append("-")
                continue
            }
            guard let column = column(for: character) else { return nil }
            hasLetter = true
            out.append(Character(UnicodeScalar(UInt8(48 + column))))
        }
        return hasLetter ? out : nil
    }
}
