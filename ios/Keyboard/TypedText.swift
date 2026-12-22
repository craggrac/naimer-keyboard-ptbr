// The text around the typo corrector: which word a key closes and whether it may be corrected at all, and the PC's line
// with the words corrected in the field but not on the PC.
import Foundation

/// The word that a space, a mark or return closes, if it is one a slip may be corrected in; or the one being typed.
struct ClosedWord: Equatable {
    /// Where it is in the text before the closer (or the cursor).
    let range: Range<Int>
    /// Its columns, as NaimerColumns.signature writes them.
    let signature: [UInt8]

    /// Marks that end a word. The others (. / : @ - ' and so on) may go on into an address or a number: the word before
    /// them is looked at when a space or return follows.
    private static let closers: Set<Character> = [" ", "\n", ",", "!", "?", ";", ")", "\"", "…"]
    /// Marks between a word and what closes it.
    private static let after: Set<Character> = [",", ".", "!", "?", ";", ":", ")", "\"", "…"]
    /// Marks before a word, or between it and another one with no space.
    private static let before: Set<Character> = [",", "!", "?", ";", "(", ")", "\"", "…"]
    private static let sentenceEnds: Set<Character> = [".", "!", "?", "…"]

    static func closes(_ character: Character) -> Bool { closers.contains(character) }

    /// The word at the end of `text`, typed from `floor` on: nil when it began before that, when it is part of an
    /// address, a tag, a number or a compound, or when its capitals make it a name or initials.
    init?(endOf text: [Character], from floor: Int) {
        var end = text.count
        while end > 0, Self.after.contains(text[end - 1]) { end -= 1 }
        self.init(endingAt: end, of: text, from: floor)
        guard !text[range].dropFirst().contains(where: \.isUppercase),
              !text[range.lowerBound].isUppercase || Self.beginsSentence(text, at: range.lowerBound) else { return nil }
    }

    /// The same for a word still open, `text` ending in its last letter, whatever its capitals.
    init?(openAt text: [Character], from floor: Int) {
        self.init(endingAt: text.count, of: text, from: floor)
    }

    private init?(endingAt end: Int, of text: [Character], from floor: Int) {
        var start = end
        while start > 0, text[start - 1].isLetter { start -= 1 }
        guard start < end, start >= floor else { return nil }
        var at = start
        while at > 0, !text[at - 1].isWhitespace {
            guard text[at - 1].isLetter || Self.before.contains(text[at - 1]) else { return nil }
            at -= 1
        }
        guard let signature = NaimerColumns.signature(for: String(text[start..<end])),
              signature.utf8.count == end - start else { return nil }
        range = start..<end
        self.signature = Array(signature.utf8)
    }

    private static func beginsSentence(_ text: [Character], at start: Int) -> Bool {
        guard let last = text[..<start].last(where: { $0 == "\n" || !$0.isWhitespace && $0 != "\"" && $0 != "(" }) else {
            return true
        }
        return last == "\n" || sentenceEnds.contains(last)
    }
}

/// What the PC typed since its run began, as it knows it, and the words of it that the keyboard corrected in the field.
/// The PC is not told of them: its answers to keys already on their way count characters of its own line, and are moved
/// to the field's here.
struct PCLine {
    /// A corrected word: where it is in `typed` and what the field has there.
    private struct Fix {
        var range: Range<Int>
        let signature: String?
        let shown: [Character]
    }

    struct Change: Equatable {
        let delete: Int
        let insert: String
    }

    private(set) var typed: [Character] = []
    private var fixes: [Fix] = []

    /// What the field shows of the line.
    var shown: [Character] {
        var out: [Character] = []
        out.reserveCapacity(typed.count)
        var at = 0
        for fix in fixes {
            out += typed[at..<fix.range.lowerBound]
            out += fix.shown
            at = fix.range.upperBound
        }
        return out + typed[at...]
    }

    mutating func append(_ text: String) { typed += text }

    /// The field's last word of `count` characters, followed by `after` more, now reads `word`.
    mutating func correct(count: Int, after: Int, to word: [Character]) {
        let end = typed.count - after
        let range = (end - count)..<end
        fixes.append(Fix(range: range, signature: NaimerColumns.signature(for: String(typed[range])), shown: word))
    }

    /// `word`, the last one corrected, is as the PC typed it again; false if it is not of this line.
    mutating func uncorrect(_ word: [Character]) -> Bool {
        guard fixes.last?.shown == word else { return false }
        fixes.removeLast()
        return true
    }

    /// Whether the line ends in a corrected word and `after` characters more.
    func endsCorrected(after: Int) -> Bool { fixes.last?.range.upperBound == typed.count - after }

    /// The PC's change (delete `count` characters of its line, type `text`) as the field takes it; nil, with nothing
    /// changed, if it reaches before the line or leaves a corrected word open to more letters, which the PC would add to
    /// the word it knows. A corrected word the PC reads otherwise with the same keys stays corrected; one it gives
    /// other keys is as the PC says.
    mutating func replace(_ count: Int, _ text: String) -> Change? {
        guard count >= 0, count <= typed.count else { return nil }
        let new = Array(typed.dropLast(count)) + text
        guard !fixes.isEmpty else {
            typed = new
            return Change(delete: count, insert: text)
        }
        let kept = typed.count - count
        var moved: [Fix] = []
        for var fix in fixes {
            if fix.range.upperBound > kept {
                guard let range = Self.word(Self.ordinal(of: fix.range.lowerBound, in: typed), of: new) else { return nil }
                guard NaimerColumns.signature(for: String(new[range])) == fix.signature else {
                    if range.upperBound == new.count { return nil }
                    continue
                }
                fix.range = range
            }
            if fix.range.upperBound == new.count { return nil }
            moved.append(fix)
        }
        let old = shown
        typed = new
        fixes = moved
        let now = shown
        var same = 0
        while same < old.count, same < now.count, old[same] == now[same] { same += 1 }
        return Change(delete: old.count - same, insert: String(now[same...]))
    }

    /// Runs of letters before `index`.
    private static func ordinal(of index: Int, in text: [Character]) -> Int {
        (0..<index).filter { text[$0].isLetter && !text[$0 + 1].isLetter }.count
    }

    private static func word(_ ordinal: Int, of text: [Character]) -> Range<Int>? {
        var left = ordinal, at = 0
        while at < text.count {
            guard text[at].isLetter else {
                at += 1
                continue
            }
            var end = at
            while end < text.count, text[end].isLetter { end += 1 }
            if left == 0 { return at..<end }
            left -= 1
            at = end
        }
        return nil
    }
}
