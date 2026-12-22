// The text around the typo corrector: which word a key closes and whether it may be corrected at all, and the PC's line
// with the words corrected, or chosen among the suggestions, in the field but not on the PC.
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

    /// Marks written right after a word, with no space: the one a suggestion put there goes.
    private static let tight: Set<Character> = [".", ",", "?", "!", ":", ";", ")"]

    static func closes(_ character: Character) -> Bool { closers.contains(character) }

    static func takesSpace(_ text: String) -> Bool { text.count == 1 && text.allSatisfy(tight.contains) }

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

/// What the PC typed since its run began, as it knows it, and the words of it that the keyboard corrected in the field or
/// the person chose there. The PC is not told of them: its answers to keys already on their way count characters of its own line, and are moved
/// to the field's here.
struct PCLine {
    /// A corrected word, or one `chosen` by hand: where it is in `typed` and what the field has there.
    private struct Fix {
        var range: Range<Int>
        let signature: String?
        let shown: [Character]
        let chosen: Bool
    }

    struct Change: Equatable {
        let delete: Int
        let insert: String
    }

    private(set) var typed: [Character] = []
    private var fixes: [Fix] = []
    /// The field ends with the space put after the word chosen, which the PC has not let through yet (`typed` lacks it).
    private(set) var spaced = false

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
        out += typed[at...]
        if spaced { out.append(" ") }
        return out
    }

    mutating func append(_ text: String) { typed += text }

    /// The field's last word of `count` characters, followed by `after` more, now reads `word`.
    mutating func correct(count: Int, after: Int, to word: [Character]) {
        let end = typed.count - after
        let range = (end - count)..<end
        fixes.append(Fix(range: range, signature: NaimerColumns.signature(for: String(typed[range])), shown: word,
                         chosen: false))
    }

    /// The field's last word, `count` letters, now reads `word`, chosen by hand, and a space; false, with nothing
    /// changed, if the line does not end with that whole word.
    mutating func choose(_ word: [Character], over count: Int) -> Bool {
        guard !spaced, count > 0, !endsCorrected(after: 0),
              typed.reversed().prefix(while: \.isLetter).count == count else { return false }
        let range = (typed.count - count)..<typed.count
        fixes.append(Fix(range: range, signature: NaimerColumns.signature(for: String(typed[range])), shown: word,
                         chosen: true))
        spaced = true
        return true
    }

    /// The PC let the space after the word chosen through.
    mutating func takeSpace() {
        guard spaced else { return }
        spaced = false
        typed.append(" ")
    }

    /// That space is gone from the field, the PC never told of it.
    mutating func dropSpace() { spaced = false }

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
    /// other keys is as the PC says. A word chosen by hand always stays: a change that gives it other keys is refused.
    /// `closed`: no letter will be added to the last word, even one chosen that ends the line; `space`: `text` ends with
    /// the space after it.
    mutating func replace(_ count: Int, _ text: String, closed: Bool = false, space: Bool = false) -> Change? {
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
                let words = Self.words(of: new), from = moved.last?.range.upperBound ?? 0
                func same(_ range: Range<Int>) -> Bool {
                    range.lowerBound >= from && NaimerColumns.signature(for: String(new[range])) == fix.signature
                }
                // as many letters before it, however the PC cuts them into words now; or as many words
                let before = typed[..<fix.range.lowerBound], letters = before.lazy.filter(\.isLetter).count
                let ordinal = Self.words(of: Array(before)).count
                if let range = words.first(where: { new[..<$0.lowerBound].lazy.filter(\.isLetter).count == letters }), same(range) {
                    fix.range = range
                } else if ordinal < words.count, same(words[ordinal]) {
                    fix.range = words[ordinal]
                } else {
                    guard !fix.chosen, ordinal < words.count, words[ordinal].upperBound < new.count else { return nil }
                    continue
                }
            }
            if fix.range.upperBound == new.count, !fix.chosen || !closed && (!spaced || space) { return nil }
            moved.append(fix)
        }
        let old = shown
        if space { spaced = false }
        typed = new
        fixes = moved
        let now = shown
        var same = 0
        while same < old.count, same < now.count, old[same] == now[same] { same += 1 }
        return Change(delete: old.count - same, insert: String(now[same...]))
    }

    /// The runs of letters of `text`.
    private static func words(of text: [Character]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var at = 0
        while at < text.count {
            guard text[at].isLetter else {
                at += 1
                continue
            }
            let start = at
            while at < text.count, text[at].isLetter { at += 1 }
            out.append(start..<at)
        }
        return out
    }
}
