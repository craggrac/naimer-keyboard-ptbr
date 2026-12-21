// The PC's ten logical columns: QAZ, WSX, EDC, RFV, TGB, YHN, UJM, IK, OL, P. Every letter of a column is the
// same key for Naimer (the home-row key of that column on the PC); the QWERTY letters are what the iPhone shows.
import Foundation

enum NaimerColumns {
    static let count = 10
    // Mac key codes of the PC home row, one per column: a s d f g h j k l ;
    static let pcCodes: [UInt16] = [0, 1, 2, 3, 5, 4, 38, 40, 37, 41]
    // What the phone types for a column's key the PC lets through unchanged: its home-row key's letter, and p for the
    // PC's ; key (a column types only letters).
    static let homeLetters: [String] = ["a", "s", "d", "f", "g", "h", "j", "k", "l", "p"]
    /// The marks on the PC's ten keys (, . on I K and O L; ; / ' on P; with Shift < > : ? "): a column never types one,
    /// only the 123 plane does, exactly.
    static let marks: Set<Character> = [",", ".", ";", "/", "'", "<", ">", ":", "?", "\""]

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

    /// The column sequence of a word, as digits 0-9 (hyphen is kept as a separator); nil if it has another character.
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
