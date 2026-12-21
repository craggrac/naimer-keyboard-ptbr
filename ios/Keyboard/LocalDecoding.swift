// The keyboard's own decoder, for typing with no PC: tiny/*.swift (TinyDecoder, the same module the PC uses) reads the
// ten columns of a run of keys as the best PT-BR line, on the phone, with no Full Access and no network. The weights
// (tiny/naimer.bin) are not in git: a build that has them carries them in the keyboard extension; one without them
// keeps the PC-or-literal keyboard. Decoding runs on one background queue, one run at a time; the session (main
// thread) keeps every key and applies an answer only to the keys it was asked for.
import Foundation

/// Reads a run of compact keys (ios/../research/tiny/cols.py: a s e t g y n i o h for the ten columns, upper case when
/// shifted, spaces and literal characters as they are) as text with the same number of characters.
protocol SentenceDecoder: AnyObject {
    func decode(_ keys: String, context: String, personal: [String]) -> String
}

extension TinyDecoder: SentenceDecoder {}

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
    private let worker: DecodeWorker
    private let load: () throws -> SentenceDecoder
    private let slot = Slot()
    /// Tells a load's answer from one that an unload made stale.
    private var generation = 0

    init(worker: DecodeWorker, load: @escaping () throws -> SentenceDecoder) {
        self.worker = worker
        self.load = load
    }

    /// The engine for the weights in `bundle` (tiny/naimer.bin packed into the extension), nil when the build has none.
    static func bundled(in bundle: Bundle) -> LocalEngine? {
        guard let url = bundle.url(forResource: "naimer", withExtension: "bin") else { return nil }
        return LocalEngine(worker: QueueWorker()) { try TinyDecoder(modelURL: url) }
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

    /// Lets the weights go (iOS warned the extension about its memory); the next decode loads them again. Decodes
    /// asked before it still run with them.
    func unload() {
        guard state == .ready || state == .loading else { return }
        generation += 1
        state = .idle
        let slot = self.slot
        worker.perform({ slot.decoder = nil }, done: { _ in })
    }

    /// Decodes on the worker, after the weights are loaded; nil if they could not be.
    func decode(_ keys: String, context: String, personal: [String], done: @escaping (String?) -> Void) {
        prepare()
        let slot = self.slot
        worker.perform({ slot.decoder?.decode(keys, context: context, personal: personal) }, done: done)
    }
}

/// Words the person corrected by hand (an alternative picked, a word retyped), for the decoder to prefer: in memory
/// only, for as long as the keyboard's process lives. Nothing else they type is kept.
final class LocalProfile {
    static let shared = LocalProfile()
    static let limit = 64

    private(set) var phrases: [String] = []

    func learn(_ phrase: String) {
        let phrase = phrase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phrase.isEmpty, phrase.count <= 48 else { return }
        phrases.removeAll { $0 == phrase }
        phrases.append(phrase)
        if phrases.count > Self.limit { phrases.removeFirst(phrases.count - Self.limit) }
    }
}

/// What a key adds to a local run: a compact key and the character the field shows for it until it is decoded (the
/// letter touched) or for good (`pinned`: a character chosen on the 123 plane), the delete key, or return (which waits
/// for the run to be decoded before it is typed).
enum LocalInput: Equatable {
    case key(Character, shown: Character, pinned: Bool)
    case delete
    case enter

    /// Characters typed exactly (the 123 plane): each one on a column is that column's key, as cols.py writes it and
    /// the decoder learned it, and stays what it is; the others (digits, ! - @ …) are literals.
    static func pinned(_ text: String) -> [LocalInput] {
        text.map { .key(LocalRun.key(for: $0) ?? $0, shown: $0, pinned: true) }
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
    /// Keys whose character was chosen exactly: the decoder reads their column, the field keeps the character.
    private(set) var pinned: [Bool] = []
    /// The first keys whose characters came from a decoder's answer.
    private(set) var decodedPrefix = 0
    /// Every key is decoded (or the decoder gave up on them).
    private(set) var settled = true

    init(epoch: Int, serial: Int) {
        self.epoch = epoch
        self.serial = serial
    }

    /// Whether `key` is a column (the decoder picks its character) rather than a space or a literal.
    static func isColumn(_ key: Character) -> Bool {
        columnKeys.contains(Character(key.lowercased()))
    }

    /// The compact key of a character the columns hold (cols.py `positions`): its column's key, upper case when it
    /// takes Shift (a capital, : ? " < >); nil for one no column holds.
    static func key(for character: Character) -> Character? {
        if let mark = NaimerColumns.markColumn(for: character) {
            let key = columnKeys[mark.column]
            return mark.shifted ? Character(key.uppercased()) : key
        }
        guard let lower = character.lowercased().first,
              let column = NaimerColumns.column(for: lower) else { return nil }
        let key = columnKeys[column]
        return character.isUppercase ? Character(key.uppercased()) : key
    }

    mutating func append(_ key: Character, shown character: Character, pinned exact: Bool) {
        keys.append(key)
        shown.append(character)
        pinned.append(exact)
        settled = false
    }

    mutating func removeLast() {
        guard !keys.isEmpty else { return }
        keys.removeLast()
        shown.removeLast()
        pinned.removeLast()
        decodedPrefix = min(decodedPrefix, keys.count)
        settled = keys.isEmpty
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
    /// and pinned characters stay as typed, every column keeps the case its Shift gave it (a mark too: , or < as
    /// Shift was), keys typed since keep their letter. A column read as one of its marks is taken like a letter.
    func answer(_ output: String, for asked: [Character]) -> Answer {
        guard asked.count <= keys.count, keys[..<asked.count].elementsEqual(asked) else { return .stale }
        let characters = Array(output.precomposedStringWithCanonicalMapping)
        guard characters.count == asked.count else { return .unusable }
        var result = shown
        for (i, key) in asked.enumerated() where !pinned[i] {
            guard Self.isColumn(key) else {
                result[i] = key
                continue
            }
            let reading = String(characters[i])
            let cased = key.isUppercase ? NaimerColumns.shifted(reading) : NaimerColumns.unshifted(reading)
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
        decodedPrefix = max(0, decodedPrefix - cut)
    }
}
