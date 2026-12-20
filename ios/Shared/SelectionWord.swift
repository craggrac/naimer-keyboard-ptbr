// What the host app has selected: a single word inside optional surrounding punctuation or spaces. Replacing the
// selection keeps the surrounding characters and only changes the word, and keeps the selected word's capitalisation.
import Foundation

struct SelectionWord: Equatable {
    let full: String
    let prefix: String
    let token: String
    let suffix: String
    let signature: String

    static func parse(_ selected: String) -> SelectionWord? {
        let characters = Array(selected)
        var start = 0
        while start < characters.count, !isWordCharacter(characters[start]) { start += 1 }
        var end = characters.count
        while end > start, !isWordCharacter(characters[end - 1]) { end -= 1 }
        guard start < end else { return nil }
        let token = String(characters[start..<end])
        guard let signature = NaimerColumns.signature(for: token) else { return nil }
        let prefix = String(characters[0..<start])
        let suffix = String(characters[end...])
        return SelectionWord(full: selected, prefix: prefix, token: token, suffix: suffix, signature: signature)
    }

    /// Text inserted when the first literal is typed over the selection: keeps prefix/suffix around it.
    func replacingToken(with literal: String) -> String {
        prefix + literal + suffix
    }

    /// UTF-16 units the cursor must move back after insertion to stay before the suffix.
    var cursorOffsetBeforeSuffix: Int {
        suffix.utf16.count
    }

    static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character == "-"
    }

    /// Write a dictionary candidate in the same case as the selected word.
    static func styled(_ candidate: String, like token: String) -> String {
        let letters = token.filter { $0.isLetter }
        if !letters.isEmpty, letters == letters.uppercased(), letters != letters.lowercased() {
            return candidate.uppercased()
        }
        if let first = token.first, first.isUppercase {
            return candidate.prefix(1).uppercased() + candidate.dropFirst()
        }
        return candidate
    }
}
