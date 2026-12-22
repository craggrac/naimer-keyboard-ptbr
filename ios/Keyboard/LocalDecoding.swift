// The keyboard's own decoder, for typing with no PC: tiny/*.swift (TinyDecoder, the same module the PC uses) reads the
// ten columns of a run of keys as the best PT-BR line, on the phone, with no Full Access and no network. The weights
// (tiny/naimer.bin) are not in git: a build that has them carries them in the keyboard extension; one without them
// keeps the PC-or-literal keyboard. Decoding runs on one background queue, one run at a time; the session (main
// thread) keeps every key and applies an answer only to the keys it was asked for. The columns read only letters
// (TinyDecoder's letters only): a mark goes in only from the 123 plane, as touched.
import Foundation

/// Reads a run of compact keys (ios/../research/tiny/cols.py: a s e t g y n i o h for the ten columns, upper case when
/// shifted, spaces and the characters typed exactly as they are) as text with the same number of characters, a letter
/// of its column for each column's key.
protocol SentenceDecoder: AnyObject {
    func decode(_ keys: String, context: String, personal: [String]) -> String
    /// decode, and with `slips` the words typed with a slip of the thumb as the decoder reads them
    func read(_ keys: String, context: String, personal: [String], slips: SlipQuery?) -> LocalReading
}

extension SentenceDecoder {
    func read(_ keys: String, context: String, personal: [String], slips: SlipQuery?) -> LocalReading {
        LocalReading(text: decode(keys, context: context, personal: personal), slips: nil)
    }
}

/// Which words a decoder that reads slips looks at: those from key `from` on (the session looked at the ones before),
/// the last one too if `closed` (a return waits behind the keys). `touches`: where each key was touched (TouchModel's
/// offset, nil for one not known).
struct SlipQuery {
    let from: Int
    let closed: Bool
    var touches: [Double?] = []
}

/// A decoder's reading of a run: the text, one character per key, and, from a decoder that reads slips (a model with
/// the edits heads, tiny/noisy), the words of the keys it read as typed with one: their keys, the keys meant and how much
/// likelier those are (TypoCorrector.trusts says whether that is enough to change the word). nil when the decoder does not
/// read them (the typo corrector does then).
struct LocalReading {
    let text: String
    let slips: [TinyDecoder.Edit]?
    /// The word a slip away that the one still open would be if it were closed now, to offer it.
    var open: String?
}

extension TinyDecoder: SentenceDecoder {
    func read(_ keys: String, context: String, personal: [String], slips: SlipQuery?) -> LocalReading {
        guard readsSlips, let slips else {
            return LocalReading(text: decode(keys, context: context, personal: personal), slips: nil)
        }
        let read = decodeEdits(keys, context: context, personal: personal, closed: slips.closed, from: slips.from,
                               touches: slips.touches.map { $0.map(TouchModel.slip) })
        return LocalReading(text: read.text, slips: read.edits, open: read.open)
    }
}

/// The model's public word trigram alone, for the typo corrector: its tables are read in place from the mapped file (no
/// network, no weights expanded) and never change, so the main thread may ask it while the decoder reads.
final class TinyWordContext: WordContext {
    /// Characters of the line that hold its last two words.
    private static let reach = 64
    private let lm: TinyLM

    init(modelURL: URL) throws {
        lm = try TinyLM(file: TinyFile(url: modelURL))
    }

    func following(_ line: String) -> (String) -> Double? {
        let last = line.suffix(Self.reach).split(separator: "\n", omittingEmptySubsequences: false).last ?? ""
        let lm = self.lm
        let history = TinyText.lmTokens(String(last)).suffix(2).map { lm.id($0) ?? TinyLM.UNK }
        let b = history.last ?? TinyLM.BOS
        let seen = lm.triContext(history.count == 2 ? history[0] : TinyLM.BOS, b)
        return { word in lm.id(word).map { lm.prob(ctx: seen, b, $0) } }
    }
}

/// Where decoding runs: a serial background queue on the phone, by hand in the tests.
protocol DecodeWorker: AnyObject {
    /// Runs `work` off the main thread, after every job given before it, then `done` with its result on the main thread.
    func perform<T>(_ work: @escaping () -> T, done: @escaping (T) -> Void)
}

final class QueueWorker: DecodeWorker {
    private let queue = DispatchQueue(label: "io.github.craggrac.naimer.decode", qos: .userInitiated)

    func perform<T>(_ work: @escaping () -> T, done: @escaping (T) -> Void) {
        queue.async {
            let result = work()
            DispatchQueue.main.async { done(result) }
        }
    }
}

/// The decoder of this process: loaded on the worker the first time a key is to be decoded (not when the keyboard
/// shows: the PC may answer them all), then kept until a memory warning lets it go.
final class LocalEngine {
    enum State: Equatable {
        case idle, loading, ready, failed
    }

    /// Touched only by the worker's jobs, which run one at a time.
    private final class Slot {
        var decoder: SentenceDecoder?
    }

    private(set) var state: State = .idle
    var onState: (State) -> Void = { _ in }
    /// The model's word trigram for the typo corrector, once a key asked for it (prepareContext).
    private(set) var context: WordContext?
    private var contextAsked = false
    private let worker: DecodeWorker
    private let load: () throws -> SentenceDecoder
    private let loadContext: (() throws -> WordContext)?
    private let slot = Slot()
    /// Tells a load's answer from one that an unload made stale.
    private var generation = 0

    init(worker: DecodeWorker, loadContext: (() throws -> WordContext)? = nil,
         load: @escaping () throws -> SentenceDecoder) {
        self.worker = worker
        self.loadContext = loadContext
        self.load = load
    }

    /// The engine for the weights in `bundle` (tiny/naimer.bin packed into the extension), nil when the build has none;
    /// `counts`: the person's own, if the build has them.
    static func bundled(in bundle: Bundle, counts: TinyCounts?) -> LocalEngine? {
        guard let url = bundle.url(forResource: "naimer", withExtension: "bin") else { return nil }
        return LocalEngine(worker: QueueWorker(), loadContext: { try TinyWordContext(modelURL: url) },
                           load: { try decoder(at: url, counts: counts) })
    }

    /// The keyboard's decoder for the weights at `url`: letters only, so a column never reads as a mark.
    static func decoder(at url: URL, counts: TinyCounts? = nil) throws -> TinyDecoder {
        try TinyDecoder(modelURL: url, lettersOnly: true, counts: counts)
    }

    /// Starts loading the weights, if nothing did yet.
    func prepare() {
        guard state == .idle else { return }
        state = .loading
        generation += 1
        let mine = generation
        let slot = self.slot
        let load = self.load
        worker.perform({ () -> Bool in
            slot.decoder = try? load()
            return slot.decoder != nil
        }, done: { [weak self] loaded in
            guard let self, self.generation == mine else { return }
            self.state = loaded ? .ready : .failed
            self.onState(self.state)
        })
    }

    /// Maps the word trigram (not the weights: the PC may be reading the columns), if nothing did yet.
    func prepareContext() {
        guard let loadContext, !contextAsked else { return }
        contextAsked = true
        let mine = generation
        worker.perform({ try? loadContext() }, done: { [weak self] context in
            guard let self, self.contextAsked, self.generation == mine else { return }
            self.context = context
        })
    }

    /// Lets the weights and the trigram go (iOS warned the extension about its memory); the next keys load them again.
    /// Decodes asked before it still run with them.
    func unload() {
        context = nil
        contextAsked = false
        guard state == .ready || state == .loading else { return }
        generation += 1
        state = .idle
        let slot = self.slot
        worker.perform({ slot.decoder = nil }, done: { _ in })
    }

    /// Decodes on the worker, after the weights are loaded; nil if they could not be. `slips`: the words to read slips
    /// in, nil for none.
    func decode(_ keys: String, context: String, personal: [String], slips: SlipQuery?,
                done: @escaping (LocalReading?) -> Void) {
        prepare()
        let slot = self.slot
        worker.perform({ slot.decoder?.read(keys, context: context, personal: personal, slips: slips) }, done: done)
    }
}

/// Words the person corrected by hand (an alternative picked, a word retyped), for the decoder to prefer, and the keys
/// the typo corrector changed or had to put back: in memory only, for as long as the keyboard's process lives. Nothing
/// else they type is kept.
final class LocalProfile {
    static let shared = LocalProfile()
    static let limit = 64

    private(set) var phrases: [String] = []
    /// The words of `phrases` by their signatures, the last chosen for each, and the signatures of the words as typed that
    /// a correction was undone for.
    private var chosen: [[UInt8]: String] = [:]
    private var kept: [[UInt8]] = []
    /// The keys of words corrected, and those typed.
    private var changed: [(meant: [UInt8], typed: [UInt8])] = []

    /// The typo corrector leaves words typed with these keys alone.
    func protects(_ signature: [UInt8]) -> Bool { chosen[signature] != nil || kept.contains(signature) }

    /// The word last chosen by hand among those typed with these keys.
    func word(for signature: [UInt8]) -> String? { chosen[signature] }

    /// A correction of the word typed with these keys was undone.
    func keep(_ signature: [UInt8]) {
        kept.removeAll { $0 == signature }
        kept.append(signature)
        if kept.count > Self.limit { kept.removeFirst() }
    }

    /// The word typed with these keys was corrected to one of the keys `meant`.
    func corrected(_ typed: [UInt8], to meant: [UInt8]) {
        changed.removeAll { $0.meant == meant }
        changed.append((meant, typed))
        if changed.count > Self.limit { changed.removeFirst() }
    }

    /// The keys last typed where the corrector wrote a word of these, nil if it wrote none.
    func typed(for meant: [UInt8]) -> [UInt8]? { changed.last { $0.meant == meant }?.typed }

    func learn(_ phrase: String) {
        let phrase = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phrase.isEmpty, phrase.count <= 48 else { return }
        phrases.removeAll { $0 == phrase }
        phrases.append(phrase)
        if phrases.count > Self.limit { phrases.removeFirst(phrases.count - Self.limit) }
        chosen = [:]
        for phrase in phrases {
            if let signature = NaimerColumns.signature(for: phrase) { chosen[Array(signature.utf8)] = phrase }
        }
    }
}

/// What a key adds to a local run: a compact key and the character the field shows for it until it is decoded (the
/// letter touched) or for good (`pinned`: a character chosen on the 123 plane), the delete key, or return or a suggestion
/// for the word being typed (which wait for the run to be decoded before they are typed). `touch`: where across its
/// column a letter was touched (TouchModel's offset), nil when it is not known.
enum LocalInput: Equatable {
    case key(Character, shown: Character, pinned: Bool, touch: Double? = nil)
    case delete
    case enter
    case suggestion(String)

    /// Characters typed exactly (the 123 plane), each given to the decoder as itself: one a column holds (, ? é …) it
    /// reads as that column's key, as cols.py writes it, and keeps; the others (digits, ! - @ …) are literals.
    static func pinned(_ text: String) -> [LocalInput] {
        text.map { .key($0, shown: $0, pinned: true) }
    }
}

/// The keys typed since the field was last read, and what the field shows for them: the last characters before the
/// cursor are `shown`, one for each key. A decoder's answer replaces them; the oldest words leave the run (and
/// become context, fixed) once it passes `window` keys.
struct LocalRun {
    static let columnKeys: [Character] = Array("asetgynioh")
    /// Keys a decode reads again; the PHASE1 study's bound for the per-key cost on long lines.
    static let window = 64

    let epoch: Int
    /// Tells this run from the next one of the same epoch (after a return).
    let serial: Int
    private(set) var keys: [Character] = []
    private(set) var shown: [Character] = []
    /// Keys whose character was chosen exactly (on the 123 plane, or a whole word among the suggestions): the decoder
    /// reads their column, the field keeps the character.
    private(set) var pinned: [Bool] = []
    /// Where across its column each key was touched, for the typo corrector and the suggestions; nil when it is not known (or the key
    /// is one the corrector wrote).
    private(set) var touches: [Double?] = []
    /// The first keys whose characters came from a decoder's answer.
    private(set) var decodedPrefix = 0
    /// Every key is decoded (or the decoder gave up on them).
    private(set) var settled = true
    /// The typo corrector has seen every word closed before this key (one past the last: the run's last word too).
    private(set) var looked = 0
    private(set) var correction: Correction?

    /// A word whose keys the typo corrector changed, for the backspace that takes it back.
    struct Correction {
        var range: Range<Int>
        /// Where the run ended with what closed the word.
        var end: Int
        let typedKeys: [Character]
        let typedShown: [Character]
        let typedTouches: [Double?]
        let signature: [UInt8]
    }

    init(epoch: Int, serial: Int) {
        self.epoch = epoch
        self.serial = serial
    }

    /// The column of a column's key (the decoder picks its letter), nil for a space or a character typed exactly.
    static func column(of key: Character) -> Int? {
        columnKeys.firstIndex(of: Character(key.lowercased()))
    }

    /// The key that gives the decoder a letter of a word chosen: the letter itself, which it keeps, unless that names a key
    /// (t is R F V's): then its own column's, the field alone keeping the letter.
    private static func key(chosen letter: Character) -> Character {
        guard let lower = letter.lowercased().first, columnKeys.contains(lower),
              let column = NaimerColumns.column(for: lower) else { return letter }
        let key = columnKeys[column]
        return letter.isUppercase ? Character(key.uppercased()) : key
    }

    mutating func append(_ key: Character, shown character: Character, pinned exact: Bool, touch: Double? = nil) {
        keys.append(key)
        shown.append(character)
        pinned.append(exact)
        touches.append(touch)
        settled = false
    }

    mutating func removeLast() {
        guard !keys.isEmpty else { return }
        keys.removeLast()
        shown.removeLast()
        pinned.removeLast()
        touches.removeLast()
        decodedPrefix = min(decodedPrefix, keys.count)
        looked = min(looked, keys.count)
        settled = keys.isEmpty
    }

    /// The decoder reads the run again (its last word closed by the return that waits for it), though every key was
    /// decoded.
    mutating func readAgain() {
        if !keys.isEmpty { settled = false }
    }

    // ---- the typo corrector

    /// The next key, among those decoded, that closes a word no one looked at; `ending`: the end of the run closes one.
    mutating func nextCloser(ending: Bool) -> Int? {
        while looked < decodedPrefix {
            looked += 1
            if ClosedWord.closes(keys[looked - 1]) {
                correction = nil
                return looked - 1
            }
        }
        guard ending, looked == keys.count else { return nil }
        looked += 1
        correction = nil
        return keys.count
    }

    /// The keys at `range`, a word typed with the columns of `typed` and closed at `closer`, were meant to be those of
    /// `signature`: the decoder reads the run again with them, and until then the field shows `text`.
    mutating func correct(_ range: Range<Int>, typed: [UInt8], closer: Int, to signature: [UInt8],
                          shown text: [Character]) {
        var meant = signature.map { Self.columnKeys[Int($0) - 48] }
        if keys[range.lowerBound].isUppercase { meant[0] = Character(meant[0].uppercased()) }
        let was = Correction(range: range.lowerBound..<(range.lowerBound + meant.count),
                             end: min(closer + 1, keys.count) + meant.count - range.count,
                             typedKeys: Array(keys[range]), typedShown: Array(shown[range]),
                             typedTouches: Array(touches[range]), signature: typed)
        rewrite(range, keys: meant, shown: text, touches: Array(repeating: nil, count: meant.count))
        correction = was
    }

    /// The last correction, while the run still ends with what closed its word.
    var undoable: Correction? { correction.flatMap { $0.end == keys.count ? $0 : nil } }

    /// Puts the keys of `undoable` back as typed.
    mutating func undoCorrection() {
        guard let undoable else { return }
        rewrite(undoable.range, keys: undoable.typedKeys, shown: undoable.typedShown, touches: undoable.typedTouches)
        correction = nil
    }

    /// The return that closed the run's last word was taken back before it was typed: the word is open again, its keys
    /// as typed.
    mutating func reopen() {
        guard looked > keys.count else { return }
        undoCorrection()
        looked = keys.count
    }

    /// The run's last word, `count` letters, is `word`, chosen by hand, and a space follows it: its letters stay whatever
    /// is read later, and the words before it are read again with it. False, with nothing changed, if the run does not
    /// end with that whole word.
    mutating func choose(_ word: [Character], over count: Int) -> Bool {
        let start = keys.count - count
        guard count > 0, start >= 0, shown[start...].allSatisfy(\.isLetter), start == 0 || !shown[start - 1].isLetter else {
            return false
        }
        let seen = min(looked, start)
        rewrite(start..<keys.count, keys: word.map(Self.key(chosen:)), shown: word,
                touches: Array(repeating: nil, count: word.count), pinned: true)
        looked = seen
        correction = nil
        append(" ", shown: " ", pinned: false)
        return true
    }

    private mutating func rewrite(_ range: Range<Int>, keys newKeys: [Character], shown newShown: [Character],
                                  touches newTouches: [Double?], pinned exact: Bool = false) {
        keys.replaceSubrange(range, with: newKeys)
        shown.replaceSubrange(range, with: newShown)
        pinned.replaceSubrange(range, with: repeatElement(exact, count: newKeys.count))
        touches.replaceSubrange(range, with: newTouches)
        looked += newKeys.count - range.count
        decodedPrefix = min(decodedPrefix, range.lowerBound)
        settled = false
    }

    enum Answer: Equatable {
        /// The keys changed under it (a delete): a newer decode will come.
        case stale
        /// Not as many characters as keys: the keys keep what they show.
        case unusable
        /// What the field should show for the whole run.
        case shown([Character])
    }

    /// The decoder's `output` for `asked` (the keys when it was asked) laid over what the run shows: spaces, literals
    /// and pinned characters stay as typed, every column keeps the case its Shift gave it and only a letter of its own
    /// (anything else leaves the letter touched), keys typed since keep their letter.
    func answer(_ output: String, for asked: [Character]) -> Answer {
        guard asked.count <= keys.count, keys[..<asked.count].elementsEqual(asked) else { return .stale }
        let characters = Array(output.precomposedStringWithCanonicalMapping)
        guard characters.count == asked.count else { return .unusable }
        var result = shown
        for (i, key) in asked.enumerated() where !pinned[i] {
            guard let column = Self.column(of: key) else {
                result[i] = key
                continue
            }
            guard characters[i].isLetter, let lower = characters[i].lowercased().first,
                  NaimerColumns.column(for: lower) == column else { continue }
            let cased = key.isUppercase ? String(characters[i]).uppercased() : String(characters[i]).lowercased()
            result[i] = cased.count == 1 ? Character(cased) : characters[i]
        }
        return .shown(result)
    }

    /// The field now shows `characters`, of which the first `decoded` keys came from the decoder.
    mutating func show(_ characters: [Character], decoded: Int) {
        shown = characters
        decodedPrefix = max(decodedPrefix, min(decoded, keys.count))
        settled = decoded >= keys.count
    }

    /// The decoder will not answer for the first `count` keys: they keep what they show.
    mutating func giveUp(through count: Int) {
        if count >= keys.count { settled = true }
    }

    /// Drops the oldest words, already decoded, while the run is longer than `window`: they stay in the field as
    /// they are and are context from then on. A run the decoder has not caught up with (or one word longer than the
    /// window) is cut anyway at twice the window, so a decode never reads more than that.
    mutating func trim(window: Int = LocalRun.window) {
        guard keys.count > window else { return }
        let atLeast = keys.count - window
        let space = keys[(atLeast - 1)...].firstIndex(of: " ")
        let cut: Int
        if let space, space < decodedPrefix {
            cut = space + 1
        } else if keys.count > 2 * window {
            cut = space.map { $0 + 1 } ?? atLeast
        } else {
            return
        }
        keys.removeFirst(cut)
        shown.removeFirst(cut)
        pinned.removeFirst(cut)
        touches.removeFirst(cut)
        decodedPrefix = max(0, decodedPrefix - cut)
        looked = max(0, looked - cut)
        if let was = correction {
            correction = was.range.lowerBound < cut ? nil : Correction(
                range: (was.range.lowerBound - cut)..<(was.range.upperBound - cut), end: was.end - cut,
                typedKeys: was.typedKeys, typedShown: was.typedShown, typedTouches: was.typedTouches,
                signature: was.signature)
        }
    }
}
