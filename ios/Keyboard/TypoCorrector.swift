// The typo corrector: a word closed on the ten columns whose keys spell nothing people write there, one slip of the
// thumb away from a word they do (the column beside, a key missed, a key hit twice, two keys swapped). It works on the
// columns, not on letters: which letter and accent a key stands for is the decoder's (or the PC's) to say. The words
// one slip away are looked up by their signatures (about 13 for each key typed) in the word index, never by reading the
// list, and weighed by how often people write them, after the words before when the build carries the model's word
// trigram. It answers with a word only when that word is far likelier than what was typed and than any other; the
// less certain ones are only offered when the word is selected (alternatives).
// Where across its column each key was touched (TouchModel), when the keyboard knows it, takes the place of the one
// rate every column beside has: a key touched at the edge may well be the column over it, one touched in the middle
// hardly is. Without it (nil: the PC's words, a key with no touch) every answer is as it was before there was any.
import Foundation

/// How likely a word is after the text before it (the public trigram of tiny/naimer.bin).
protocol WordContext: AnyObject {
    /// Probabilities after `line`; nil for a word the trigram does not know.
    func following(_ line: String) -> (String) -> Double?
}

/// What the horizontal place of a touch says of the column meant. A touch is at `offset` columns from the middle of the
/// one it fell in: -0.5 at its left edge, 0.5 at its right one. The height never comes here. The thumb is taken to land
/// around the middle of the column it aims at, as a normal curve does, and now and then on the one beside for no reason
/// the place shows.
enum TouchModel {
    /// How far from the middle of the column aimed at touches fall (standard deviation, in columns).
    static let spread = 0.23
    /// How likely a touch is beside for another reason than its place, against one in the middle (log).
    static let stray = -9.0

    /// How much likelier (log) a touch at `offset` is if the column on that `side` (-1 left, 1 right) was meant than if
    /// the one touched was: 0 at the edge between the two, about `stray` in the middle and across it.
    static func beside(offset: Double, side: Double) -> Double {
        func fall(_ distance: Double) -> Double { exp(-distance * distance / (2 * spread * spread)) + exp(stray) }
        let toward = min(0.5, max(0, offset * side))
        return log(fall(1 - toward) / fall(toward))
    }

    /// The same for a decoder that has its own cost for a slip: what the place adds to how often one is made at all.
    static func slip(_ offset: Double) -> TinyDecoder.Touch {
        let often = TypoCorrector.Slip.beside.log
        return TinyDecoder.Touch(left: beside(offset: offset, side: -1) - often, right: beside(offset: offset, side: 1) - often)
    }
}

struct TypoCorrector {
    enum Slip: CaseIterable {
        /// The column beside the one meant.
        case beside
        /// A key of the word not typed.
        case missed
        /// A key typed twice.
        case repeated
        /// Two keys typed in the other order.
        case swapped

        /// How often a key of a word is typed with this slip (log).
        var log: Double {
            switch self {
            case .beside, .missed: return -6.2
            case .repeated, .swapped: return -6.9
            }
        }
    }

    /// A word one slip away from the keys typed.
    struct Reading {
        let word: String
        let count: Double
        /// The columns it is typed with, as NaimerColumns.signature writes them.
        let signature: [UInt8]
        let slip: Slip
        /// Log of how likely the keys typed are if it was meant: how often its slip is made, or what the touches say.
        let typing: Double
        /// Log of how likely the word is there and typed with this slip.
        var score: Double
    }

    struct Judgement {
        /// The likeliest word one slip away.
        let best: Reading
        /// How much likelier (log) it is than any word the keys typed are, there and by the counts alone.
        let overTyped: Double
        let overSeen: Double
        /// Than the next word with other keys, or a word typed with a key repeated on purpose.
        let overNext: Double
        /// For a word with the column beside in place of one typed: than any word that keeps every key typed, one missed
        /// inside it, by the counts alone.
        let overKept: Double
        /// Than the next word with the same keys (which matters only where no decoder reads them again).
        let overTwin: Double
        /// The keys typed are a word people write, or too few for a slip nothing shows: only the touches near an edge speak
        /// for another.
        let atTheEdge: Bool
    }

    /// Shorter words have too many neighbours (without a touch near an edge); longer ones are no words.
    static let lengths = 4...24
    /// A word seen this many times is one people write: typed, it stays (unless touched near an edge); one seen less is
    /// never written over what was typed, nor offered.
    static let commonEnough = 200.0
    /// The likeliest words one slip away that the trigram is asked about.
    static let weighed = 12

    // How much likelier (log) the correction has to be. Chosen on 3,000 subtitle lines the trigram was not made from, a
    // random slip put in each word of four letters or more. On 20,000 others: 48% of the slips corrected (41% by the
    // counts alone; a third of them spell another word people write), one in 200 as another word, and under one in 1,000
    // of the words typed changed, nearly all slips of the text itself. Asking overNext of overKept too takes 0.5 points
    // from the slips corrected and one in seven of the wrong words.
    /// Than a rare word with the keys typed, by the counts alone or after the words before: one of them is enough. The
    /// list has slips of its own, seen a few times, and the trigram gives any word it has seen a floor: after words it
    /// seldom saw before the one meant, only the counts tell the two apart.
    private static let overTyped = (counts: 3.5, trigram: 5.0)
    /// Than what was typed where people write it, or it is under four keys: a slip corrected there is only of keys touched
    /// near an edge. This, `nearEdge` and TouchModel's numbers were chosen on 6,000 subtitle lines neither the trigram nor
    /// the network was made from, typed by a simulated thumb (errors of 0.15 to 0.3 columns), not on people's touches.
    private static let overWritten = 3.0
    /// The least a touch near an edge has to say for the column over it (log) for a word people write to be doubted, or for
    /// two keys of a word to be.
    private static let nearEdge = -6.0
    /// Than any other word one slip away, or one drawn out.
    private static let overNext = 2.5
    /// How often a word is typed with its last letter or vowel drawn out by one key (log): more than with a key hit
    /// twice, so a word drawn out is never taken for a slip of itself.
    private static let drawn = -4.5
    /// Than another word with the same keys, where nobody reads them again.
    private static let overTwin = 1.5
    /// Than a word no list has (a name, a word of another language) typed with these keys: the longer it is, the fewer
    /// words are one slip away from it by chance. About 3% of the names and foreign words of the list, taken for unlisted,
    /// are changed.
    private static func unlisted(keys: Int) -> Double { -9 - 1.3 * Double(keys) }

    /// How much the person's own use of a word counts next to the public's: enough that a word in their counts is one
    /// people write. Public lines with slips are corrected as they were (ios/tests/personal_eval.py).
    private static let ownShare = 0.1

    let index: WordIndex
    /// The words the person uses and how often, over the index's counts; nil when the build has none.
    var personal: PersonalWords?

    // ---- correcting

    /// The word to write instead of the one typed with these columns after `line`, nil when that is not sure enough.
    /// `touches`: where each key was touched (TouchModel's offset, nil for one not known), or empty when none is.
    /// `reread`: a decoder reads the corrected keys again, so only the keys have to be right, not the spelling.
    func correction(for typed: [UInt8], touches: [Double?] = [], after line: String, context: WordContext?,
                    reread: Bool) -> Reading? {
        guard let judged = judge(typed, touches: touches, after: line, context: context) else { return nil }
        if judged.atTheEdge {
            guard judged.overTyped < .infinity || judged.best.score >= Self.unlisted(keys: typed.count),
                  judged.overTyped >= Self.overWritten, judged.overNext >= Self.overNext,
                  reread || judged.overTwin >= Self.overTwin else { return nil }
            return judged.best
        }
        guard judged.best.score >= Self.unlisted(keys: typed.count),
              judged.overSeen >= Self.overTyped.counts || judged.overTyped >= Self.overTyped.trigram,
              min(judged.overNext, judged.overKept) >= Self.overNext,
              reread || judged.overTwin >= Self.overTwin else { return nil }
        return judged.best
    }

    func judge(_ typed: [UInt8], touches: [Double?] = [], after line: String, context: WordContext?) -> Judgement? {
        guard typed.count <= Self.lengths.upperBound else { return nil }
        let asTyped = entries(typed)
        let atTheEdge = typed.count < Self.lengths.lowerBound || asTyped.contains { $0.count >= Self.commonEnough }
        if atTheEdge, touches.isEmpty { return nil }
        if !atTheEdge, Self.laughs(typed) { return nil }
        guard let drawn = drawnOut(typed) else { return nil }
        var found = atTheEdge ? edges(typed, touches, alone: true, atLeast: Self.commonEnough)
                              : neighbours(typed, touches: touches, atLeast: Self.commonEnough)
        guard !found.isEmpty else { return nil }
        if found.count > Self.weighed {
            found.sort { $0.score > $1.score }
            found.removeSubrange(Self.weighed...)
        }
        let probability = context?.following(line) ?? { _ in nil }
        func seen(_ count: Double) -> Double { log((count + 0.1) / index.total) }
        func likely(_ word: String, _ count: Double) -> Double { probability(word).map { log($0) } ?? seen(count) }
        for i in found.indices { found[i].score = likely(found[i].word, found[i].count) + found[i].typing }
        found.sort { $0.score > $1.score }
        let best = found[0]
        func over(_ other: Double?) -> Double { best.score - (other ?? -.infinity) }
        let next = found.first { $0.signature != best.signature }?.score
        // the trigram knows few words after the ones before: one it has seen there buries one it has not, though the
        // keys say nothing against it (o tecldo: tecido, with a key changed, or teclado, with all of them)
        let kept = best.slip != .beside ? nil : found.filter { Self.keeps(typed, $0) }.map(\.count).max()
        return Judgement(best: best, overTyped: over(asTyped.map { likely($0.word, $0.count) }.max()),
                         overSeen: asTyped.map { seen(best.count) + best.typing - seen($0.count) }.min() ?? .infinity,
                         overNext: over((drawn.map { likely($0.word, $0.count) + Self.drawn } + [next].compactMap { $0 }).max()),
                         overKept: kept.map { log(best.count / $0) + best.typing - Slip.beside.log } ?? .infinity,
                         overTwin: over(found.first { $0.signature == best.signature && $0.word != best.word }?.score),
                         atTheEdge: atTheEdge)
    }

    /// `meant` has every key of `typed`, in order, and one more inside.
    private static func keeps(_ typed: [UInt8], _ meant: Reading) -> Bool {
        meant.slip == .missed && meant.signature.first == typed.first && meant.signature.last == typed.last
    }

    /// The words the keys typed are with one key repeated on purpose, the last letter or last vowel drawn out (nãoo,
    /// siim); nil when they are surely that, a letter drawn out by two keys or more (amooo, muuuito).
    private func drawnOut(_ typed: [UInt8]) -> [WordIndex.Entry]? {
        var words: [WordIndex.Entry] = []
        var from = 0
        while from < typed.count {
            var to = from + 1
            while to < typed.count, typed[to] == typed[from] { to += 1 }
            for extra in 1..<max(1, to - from) {
                var word = typed
                word.removeSubrange((to - extra)..<to)
                let common = entries(word).filter { $0.count >= Self.commonEnough }
                if extra > 1, !common.isEmpty { return nil }
                words += common.filter { Self.ends($0.word, at: to - extra - 1) }
            }
            from = to
        }
        return words
    }

    /// The letter at `at` of `word` is its last vowel, or comes after it.
    private static func ends(_ word: String, at: Int) -> Bool {
        !word.dropFirst(at + 1).contains { vowels.contains($0) }
    }

    private static let vowels: Set<Character> = Set("aeiouáàâãéêíóôõúü")

    /// Two keys alone: a laugh (kkkk, hahaha, rsrs).
    private static func laughs(_ typed: [UInt8]) -> Bool { Set(typed).count <= 2 }

    // ---- a decoder that reads slips (TinyDecoder.decodeEdits)

    // Chosen on 2,005 public tweets that neither the network, the trigram nor a test of this repository has seen
    // (tiny/noisy/social.py; tiny/noisy/README.md has the numbers), typed right and with slips, each with the place of the
    // touches (simulated) and without.
    /// How much likelier (log) than the word as typed the decoder has to find the one it reads. The least with which no
    /// more of the words typed right are changed than this corrector alone changes.
    private static let sure = 7.0
    /// How much what the touches say counts besides: the decoder adds it once.
    private static let touchShare = 2.0
    /// What a key hit twice or two swapped add: few words are such a slip away by chance.
    private static let rareSlip = 3.0

    /// Whether `edit`, the decoder's reading of the word typed with these columns as one of the columns `meant`, is sure
    /// enough to be written. A laugh and a letter drawn out on purpose (nãoo, caralhoo) never change.
    func trusts(_ edit: TinyDecoder.Edit, for meant: [UInt8], over typed: [UInt8]) -> Bool {
        guard !Self.laughs(typed), !Self.drawsOut(typed, edit.text, meant) else { return false }
        let changed = meant.count == typed.count ? zip(meant, typed).filter { $0 != $1 }.count : 0
        var likelier: Double = edit.margin + Self.touchShare * edit.touch
        if meant.count < typed.count || changed == 2 { likelier += Self.rareSlip }
        return likelier >= Self.sure
    }

    /// `typed` is `word`, of the columns `meant`, with its last letter or last vowel drawn out by one key.
    private static func drawsOut(_ typed: [UInt8], _ word: String, _ meant: [UInt8]) -> Bool {
        guard typed.count == meant.count + 1 else { return false }
        for at in typed.indices.dropFirst() where typed[at] == typed[at - 1] {
            var shorter = typed
            shorter.remove(at: at)
            if shorter == meant, ends(word.lowercased(), at: at - 1) { return true }
        }
        return false
    }

    // ---- offering

    /// What to offer for a selected word: the words with its keys and the likeliest ones one slip away, which come first
    /// when they are likelier than the word itself. A word that keeps every key typed goes before one that changes a key
    /// and is not far likelier.
    func alternatives(for selected: String, limit: Int = 8) -> [String] {
        let word = selected.precomposedStringWithCanonicalMapping.lowercased()
        let same = own(word, limit) ?? index.alternatives(for: selected, limit: limit)
        guard let typed = NaimerColumns.signature(for: word).map({ Array($0.utf8) }),
              (3...Self.lengths.upperBound).contains(typed.count), !typed.contains(UInt8(ascii: "-")) else { return same }
        var near = neighbours(typed, atLeast: Self.commonEnough).sorted { $0.score > $1.score }
        if let first = near.first, first.slip == .beside, let kept = near.firstIndex(where: { Self.keeps(typed, $0) }),
           log(first.count / near[kept].count) < Self.overNext {
            near.insert(near.remove(at: kept), at: 0)
        }
        near = Array(near.prefix(Self.offered))
        let count = entries(typed).first { $0.word == word }?.count ?? 0
        let itself = log((count + 0.1) / index.total)
        let likelier = near.filter { $0.score > itself }.map(\.word)
        let others = near.filter { $0.score <= itself }.map(\.word)
        return Array((likelier + same.prefix(max(0, limit - near.count)) + others).prefix(limit))
    }

    /// Words one slip away offered at most.
    private static let offered = 3

    /// The words with the keys of `word`, the person's own first; nil when they use none.
    private func own(_ word: String, _ limit: Int) -> [String]? {
        guard let personal, let signature = NaimerColumns.signature(for: word).map({ Array($0.utf8) }) else { return nil }
        let mine = personal.words(signature).map(\.word)
        guard !mine.isEmpty else { return nil }
        let others = index.entries(signature).map(\.word).filter { !mine.contains($0) }
        return Array((mine + others).filter { $0 != word }.prefix(limit))
    }

    // ---- the words one slip away

    private static let first = UInt8(ascii: "0"), last = UInt8(ascii: "9")

    /// The index's words of a signature, each counted as often as the person and the public use it, and the person's.
    func entries(_ signature: [UInt8]) -> [WordIndex.Entry] {
        let listed = index.entries(signature)
        guard let mine = personal?.words(signature), !mine.isEmpty else { return listed }
        var out = listed.filter { entry in !mine.contains { $0.word == entry.word } }
        for own in mine {
            let count = listed.first { $0.word == own.word }?.count ?? 0
            out.append(WordIndex.Entry(word: own.word, count: count + Self.ownShare * own.share * index.total))
        }
        return out
    }

    /// Adds the words of `signature` seen at least `atLeast` times.
    private func look(_ signature: [UInt8], _ slip: Slip, typing: Double, atLeast: Double, into out: inout [Reading]) {
        for entry in entries(signature) where entry.count >= atLeast {
            out.append(Reading(word: entry.word, count: entry.count, signature: signature, slip: slip, typing: typing,
                               score: log(entry.count / index.total) + typing))
        }
    }

    /// The words whose keys are those of `typed` but for two touched near the edge of the column meant, or (`alone`) one.
    func edges(_ typed: [UInt8], _ touches: [Double?], alone: Bool, atLeast: Double) -> [Reading] {
        var near: [(at: Int, key: UInt8, typing: Double)] = []
        for (i, touch) in touches.enumerated() {
            guard let touch else { continue }
            let side = touch < 0 ? -1.0 : 1.0
            let key = touch < 0 ? typed[i] &- 1 : typed[i] + 1
            let typing = TouchModel.beside(offset: touch, side: side)
            if typing >= Self.nearEdge, (Self.first...Self.last).contains(key) { near.append((i, key, typing)) }
        }
        var out: [Reading] = []
        var keys = typed
        for (n, one) in near.enumerated() {
            keys[one.at] = one.key
            if alone { look(keys, .beside, typing: one.typing, atLeast: atLeast, into: &out) }
            for other in near[(n + 1)...] {
                keys[other.at] = other.key
                look(keys, .beside, typing: one.typing + other.typing, atLeast: atLeast, into: &out)
                keys[other.at] = typed[other.at]
            }
            keys[one.at] = typed[one.at]
        }
        return out
    }

    /// The words seen at least `atLeast` times whose keys are one slip away from `typed` (or two, both touched near an
    /// edge), scored by their counts.
    func neighbours(_ typed: [UInt8], touches: [Double?] = [], atLeast: Double) -> [Reading] {
        var out: [Reading] = []
        func look(_ signature: [UInt8], _ slip: Slip, typing: Double? = nil) {
            self.look(signature, slip, typing: typing ?? slip.log, atLeast: atLeast, into: &out)
        }
        let first = Self.first, last = Self.last
        var keys = typed
        for i in typed.indices {
            let key = typed[i]
            let touch = touches.isEmpty ? nil : touches[i]
            for (beside, side) in [(key &- 1, -1.0), (key + 1, 1.0)] where (first...last).contains(beside) {
                keys[i] = beside
                look(keys, .beside, typing: touch.map { TouchModel.beside(offset: $0, side: side) })
            }
            keys[i] = key
            if i + 1 < typed.count, typed[i + 1] != key {
                keys.swapAt(i, i + 1)
                look(keys, .swapped)
                keys.swapAt(i, i + 1)
            }
        }
        // one key fewer: of a run of the same key, once
        for i in typed.indices.dropFirst() where typed[i] == typed[i - 1] && (i == 1 || typed[i - 2] != typed[i]) {
            var shorter = typed
            shorter.remove(at: i)
            look(shorter, .repeated)
        }
        // one key more: beside the same key, once
        var longer = [first] + typed
        for i in 0...typed.count {
            for key in first...last where i == 0 || typed[i - 1] != key {
                longer[i] = key
                look(longer, .missed)
            }
            if i < typed.count { longer[i] = typed[i] }
        }
        if !touches.isEmpty { out += edges(typed, touches, alone: false, atLeast: atLeast) }
        return out
    }
}
