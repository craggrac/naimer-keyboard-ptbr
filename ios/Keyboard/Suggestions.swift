// The options shown while a word is typed on the ten columns, as over the iPhone's own keys: how it reads now, then the
// likeliest other words the keys may be, with the same columns (vê and vc, nos and nós) or one slip of the thumb away.
// Where each key was touched, when it is known, says how likely the column beside is (TouchModel), as for the corrector.
// They come from the word index and, when the build carries it, the model's word trigram, after the text before the
// word; nothing is asked of the decoder or the PC, so a key costs a few lookups more. A build with the person's own counts
// (PersonalWords) weighs them too, and of the words with the same keys theirs go first. What a touch on one does is the
// session's (KeyboardSession.swift).
import Foundation

extension TypoCorrector {
    /// Options shown at most, the reading included.
    static let suggested = 3

    // Chosen on 3,490 words of subtitles far past those the trigram was made from and of this repository's chat lines
    // (tools/ptbr/casual-test.txt), one word in seven with a slip; no tweet of the tests was looked at. The word meant was
    // among the three for 99% of the words typed right and 93% of those with a slip; from 0.3 to 0.99, and with slips
    // twice as likely, the numbers move by less than a point.
    /// How much the words before count, against how often people write the word anywhere.
    private static let contextShare = 0.9
    /// Less likely than this there (log), a word is not worth showing: the dictionary's that nobody was seen writing.
    private static let plausible = -22.0
    /// With fewer keys, one of them changed makes almost any short word: only one touched near an edge is taken for another.
    private static let slipKeys = 3

    /// What to show for the word typed with the columns `typed` after `line`, now read as `reading`: that first, then the
    /// others, likeliest first (of those with the same keys, the person's before any other), in its case. `touches`: where
    /// each key was touched (TouchModel's offset, nil for one not known), or empty when none is. `chosen`: the word last
    /// chosen by hand for these keys, before the others. `slip`: the word a slip away that the decoder read there, which
    /// may not be sure enough to be written once the word is closed: always one of them, the last if nothing else puts it
    /// before.
    func suggestions(for reading: String, typed: [UInt8], touches: [Double?] = [], after line: String,
                     context: WordContext?, chosen: String? = nil, slip: String? = nil) -> [String] {
        let read = reading.lowercased()
        let probability = context?.following(line) ?? { _ in nil }
        // `slip`: nil for a word with these very keys
        var others: [(word: String, score: Double, slip: Double?)] = []
        func add(_ word: String, _ count: Double, slip: Double? = nil) {
            guard word != read else { return }
            let seen = (1 - Self.contextShare) * (count + 0.1) / index.total
            let score = log(Self.contextShare * (probability(word) ?? 0) + seen) + (slip ?? 0)
            if score > Self.plausible { others.append((word, score, slip)) }
        }
        for entry in entries(typed) { add(entry.word, entry.count) }
        if (Self.slipKeys...Self.lengths.upperBound).contains(typed.count) {
            for near in neighbours(typed, touches: touches, atLeast: Self.commonEnough) {
                add(near.word, near.count, slip: near.typing)
            }
        } else if typed.count < Self.slipKeys {
            for near in edges(typed, touches, alone: true, atLeast: Self.commonEnough) {
                add(near.word, near.count, slip: near.typing)
            }
        }
        others.sort { $0.score > $1.score }
        if let mine = personal?.words(typed), !mine.isEmpty {
            // the places of the words with these keys go to the person's first; those a slip away keep theirs
            let places = others.indices.filter { others[$0].slip == nil }
            let same = places.map { others[$0] }
            func own(_ word: String) -> Bool { mine.contains { $0.word == word } }
            for (place, other) in zip(places, same.filter { own($0.word) } + same.filter { !own($0.word) }) {
                others[place] = other
            }
        }
        var words = [reading]
        // the same word may be there twice, two keys beside also being two swapped
        func offer(_ word: String) {
            let styled = SelectionWord.styled(word, like: reading)
            if words.count < Self.suggested, !words.contains(styled) { words.append(styled) }
        }
        if let chosen { offer(chosen.lowercased()) }
        for other in others where words.count < Self.suggested { offer(other.word) }
        if let slip {
            let styled = SelectionWord.styled(slip.lowercased(), like: reading)
            if !words.contains(styled) {
                if words.count == Self.suggested { words.removeLast() }
                words.append(styled)
            }
        }
        return words
    }

    /// `options` for keys that showed `old` and now read otherwise: the one still offered keeps its place.
    static func steady(_ options: [String], over old: [String]) -> [String] {
        guard options.count == suggested, old.count == suggested, options[1] == old[2] || options[2] == old[1] else {
            return options
        }
        return [options[0], options[2], options[1]]
    }

    /// People write a word with these keys: the corrector never changes it.
    func knows(_ typed: [UInt8]) -> Bool { entries(typed).contains { $0.count >= Self.commonEnough } }
}
