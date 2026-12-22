// The keyboard's typing logic without UIKit, so the Linux tests drive it with a fake field and the real PC protocol.
// Online every key of a column is the same PC key (the PC picks the word and its accents); offline, without Full Access,
// or while the PC loads or types with 26 keys, the keys type their own QWERTY letters. The ABC key (and Redigitar, on a
// selected word) brings up the normal keyboard: every key types itself, with no PC and no decoder, until "10 colunas";
// the ten columns' last keys are read first and the keys typed meanwhile wait behind them, so none is lost or moved.
// Answers are matched to keys by id (ids start at random, so an answer meant for an earlier keyboard is never taken for
// one of this one's keys) and applied only if nothing moved since the key: same field, same text around the cursor, no
// selection. A key the PC does not answer in time is typed here, and the PC counts as stalled until it is heard again,
// so the next keys do not wait as well. The PC's later changes ("post") are taken only after it answered a key of the
// current run, and its edits never reach before the run: a word corrected by hand stays as it is.
// The columns type only letters (with their accents), online and offline: a mark (, . ? …) goes in only from the 123
// plane, exactly as touched. An answer or a later change of the PC with a mark where none was typed is not taken: the
// keys are typed as touched and the PC reads the field again. A character the PC has no key for (; : and the 123
// plane's accented letters) is typed here, ending the PC's line.
// Without the PC (no Full Access, no Tailscale, or the mode "Só no iPhone"), a build that carries the decoder's weights
// reads the columns on the phone (LocalDecoding.swift): each key shows the letter touched at once and the decoder,
// off the main thread, rewrites the run since the field was last read. Its answers apply only to the keys they were
// asked for and only if the field is as the keyboard left it; return waits for the run to be decoded. A build without
// the weights, or the mode "Anterior", keeps the PC-or-literal keyboard.
// A slip of the thumb in a word (TypoCorrector.swift) is corrected as the word is closed by a space, a mark or return
// (before the return is typed), on the phone, whoever reads the columns: with the PC, in the field alone (PCLine moves
// its later answers); on the iPhone, in the keys of the run, which the decoder reads again. A backspace right after it
// puts the word back as typed, and those keys are left alone from then on. One typed before what closed the word was
// answered (by the PC, or by the decoder a return waits for) takes that back: the word is open again, never corrected.
// While a word is typed on the ten columns, up to three readings of it are offered (Suggestions.swift), the one in the
// field first; they change only once the keys typed are read, and not under a finger. A touch is for the option it began
// on: lifted, or as soon as another key goes down, it writes that over the word, with a space. Keys still being read are
// read first. If the word is not the one touched any more (a key repeated, the cursor or the field moved), the touch does
// nothing. Only that word is fixed: the ones before it are still read, by the iPhone in its run (LocalRun.choose) or by
// the PC in its line (PCLine.choose), which knows the word as it read it. The space put after it goes if the very next
// key is a mark that closes a word (. , ? ! : ; and the closing parenthesis), as on the iPhone's own keyboard; one the
// person typed never does. The PC is told of that space only with the key after it, so it never sees one that goes.
// On the iPhone's run the corrector is also told how far across its column each key was touched (never how high); the PC
// is told nothing of it, and a word the PC read is corrected without it. The options are ranked by it whoever reads.
// A decoder that reads slips itself (a model with the edits heads, tiny/noisy) says which words of the run may have one,
// the keys meant and how much likelier they are than those typed. Only a word it is sure of (TypoCorrector's trusts), or
// that the typo corrector on its own is sure of too, is changed; any other stays as typed, the one it may have been being
// among the suggestions while it was open. The typo corrector alone looks at the words the decoder saw no slip in
// (correctorAlongside). A return reads the run again with its last word closed before it is typed.
import Foundation

enum PCKey {
    static let leftShift: UInt16 = 56
    static let rightShift: UInt16 = 60
    static let space: UInt16 = 49
    static let enter: UInt16 = 36
    static let delete: UInt16 = 51
}

/// The field the keyboard types into: UITextDocumentProxy on the phone, a fake in the tests.
protocol TextHost: AnyObject {
    var before: String? { get }
    var after: String? { get }
    /// nil or empty when nothing is selected
    var selected: String? { get }
    var document: UUID? { get }
    func insert(_ text: String)
    /// Deletes the selection if there is one, else the character before the cursor.
    func deleteBackward()
    /// Moves the cursor by UTF-16 units.
    func moveCursor(by offset: Int)
}

/// A key the person typed (Shift has its own calls).
enum TypedKey: Equatable {
    /// A letter of a column: on the letter plane, `letter` is the one at the touched row (the literal choice, and the
    /// fallback if the PC never answers); on the symbols plane, an accented letter. `touch`: how far across the column
    /// from its middle the thumb came down, in columns (-0.5 its left edge, 0.5 its right one), nil when it is not known;
    /// only the suggestions and the iPhone's typo corrector look at it, and the PC is not told. The height is never given.
    case letter(String, column: Int, touch: Double? = nil)
    /// A letter of the normal keyboard (ABC), or the accent held on it: typed exactly (Shift makes it a capital).
    case exact(String)
    /// Digits and punctuation: `code` is the PC key (nil: the PC has none, it is typed here), `shift` part of it.
    case symbol(String, code: UInt16?, shift: Bool)
    case space
    case enter
    case delete
}

/// What shows above the keys: nothing, or the alternatives of a selected word (with Redigitar on the ten columns).
enum KeyboardStrip: Equatable {
    case none
    case alternatives(SelectionWord, candidates: [String])
    /// A word selected while the normal keyboard is up: its alternatives; the letters typed replace only the word.
    case exact(SelectionWord, candidates: [String])
}

final class KeyboardSession {
    static let answerWait: TimeInterval = 1.5
    static let repeatDelay: TimeInterval = 0.45
    static let repeatEvery: TimeInterval = 0.08
    /// Alternatives offered at most for a selected word.
    static let offered = 8
    /// The host's callbacks this soon after the keyboard's own edit are its echo, not someone else's change.
    static let echoWindow: TimeInterval = 0.15
    /// A suggestion was taken this short ago: a second tap there is still meant for it, not for the digit in its place.
    static let secondTap: TimeInterval = 0.3

    var onStrip: (KeyboardStrip) -> Void = { _ in }
    /// What the word being typed may be, the reading in the field first (empty: no word, the digits show).
    var onSuggestions: ([String]) -> Void = { _ in }
    /// Whether the letters type themselves (shown as separate keys) or are the PC's ten keys (ten whole columns).
    var onLiteral: (Bool) -> Void = { _ in }
    /// Whether the normal keyboard (ABC) is up instead of the ten columns.
    var onExact: (Bool) -> Void = { _ in }
    var onShift: (Bool) -> Void = { _ in }
    var onToast: (String, TimeInterval) -> Void = { _, _ in }

    private(set) var strip: KeyboardStrip = .none
    private(set) var suggestions: [String] = []
    private(set) var typesLiterally = true
    private(set) var typesExactly = false
    private(set) var shiftLit = false
    /// Full Access: without it the keyboard may not reach the PC and always types literally.
    var fullAccess = true

    let link: Link
    private let host: TextHost
    private let scheduler: Scheduler
    private let alternatives: (String) -> [String]
    private let corrector: TypoCorrector?

    enum Edit: Equatable {
        case text(String)
        case delete
        /// The space put after a suggestion, in the field since: the PC is told of it before the key after it.
        case spaceThere

        /// Characters it adds to the field.
        var length: Int {
            switch self {
            case let .text(text): return text.count
            case .delete: return -1
            case .spaceThere: return 0
            }
        }

        /// A word being typed goes on after it.
        var keepsWordOpen: Bool {
            switch self {
            case let .text(text): return text.allSatisfy(\.isLetter)
            case .delete: return true
            case .spaceThere: return false
            }
        }
    }

    /// Something typed that waits for the keys sent to the PC to be answered.
    private struct Waiting {
        /// Characters it adds to the field.
        let length: Int
        let keepsWordOpen: Bool
        let run: () -> Void

        init(_ edit: Edit, run: @escaping () -> Void) {
            length = edit.length
            keepsWordOpen = edit.keepsWordOpen
            self.run = run
        }

        /// A suggestion, over the word being typed.
        init(suggestionAdding length: Int, run: @escaping () -> Void) {
            self.length = length
            keepsWordOpen = false
            self.run = run
        }
    }

    private struct Pending {
        let own: Edit       // what the key types when the PC lets it through
        let literal: Edit   // what it types here if the PC never answers
        let local: [LocalInput] // what it is for the iPhone's decoder, if that takes over
        let timeout: Scheduled
        let epoch: Int
        let document: UUID?
        let generation: Int
    }

    private struct Snapshot: Equatable {
        var before: String
        var after: String
        var document: UUID?
    }

    private struct Selection {
        let full: String
        let word: SelectionWord?
        let candidates: [String]
    }

    /// A word corrected in the field, and what closed it, for the backspace that takes the correction back.
    private struct Undo {
        let typed: [Character]
        let word: [Character]
        let after: [Character]
        let signature: [UInt8]
    }

    /// The word suggestions were made for, and the line before it.
    private struct Open: Equatable {
        let epoch: Int
        let word: [Character]
        let signature: [UInt8]
        /// Where each of its keys was touched, empty when that is not known.
        let touches: [Double?]
        let line: String
    }

    /// The normal keyboard: `waiting` while the ten columns' last keys are still read (the PC's answers, the iPhone's
    /// decoder), the keys typed meanwhile waiting behind them in order; `on` once they are read.
    private enum Exact {
        case off, waiting, on
    }

    private enum Phase: Equatable {
        case offline, connecting, loading, keys26, ready, stalled
    }

    private var nextID: Int
    private var pending: [Int: Pending] = [:]
    /// What waits for the keys sent to be answered, in order, and what each types.
    private var afterPending: [Waiting] = []
    /// What the rest of them add to the field, while one of them runs.
    private var behind: [Int] = []
    private var epoch = 0 {
        didSet {
            undo = nil
            places.removeAll()
        }
    }
    private var expected: Snapshot?
    /// What was typed since the PC's run began (the last "above"): its edits stay within it, and its marks are the 123
    /// plane's.
    private var line = PCLine()
    /// The last correction outside the iPhone's run (which keeps its own): the PC's line, or before a return.
    private var undo: Undo?
    private var acceptPosts = false
    /// The columns of the word the PC is reading and where each was touched, for the suggestions alone.
    private var places: [(column: UInt8, touch: Double?)] = []
    private var selection: Selection?
    private var open: Open?
    /// The suggestion a finger is on, and the keys typed when it went down.
    private var held: (text: String, epoch: Int, keys: Int)?
    private var keysTyped = 0
    private var suggestionTakenAt: TimeInterval = -1_000_000
    /// The field ends with the space a suggestion put there, and nothing was typed nor moved since: a mark typed now takes
    /// its place.
    private var ownSpace = false
    private var exact: Exact = .off
    /// Keys of the normal keyboard typed while it is `waiting`, in order.
    private var exactBacklog: [Edit] = []
    private var exactWait: Scheduled?
    /// The letters typed over a selected word on the normal keyboard: a correction by hand, learned when it ends.
    private var corrected: [Character]?
    private var shiftsHeld: Set<UInt16> = []
    private var shiftAlone = false
    private var oneShot = false
    private var pcShiftSent: Set<UInt16> = []
    private var pcDown: [UInt16: Int] = [:]
    private var deleteRepeat: Scheduled?
    private var lastLocalEdit: TimeInterval = -1_000_000
    private var applying = false
    private var phase: Phase = .offline
    /// "PC conectado" was said, and nothing went wrong since: reconnecting quietly says nothing.
    private var announced = false
    private var failureToasted = false
    private var visible = false

    /// The iPhone's decoder (nil: the build has no weights) and the words corrected by hand it is given.
    let local: LocalEngine?
    private let profile: LocalProfile
    var mode: KeyboardMode = .auto
    private var localRun = LocalRun(epoch: -1, serial: 0)
    private var runSerial = 0
    private var decodeBusy = false
    /// The local decoder's last answer came with the slips it reads (a model with the edits heads).
    private var localReadsSlips = false
    /// With a decoder that reads slips, the typo corrector still looks at the words it is not sure of, and at those it read
    /// as typed right: it alone knows two touches near an edge, and words of fewer than four keys (tiny/noisy/README.md has
    /// what that is worth).
    static var correctorAlongside = true
    /// The word a slip away the decoder read in the last one of these keys, still open, if any.
    private var localOpen: (keys: [Character], word: String?) = ([], nil)
    /// A return or a suggestion that waits for its run to be decoded, and the keys behind it, in order.
    private var localBacklog: [LocalInput] = []
    private var localWait: Scheduled?

    init(host: TextHost, link: Link, scheduler: Scheduler, local: LocalEngine? = nil,
         profile: LocalProfile = LocalProfile(), corrector: TypoCorrector? = nil,
         alternatives: @escaping (String) -> [String]) {
        self.host = host
        self.link = link
        self.scheduler = scheduler
        self.local = local
        self.profile = profile
        self.corrector = corrector
        self.alternatives = alternatives
        nextID = Int.random(in: 1...(1 << 40))
        link.onState = { [weak self] state in self?.linkChanged(state) }
        link.onMessage = { [weak self] message in self?.message(message) }
    }

    // ---- state the UI and the tests read

    var pendingCount: Int { pending.count }
    /// Keys of the normal keyboard waiting for the ten columns' last keys to be read.
    var exactWaiting: Int { exactBacklog.count }
    private var online: Bool { link.isReady && exact == .off }
    /// The iPhone's decoder is wanted: the build has it and the mode is not "Anterior".
    private var usesLocal: Bool { local != nil && mode != .pc }
    /// The columns are read on the iPhone now: no PC to type for them, the ten columns up, the decoder not broken.
    var isLocal: Bool { usesLocal && local?.state != .failed && !online && exact == .off }
    /// Every key typed for the iPhone's decoder is decoded and typed (return included).
    var localSettled: Bool {
        localBacklog.isEmpty && !decodeBusy && (localRun.epoch != epoch || localRun.settled)
    }
    /// The words corrected by hand, as the decoder gets them.
    var personal: [String] { profile.phrases }
    /// A suggestion was taken just now (secondTap).
    var tookSuggestion: Bool { scheduler.now - suggestionTakenAt < Self.secondTap }
    private var shiftActive: Bool { !shiftsHeld.isEmpty || oneShot }
    private var hostSelection: String { host.selected ?? "" }

    /// After every event: the normal keyboard's waiting keys go once the columns' last keys are read, then what shows
    /// is told to the views.
    private func publish() {
        settleExact()
        let newStrip = currentStrip()
        if newStrip != strip {
            strip = newStrip
            onStrip(newStrip)
        }
        publishSuggestions()
        let exactly = exact != .off
        if exactly != typesExactly {
            typesExactly = exactly
            onExact(exactly)
        }
        let literally = !online && !isLocal
        if literally != typesLiterally {
            typesLiterally = literally
            onLiteral(literally)
        }
        if shiftActive != shiftLit {
            shiftLit = shiftActive
            onShift(shiftLit)
        }
    }

    private func currentStrip() -> KeyboardStrip {
        guard let selection, let word = selection.word else { return .none }
        return exact == .off ? .alternatives(word, candidates: selection.candidates)
                             : .exact(word, candidates: selection.candidates)
    }

    /// A message over the bottom row, about who reads the columns: none while the normal keyboard is up.
    private func tell(_ text: String, _ seconds: TimeInterval) {
        if exact == .off { onToast(text, seconds) }
    }

    // ---- showing up and going away

    func appear() {
        visible = true
        epoch += 1
        cancelPending()
        selection = nil
        // the normal keyboard stays up in a new field until "10 colunas"; keys of another field do not follow
        exactBacklog.removeAll()
        if exact == .waiting { exact = .on }
        corrected = nil
        ownSpace = false
        acceptPosts = false
        expected = snapshot()
        line = PCLine()
        phase = .offline
        failureToasted = false
        // the weights load with the first key the iPhone decodes, not here: the PC may answer them all
        if usesLocal, let local {
            local.onState = { [weak self] state in self?.localChanged(state) }
        }
        if fullAccess, mode != .local || !usesLocal {
            link.start()
            // shown again on a connection still up (no disappear between): it says nothing new, so start from here
            if link.isReady, phase != .ready {
                phase = .ready
                startRun()
            }
        } else if !fullAccess {
            tell(isLocal ? "Sem Acesso Total: o iPhone decide as palavras, sem PC"
                         : "Sem Acesso Total: modo literal, sem PC", 3)
        } else {
            tell(isLocal ? "Só no iPhone: o iPhone decide as palavras" : "Modelo local indisponível: modo literal", 1.4)
        }
        refreshSelection()
        publish()
    }

    func disappear() {
        visible = false
        held = nil
        ownSpace = false
        releaseAll()
        cancelPending()
        learnCorrected()
        selection = nil
        exactBacklog.removeAll()
        exactWait?.cancel()
        exactWait = nil
        if exact == .waiting { exact = .on }
        oneShot = false
        link.stop()
        phase = .offline
        publish()
    }

    /// Lets go of every key the PC was told is down (the keyboard is going away; the touches may never end).
    func releaseAll() {
        deleteRepeat?.cancel()
        deleteRepeat = nil
        for code in pcShiftSent.sorted() {
            link.send(["t": "shift", "code": Int(code), "down": false, "time": scheduler.now])
        }
        pcShiftSent.removeAll()
        shiftsHeld.removeAll()
        shiftAlone = false
        for code in pcDown.keys.sorted() {
            link.send(["t": "up", "code": Int(code), "time": scheduler.now])
        }
        pcDown.removeAll()
        publish()
    }

    // ---- the PC

    private func linkChanged(_ state: Link.State) {
        let was = phase
        switch state {
        case .connecting:
            phase = .connecting
        case .ready(true):
            phase = .ready
            failureToasted = false
            if was != .ready { startRun() }
        case .ready(false):
            phase = link.pcKeys26 ? .keys26 : .loading
            if was == .ready { flushPendingLocally(resync: false) }
            if phase != was {
                if phase == .keys26 {
                    tell("O PC está com 26 teclas: 3 toques no Alt direito dele voltam a 10", 3)
                } else {
                    tell("PC conectado, carregando o modelo…", 2)
                }
            }
        case .stalled:
            phase = .stalled
            if was == .ready { flushPendingLocally(resync: false) }
            if was != .stalled {
                tell(isLocal ? "O PC não respondeu: o iPhone decide as palavras" : "O PC não respondeu: digitando aqui", 2)
            }
        case let .failed(why):
            phase = .offline
            flushPendingLocally(resync: false)
            pcDown.removeAll()
            pcShiftSent.removeAll()
            if visible, !failureToasted {
                failureToasted = true
                announced = false
                if isLocal {
                    tell("Sem PC: o iPhone decide as palavras", 1.4)
                } else if link.host.isEmpty {
                    tell("Abra o app Naimer e informe o PC; digitando literal", 3)
                } else {
                    tell("Sem PC: modo literal (\(why))", 2.5)
                }
            }
        }
        publish()
    }

    /// The PC types for this field (again): what is around the cursor starts its line.
    private func startRun() {
        if !announced {
            announced = true
            tell("PC conectado", 1.4)
        }
        // a return still waiting for the iPhone's decoder is typed before the PC takes over (nothing more to decode)
        drainLocalBacklog(force: true, request: false)
        cancelPending()
        epoch += 1
        acceptPosts = false
        if exact != .off {
            // the normal keyboard is up: the PC keeps no line until "10 colunas"
            link.send(["t": "break", "why": "key"])
        } else if hostSelection.isEmpty {
            link.send(["t": "break", "why": "mouse"])
            sendAbove()
        }
    }

    private func message(_ m: [String: Any]) {
        if let post = m["post"] as? [Any], post.count == 2 {
            applyPost(d: JSONValue.int(post[0]) ?? 0, text: post[1] as? String ?? "")
        } else if let id = JSONValue.int(m["id"]), let way = m["way"] as? String {
            answer(id: id, way: way, d: JSONValue.int(m["d"]) ?? 0, text: m["text"] as? String ?? "",
                   then: JSONValue.bool(m["then"]) ?? false)
        }
        publish()
    }

    private func answer(id: Int, way: String, d: Int, text: String, then: Bool) {
        // an id never sent, or a key already typed here (timed out, dropped with the run it belonged to)
        guard let item = pending.removeValue(forKey: id) else { return }
        item.timeout.cancel()
        defer { if pending.isEmpty { runAfterPending() } }
        guard item.epoch == epoch, item.generation == link.generation, item.document == host.document,
              link.isReady, exact != .on, selection == nil, hostSelection.isEmpty else { return }
        guard verifyContext() else {
            externalChange()
            return
        }
        switch way {
        case "pass":
            guard item.own != .delete || deletable else {
                refused(typing: item.literal)
                return
            }
            acceptPosts = true
            typeOwn(item.own, key: id)
            notePlace(item)
        case "edit":
            guard let text = pcText(text, replacing: d, typing: then ? nil : item.own) else {
                refused(typing: item.literal)
                return
            }
            guard (0...line.typed.count).contains(d) else {
                externalChange()
                return
            }
            guard replaceLocal(d, text, closed: then && !item.own.keepsWordOpen, space: !then && item.own == .spaceThere) else {
                refused(typing: item.literal)
                return
            }
            acceptPosts = true
            notePlace(item)
            if then {
                typeOwn(item.own, key: id)
            } else if case let .text(own) = item.own, let closer = own.first, ClosedWord.closes(closer), text.last == closer,
                      !takenBack(id) {
                undo = correctWord(before: 1)
            }
        case _ where item.own == .spaceThere:
            // the PC did not take the space, and the field has it
            refused(typing: item.literal)
        default:
            acceptPosts = true
        }
    }

    /// The PC read the key of `item`: where it was touched, kept while its word is open.
    private func notePlace(_ item: Pending) {
        switch item.own {
        case .delete:
            _ = places.popLast()
        case let .text(text) where item.own.keepsWordOpen:
            guard let letter = text.lowercased().first, let column = NaimerColumns.column(for: letter) else { return }
            var place: Double?
            if case let .key(_, _, _, touch)? = item.local.first { place = touch }
            places.append((UInt8(48 + column), place))
        case .text, .spaceThere:
            places.removeAll()
        }
    }

    private func applyPost(d: Int, text: String) {
        guard acceptPosts, link.isReady, exact != .on, selection == nil, hostSelection.isEmpty else { return }
        guard verifyContext() else {
            externalChange()
            return
        }
        if d <= 0 && text.isEmpty { return }
        guard let text = pcText(text, replacing: d) else {
            refused(typing: nil)
            return
        }
        guard (0...line.typed.count).contains(d) else {
            externalChange()
            return
        }
        // a letter typed on a word chosen ends the line first (sendKey)
        if !replaceLocal(d, text, closed: true) { refused(typing: nil) }
    }

    /// The PC's `text` for the last `d` characters of its run (and the key answered, `typing` what it types), as the
    /// phone types it: the ; and : of the PC's p key (what it types before the key is read) are p and P, and a mark is
    /// taken only for one typed exactly that it replaces; nil if the text holds any other mark.
    private func pcText(_ text: String, replacing d: Int, typing own: Edit? = nil) -> String? {
        var typed: [Character: Int] = [:]
        var replaced = Array(line.typed.suffix(max(0, d)))
        if case let .text(t)? = own { replaced += t }
        for c in replaced where NaimerColumns.marks.contains(c) { typed[c, default: 0] += 1 }
        var out = ""
        for c in text {
            let c: Character = c == ";" ? "p" : c == ":" ? "P" : c
            if NaimerColumns.marks.contains(c) {
                guard let n = typed[c], n > 0 else { return nil }
                typed[c] = n - 1
            }
            out.append(c)
        }
        return out
    }

    /// The PC put a mark where none was typed, or would go on with a word it knows as it was before it was corrected
    /// here: its change is not taken. The key answered (if any) and the keys still
    /// waiting are typed as touched, and the PC reads the field again from there.
    private func refused(typing literal: Edit?) {
        if let literal { performLocal(literal) }
        flushPendingLocally(resync: true)
    }

    private func timedOut(_ id: Int) {
        guard pending[id] != nil else { return }
        // stalled first, so the keys still waiting go to the iPhone's decoder when there is one
        link.probe()
        if !pending.isEmpty { flushPendingLocally(resync: true) }
        publish()
    }

    // ---- the field

    private func snapshot() -> Snapshot {
        Snapshot(before: host.before ?? "", after: host.after ?? "", document: host.document)
    }

    private func verifyContext() -> Bool {
        guard selection == nil, hostSelection.isEmpty else { return false }
        return snapshot() == expected
    }

    private func sendAbove() {
        let now = snapshot()
        expected = now
        line = PCLine()
        link.send(["t": "above", "before": now.before, "after": now.after])
    }

    /// The text or the cursor moved, or another field took over: the PC starts over from what is there now (not while
    /// the normal keyboard is up: it gets the field when the ten columns come back).
    private func resync() {
        if link.connected, exact == .off {
            link.send(["t": "break", "why": "mouse"])
            sendAbove()
        } else {
            expected = snapshot()
            line = PCLine()
        }
    }

    private func cancelPending() {
        for item in pending.values { item.timeout.cancel() }
        pending.removeAll()
        afterPending.removeAll()
        localBacklog.removeAll()
        localWait?.cancel()
        localWait = nil
    }

    private func runAfterPending() {
        let work = afterPending
        afterPending.removeAll()
        run(work)
    }

    private func run(_ work: [Waiting]) {
        for (index, item) in work.enumerated() {
            behind = work[(index + 1)...].map(\.length)
            item.run()
        }
    }

    /// Types the keys still waiting for the PC as they read here, in order, if the field is still as they left it.
    private func flushPendingLocally(resync: Bool) {
        let items = pending.keys.sorted().compactMap { pending[$0] }
        for item in items { item.timeout.cancel() }
        pending.removeAll()
        let hadPending = !items.isEmpty
        var toDecoder: [LocalInput] = []
        if hadPending, exact != .on, verifyContext() {
            for item in items where item.epoch == epoch && item.document == host.document {
                if isLocal {
                    toDecoder += item.local
                } else {
                    performLocal(item.literal)
                }
            }
        }
        if toDecoder.isEmpty {
            let waiting = afterPending
            afterPending.removeAll()
            if resync || hadPending {
                epoch += 1
                acceptPosts = false
                self.resync()
            }
            // after the PC starts over: a key sent before would belong to the run that just ended
            run(waiting)
        } else {
            // the PC's run ends where its last answer left the field; the keys it never answered start the iPhone's
            epoch += 1
            acceptPosts = false
            self.resync()
            // one decode for them all, not one for the first key alone
            toDecoder.forEach { localInput($0, request: false) }
            requestDecode()
            runAfterPending()
        }
    }

    private func externalChange() {
        ownSpace = false
        cancelPending()
        epoch += 1
        acceptPosts = false
        learnCorrected()
        resync()
    }

    private func noteLocalEdit() {
        lastLocalEdit = scheduler.now
        expected = snapshot()
        let stamp = lastLocalEdit
        // some hosts tell the proxy about an edit (above all a cursor move) a moment later
        scheduler.after(0.12) { [weak self] in
            guard let self, self.lastLocalEdit == stamp, !self.applying, self.hostSelection.isEmpty,
                  self.host.document == self.expected?.document else { return }
            self.expected = self.snapshot()
        }
    }

    private func performLocal(_ edit: Edit) {
        applying = true
        switch edit {
        case let .text(text):
            if !text.isEmpty { host.insert(text) }
            line.append(text)
        case .delete:
            host.deleteBackward()
            _ = line.replace(1, "")
        case .spaceThere:
            line.takeSpace()
        }
        applying = false
        noteLocalEdit()
    }

    /// The PC's change: delete `d` characters before the cursor, type `text`. Never past the start of its run, nor into
    /// a corrected word or one chosen by hand (`closed`, `space`: PCLine.replace).
    private func replaceLocal(_ d: Int, _ text: String, closed: Bool = false, space: Bool = false) -> Bool {
        guard let change = line.replace(d, text, closed: closed, space: space) else { return false }
        applying = true
        for _ in 0..<change.delete { host.deleteBackward() }
        if !change.insert.isEmpty { host.insert(change.insert) }
        applying = false
        noteLocalEdit()
        return true
    }

    /// Whether the last character of the PC's line may go with the line still the PC's.
    private var deletable: Bool {
        var line = self.line
        return line.typed.isEmpty || line.replace(1, "") != nil
    }

    /// Rewrites `old`, right before the cursor, as `new`: only from the first character that changes.
    private func rewrite(_ old: [Character], _ new: [Character]) {
        var same = 0
        while same < old.count, same < new.count, old[same] == new[same] { same += 1 }
        guard same < old.count || same < new.count else { return }
        applying = true
        for _ in same..<old.count { host.deleteBackward() }
        if same < new.count { host.insert(String(new[same...])) }
        applying = false
        noteLocalEdit()
    }

    // ---- slips of the thumb

    /// Types what the key `id` types online: a space, a mark or return corrects the word it closes first, unless a
    /// backspace typed since takes it back.
    private func typeOwn(_ edit: Edit, key id: Int) {
        guard case let .text(text) = edit, let closer = text.first, ClosedWord.closes(closer), !takenBack(id) else {
            performLocal(edit)
            return
        }
        let corrected = correctWord(before: 0)
        performLocal(edit)
        undo = corrected.map { Undo(typed: $0.typed, word: $0.word, after: $0.after + [closer], signature: $0.signature) }
    }

    /// Whether the keys typed after the key `id`, all still waiting, delete the character it types: nobody saw the word
    /// it closed corrected, and it is open again.
    private func takenBack(_ id: Int) -> Bool {
        let sent = pending.keys.filter { $0 > id }.sorted().compactMap { pending[$0]?.own.length }
        return Self.takesBack(1, sent + afterPending.map(\.length) + behind + exactBacklog.map(\.length))
    }

    /// Whether edits adding `lengths` characters each ever delete the first of the `count` typed before them.
    private static func takesBack(_ count: Int, _ lengths: [Int]) -> Bool {
        var left = count
        for length in lengths {
            left += length
            if left <= 0 { return true }
        }
        return false
    }

    /// Corrects in the field the word the PC's line ends with, `count` characters before the cursor (what closed it).
    private func correctWord(before count: Int) -> Undo? {
        let shown = line.shown
        let before = Array(host.before ?? "")
        // the proxy may give less than the line: only its paragraph
        let whole = before.count >= shown.count
        let text = whole ? before : shown
        let floor = whole ? before.count - shown.count : 0
        guard let word = ClosedWord(endOf: Array(text.dropLast(count)), from: floor), whole || word.range.lowerBound > 0,
              !line.endsCorrected(after: text.count - word.range.upperBound),
              let meant = correction(of: word, in: text, reread: false) else { return nil }
        let typed = Array(text[word.range]), after = Array(text[word.range.upperBound...])
        rewrite(typed + after, meant.text + after)
        profile.corrected(word.signature, to: meant.signature)
        line.correct(count: typed.count, after: after.count, to: meant.text)
        return Undo(typed: typed, word: meant.text, after: after, signature: word.signature)
    }

    /// What `word` of `text` was meant to be, if that is sure enough: its columns, and its spelling in the word's case.
    /// `touches`: where its keys were touched, empty if that is not known.
    private func correction(of word: ClosedWord, touches: [Double?] = [], in text: [Character],
                            reread: Bool) -> (signature: [UInt8], text: [Character])? {
        guard let corrector, !profile.protects(word.signature),
              let meant = corrector.correction(for: word.signature, touches: touches,
                                               after: String(text[..<word.range.lowerBound].suffix(Self.contextLimit)),
                                               context: local?.context, reread: reread) else { return nil }
        return (meant.signature, Array(SelectionWord.styled(meant.word, like: String(text[word.range]))))
    }

    /// Backspace right after a correction: the word as typed again, what closed it still there. True if it did that.
    private func undoCorrection() -> Bool {
        guard pending.isEmpty, localBacklog.isEmpty, verifyContext() else { return false }
        if localRun.epoch == epoch, let was = localRun.undoable {
            let shown = localRun.shown
            localRun.undoCorrection()
            rewrite(shown, localRun.shown)
            profile.keep(was.signature)
            requestDecode()
            return true
        }
        guard let undo, (host.before ?? "").hasSuffix(String(undo.word + undo.after)) else { return false }
        self.undo = nil
        rewrite(undo.word + undo.after, undo.typed + undo.after)
        profile.keep(undo.signature)
        if !line.uncorrect(undo.word) {
            // the line it was in is over: whoever reads the next keys reads the field again
            epoch += 1
            acceptPosts = false
            resync()
        }
        return true
    }

    /// Backspace over a correction on show once the keys still waiting for the PC are answered (a letter typed after it
    /// and its backspace): it takes the correction back then, what is typed next behind it.
    private func undoOnceAnswered(shifted: Bool) -> Bool {
        guard let undo, online, !pending.isEmpty, verifyContext() else { return false }
        let waiting = pending.keys.sorted().compactMap { pending[$0]?.own.length } + afterPending.map(\.length)
        let deleted = -waiting.reduce(0, +)
        guard deleted >= 0, !Self.takesBack(deleted + 1, waiting),
              (host.before ?? "").dropLast(deleted).hasSuffix(String(undo.word + undo.after)) else { return false }
        afterPending.append(Waiting(.delete) { [weak self] in
            guard let self, !self.undoCorrection() else { return }
            guard self.online else {
                self.typeOffline(.delete, [.delete])
                return
            }
            self.sendKey(code: PCKey.delete, mods: shifted ? 1 : 0, own: .delete, literal: .delete, local: [.delete])
            self.keyUp(PCKey.delete)
        })
        return true
    }

    // ---- the host's callbacks (text or selection changed)

    func hostChanged() {
        guard visible, !applying else { return }
        if !hostSelection.isEmpty {
            refreshSelection()
            return
        }
        if selection != nil {
            selectionEnded()
            return
        }
        if scheduler.now - lastLocalEdit < Self.echoWindow { return }
        if snapshot() == expected { return }
        externalChange()
        publish()
    }

    private func refreshSelection() {
        let selected = hostSelection
        guard !selected.isEmpty else {
            if selection != nil { selectionEnded() }
            return
        }
        if let selection, selection.full == selected {
            publish()
            return
        }
        startSelection(selected)
    }

    private func startSelection(_ selected: String) {
        learnCorrected()
        ownSpace = false
        line = PCLine()
        // keys of the normal keyboard still waiting were typed before the selection: they must not replace it
        exactBacklog.removeAll()
        cancelPending()
        epoch += 1
        acceptPosts = false
        if link.connected { link.send(["t": "break", "why": "mouse"]) }
        let word = SelectionWord.parse(selected)
        selection = Selection(full: selected, word: word, candidates: word.map(offers) ?? [])
        publish()
    }

    /// The alternatives of a selected word. One the typo corrector wrote may have been meant to be another: the words the
    /// keys typed stand for come first (its own keys are not those).
    private func offers(for word: SelectionWord) -> [String] {
        let same = alternatives(word.token)
        guard let typed = profile.typed(for: Array(word.signature.utf8)) else { return same }
        let selected = word.token.precomposedStringWithCanonicalMapping.lowercased()
        let meant = alternatives(typed.map { NaimerColumns.homeLetters[Int($0) - 48] }.joined()).filter { $0 != selected }
        return Array((meant + same.filter { !meant.contains($0) }).prefix(Self.offered))
    }

    private func selectionEnded() {
        selection = nil
        cancelPending()
        epoch += 1
        acceptPosts = false
        resync()
        publish()
    }

    // ---- suggestions for the word being typed

    /// Shows what the word being typed may be, or none; never under a finger, nor while its keys are still being read
    /// (what shows for the keys before stays).
    private func publishSuggestions() {
        if held?.epoch != epoch || exact != .off || selection != nil { held = nil }
        guard held == nil, let new = currentSuggestions(), new != suggestions else { return }
        suggestions = new
        onSuggestions(new)
    }

    /// nil: as they are.
    private func currentSuggestions() -> [String]? {
        let was = open
        open = nil
        guard let corrector, visible, exact == .off, selection == nil else { return [] }
        let read: Bool
        if online {
            read = pending.isEmpty && afterPending.isEmpty
            guard read || pending.values.allSatisfy({ $0.own.keepsWordOpen }) && afterPending.allSatisfy(\.keepsWordOpen)
            else { return [] }
        } else {
            guard isLocal, localRun.epoch == epoch, localBacklog.isEmpty, localRun.shown.last?.isLetter == true else { return [] }
            read = localRun.settled
        }
        guard read else {
            open = was
            return was?.epoch == epoch ? nil : []
        }
        guard let now = openWord() else { return [] }
        open = now
        if now == was { return nil }
        let words = corrector.suggestions(for: String(now.word), typed: now.signature, touches: now.touches, after: now.line,
                                          context: local?.context, chosen: profile.word(for: now.signature),
                                          slip: !online && localOpen.keys == localRun.keys ? localOpen.word : nil)
        guard let was, was.epoch == epoch, was.signature == now.signature, was.touches == now.touches else { return words }
        return was.line == now.line ? TypoCorrector.steady(words, over: suggestions) : words
    }

    /// The word before the cursor, if every letter of it was typed on the columns since the PC's line or the iPhone's run
    /// began, and it is a word that may be read otherwise (no address, number or compound, no letters after the cursor).
    private func openWord() -> Open? {
        let typed = online ? line.shown : localRun.shown
        guard typed.last?.isLetter == true, let expected, expected.after.first?.isLetter != true else { return nil }
        let head = expected.before.suffix(typed.count + Self.contextLimit).dropLast(typed.count)
        let text = Array(head) + typed
        guard let word = ClosedWord(openAt: text, from: head.count),
              TypoCorrector.lengths.upperBound >= word.signature.count else { return nil }
        let start = word.range.lowerBound - head.count
        var touches: [Double?] = []
        if online {
            if places.map(\.column) == word.signature { touches = places.map(\.touch) }
        } else {
            guard !localRun.pinned[start...].contains(true) else { return nil }
            touches = Array(localRun.touches[start...])
        }
        return Open(epoch: epoch, word: Array(text[word.range]), signature: word.signature, touches: touches,
                    line: String(text[..<word.range.lowerBound].suffix(Self.contextLimit)))
    }

    /// A finger went down on suggestion `index`: it is for that word, whatever is read until it lifts.
    func holdSuggestion(_ index: Int) {
        // one still held by another finger goes first
        takeSuggestion()
        guard suggestions.indices.contains(index) else { return }
        held = (suggestions[index], epoch, keysTyped)
    }

    /// The finger lifted on it, or another key went down: the word is written, unless it is not the one touched any more.
    func takeSuggestion() {
        guard let held else { return }
        self.held = nil
        if held.epoch == epoch, held.keys == keysTyped {
            suggestionTakenAt = scheduler.now
            suggest(held.text)
        }
        publish()
    }

    /// The finger slid away, or the options went.
    func dropSuggestion() {
        guard held != nil else { return }
        held = nil
        publish()
    }

    /// Writes `word` over the one being typed, once its last keys are read.
    private func suggest(_ word: String) {
        if isLocal {
            localInput(.suggestion(word))
        } else if pending.isEmpty, afterPending.isEmpty {
            write(word, inRun: false)
        } else {
            let letters = (host.before ?? "").reversed().prefix { $0.isLetter }.count
            let typed = pending.values.reduce(letters) { $0 + $1.own.length } + afterPending.reduce(0) { $0 + $1.length }
            afterPending.append(Waiting(suggestionAdding: word.count + 1 - typed) { [weak self] in self?.suggest(word) })
        }
    }

    /// `word` and a space in place of the letters before the cursor, chosen by hand: whoever reads the next keys leaves it
    /// and goes on reading the words before it, and the same keys are read as it, or left as they are, from then on.
    /// `inRun`: it is the last word of the iPhone's run, not of the PC's line.
    private func write(_ word: String, inRun: Bool) {
        guard verifyContext() else {
            externalChange()
            return
        }
        let typed = Array((host.before ?? "").reversed().prefix { $0.isLetter }.reversed())
        guard !typed.isEmpty else { return }
        let chosen = Array(word)
        rewrite(typed, chosen + " ")
        if typed != chosen {
            profile.learn(word.lowercased())
        } else if let corrector, let signature = NaimerColumns.signature(for: word).map({ Array($0.utf8) }), !corrector.knows(signature) {
            profile.keep(signature)
        }
        undo = nil
        ownSpace = true
        if inRun {
            if localRun.choose(chosen, over: typed.count) { return }
        } else if link.isReady, line.choose(chosen, over: typed.count) {
            return
        }
        // the word began before the run or the line (another one read its first keys): the next one starts after it
        epoch += 1
        acceptPosts = false
        resync()
    }

    /// `edit` is typed now: whether the space a suggestion put right before the cursor goes for it, a mark. Asked once,
    /// by the first key after the suggestion.
    private func takesOwnSpace(_ edit: Edit) -> Bool {
        guard ownSpace else { return false }
        ownSpace = false
        guard case let .text(text) = edit, ClosedWord.takesSpace(text), verifyContext() else { return false }
        return host.before?.last == " "
    }

    /// The space a suggestion put, which the PC was not told of, goes from the field.
    private func dropSpaceThere() {
        line.dropSpace()
        applying = true
        host.deleteBackward()
        applying = false
        noteLocalEdit()
    }

    /// The PC is told of the space a suggestion put, in the field already, if it was not yet: another key is typed after it.
    private func tellSpaceThere() {
        guard line.spaced, pending.isEmpty else { return }
        send(code: PCKey.space, mods: 0, own: .spaceThere, literal: .spaceThere, local: [], rep: false)
        keyUp(PCKey.space)
    }

    // ---- the strip and the normal keyboard

    /// Replaces the selected word with `candidate` (in the selection's case), keeping the punctuation around it.
    func pick(_ candidate: String) {
        guard let selection, let word = selection.word else { return }
        guard hostSelection == selection.full else {
            refreshSelection()
            return
        }
        cancelPending()
        epoch += 1
        acceptPosts = false
        ownSpace = false
        self.selection = nil
        applying = true
        host.insert(word.prefix + SelectionWord.styled(candidate, like: word.token) + word.suffix)
        applying = false
        // a word the typo corrector wrote was not the one meant: those keys are left alone from then on
        let written = Array(word.signature.utf8)
        if NaimerColumns.signature(for: candidate) != word.signature, let typed = profile.typed(for: written) { profile.keep(typed) }
        profile.learn(candidate)
        noteLocalEdit()
        resync()
        publish()
    }

    /// Redigitar: the normal keyboard comes up with the word still selected (nothing is deleted); the first letter
    /// typed replaces only the word.
    func retype() {
        guard let selection, selection.word != nil, exact == .off else { return }
        guard hostSelection == selection.full else {
            refreshSelection()
            return
        }
        enterExact()
    }

    /// The ABC key: the normal keyboard, whose keys type themselves (no PC, no decoder), until "10 colunas". The ten
    /// columns' keys still being read are read first (at most `answerWait`); keys typed meanwhile wait behind them.
    func enterExact() {
        guard exact == .off else { return }
        takeSuggestion()
        exact = .waiting
        exactWait?.cancel()
        exactWait = scheduler.after(Self.answerWait) { [weak self] in
            self?.settleExact(force: true)
            self?.publish()
        }
        publish()
    }

    /// "10 colunas": the ten columns again, from the field as it is (the PC, or the iPhone's decoder, reads it anew).
    func leaveExact() {
        guard exact != .off else { return }
        // keys still waiting are typed first: none is lost
        settleExact(force: true)
        learnCorrected()
        exact = .off
        cancelPending()
        epoch += 1
        acceptPosts = false
        resync()
        publish()
    }

    /// The normal keyboard was waiting for the ten columns' last keys: once the PC has answered them and the iPhone's
    /// decoder has read them (or, `force`, now: the PC's unanswered keys typed as touched, the decoder's run left as it
    /// shows), the PC's line and the decoder's run end there and the keys typed meanwhile are typed, in order.
    private func settleExact(force: Bool = false) {
        guard exact == .waiting else { return }
        if force {
            if !pending.isEmpty { flushPendingLocally(resync: false) }
            drainLocalBacklog(force: true, request: false)
        } else {
            guard pending.isEmpty, localBacklog.isEmpty, localRun.epoch != epoch || localRun.settled else { return }
        }
        exactWait?.cancel()
        exactWait = nil
        exact = .on
        cancelPending()
        // nothing the PC or the decoder says later reaches the field
        if link.connected { link.send(["t": "break", "why": "key"]) }
        epoch += 1
        acceptPosts = false
        expected = snapshot()
        line = PCLine()
        let backlog = exactBacklog
        exactBacklog.removeAll()
        backlog.forEach(typeExact)
    }

    /// A key of the normal keyboard (or of the 123 plane while it is up): typed now, or behind the columns' last keys.
    private func exactDown(_ edit: Edit) {
        if exact == .waiting {
            exactBacklog.append(edit)
        } else {
            typeExact(edit)
        }
    }

    /// Types a key of the normal keyboard. Over a selected word a letter replaces only the word (spaces and
    /// punctuation selected around it stay, the cursor before them) and starts a correction; any other key replaces
    /// the whole selection, as on any keyboard (delete deletes it).
    private func typeExact(_ edit: Edit) {
        let selected = hostSelection
        if selected.isEmpty {
            noteCorrected(edit)
            typeLiterally(edit)
            return
        }
        learnCorrected()
        ownSpace = false
        selection = nil
        applying = true
        switch edit {
        case let .text(text):
            if Self.isWord(text), let word = SelectionWord.parse(selected) {
                host.insert(word.replacingToken(with: text))
                let back = word.cursorOffsetBeforeSuffix
                if back > 0 { host.moveCursor(by: -back) }
                corrected = Array(text)
            } else {
                host.insert(text)
            }
        case .delete:
            host.deleteBackward()
        case .spaceThere:
            break
        }
        applying = false
        line = PCLine()
        noteLocalEdit()
    }

    /// A key that types itself, with no PC and no decoder.
    private func typeLiterally(_ edit: Edit) {
        if takesOwnSpace(edit) { performLocal(.delete) }
        performLocal(edit)
    }

    private static func isWord(_ text: String) -> Bool {
        !text.isEmpty && text.allSatisfy { $0.isLetter }
    }

    /// A key typed after a correction began: letters extend it, delete shortens it, anything else ends it.
    private func noteCorrected(_ edit: Edit) {
        guard let word = corrected else { return }
        switch edit {
        case let .text(text) where Self.isWord(text):
            corrected = word + Array(text)
        case .delete where !word.isEmpty:
            corrected = Array(word.dropLast())
        default:
            learnCorrected()
        }
    }

    /// A word typed over a selected word is kept for the decoder, as a picked alternative is.
    private func learnCorrected() {
        if let word = corrected, let parsed = SelectionWord.parse(String(word)) { profile.learn(parsed.token) }
        corrected = nil
    }

    // ---- keys

    func press(_ key: TypedKey) {
        // a finger still on a suggestion went down first: it goes in before the key
        takeSuggestion()
        keysTyped += 1
        switch key {
        case let .letter(letter, column, touch):
            letterDown(letter, column: column, touch: touch)
        case let .exact(letter):
            let shifted = takeShift()
            if exact != .off { exactDown(.text(shifted ? letter.uppercased() : letter)) }
        case let .symbol(text, code, shift):
            symbolDown(text, code: code, shift: shift)
        case .space:
            whitespaceDown(" ", code: PCKey.space)
        case .enter:
            whitespaceDown("\n", code: PCKey.enter)
        case .delete:
            deleteDown()
        }
        publish()
    }

    func release(_ key: TypedKey) {
        switch key {
        case let .letter(_, column, _):
            keyUp(NaimerColumns.pcCodes[column])
        case .exact:
            break
        case let .symbol(_, code, _):
            if let code { keyUp(code) }
        case .space:
            keyUp(PCKey.space)
        case .enter:
            keyUp(PCKey.enter)
        case .delete:
            deleteRepeat?.cancel()
            deleteRepeat = nil
            keyUp(PCKey.delete)
        }
    }

    /// Shift, as on the PC: held it shifts the keys typed meanwhile; tapped alone, the next letter. The PC sees both
    /// Shift keys too, for its gestures (left then right changes the last word, and so on).
    func shiftDown(_ code: UInt16) {
        guard !shiftsHeld.contains(code) else { return }
        shiftsHeld.insert(code)
        shiftAlone = shiftsHeld.count == 1
        if online {
            // both Shift keys held are a gesture: a key told between them would break it
            tellSpaceThere()
            link.send(["t": "shift", "code": Int(code), "down": true, "time": scheduler.now])
            pcShiftSent.insert(code)
        }
        publish()
    }

    func shiftUp(_ code: UInt16) {
        guard shiftsHeld.contains(code) else { return }
        let alone = shiftAlone && shiftsHeld.count == 1
        shiftsHeld.remove(code)
        shiftAlone = false
        if pcShiftSent.remove(code) != nil {
            link.send(["t": "shift", "code": Int(code), "down": false, "time": scheduler.now])
        }
        if alone { oneShot.toggle() }
        publish()
    }

    private func takeShift() -> Bool {
        shiftAlone = false
        let shifted = shiftActive
        oneShot = false
        return shifted
    }

    /// Typing over a selection on the ten columns, or deleting one: the selection goes first, as on any keyboard. True
    /// if it did.
    private func clearSelectionForTyping() -> Bool {
        guard !hostSelection.isEmpty else { return false }
        learnCorrected()
        ownSpace = false
        cancelPending()
        epoch += 1
        acceptPosts = false
        selection = nil
        applying = true
        host.deleteBackward()
        applying = false
        noteLocalEdit()
        resync()
        return true
    }

    private func letterDown(_ letter: String, column: Int, touch: Double?) {
        let shifted = takeShift()
        let typed = shifted ? letter.uppercased() : letter
        if exact != .off {
            exactDown(.text(typed))
            return
        }
        _ = clearSelectionForTyping()
        let inputs = letterInputs(letter, typed: typed, column: column, shifted: shifted, touch: touch)
        guard online else {
            typeOffline(.text(typed), inputs)
            local?.prepareContext()
            return
        }
        local?.prepareContext()
        guard NaimerColumns.columnLetters[column].contains(letter) else {
            // an accented letter of the 123 plane: the PC has no key that types it exactly
            typeHere(typed)
            return
        }
        let home = NaimerColumns.homeLetters[column]
        sendKey(code: NaimerColumns.pcCodes[column], mods: shifted ? 1 : 0, own: .text(shifted ? home.uppercased() : home),
                literal: .text(typed), local: inputs)
    }

    /// A letter for the iPhone's decoder: its column's key (shifted: upper case) showing the letter touched, or, for an
    /// accented letter of the 123 plane, the letter itself, kept as typed.
    private func letterInputs(_ letter: String, typed: String, column: Int, shifted: Bool, touch: Double?) -> [LocalInput] {
        guard NaimerColumns.columnLetters[column].contains(letter), let shown = typed.first else {
            return LocalInput.pinned(typed)
        }
        let key = LocalRun.columnKeys[column]
        return [.key(shifted ? Character(key.uppercased()) : key, shown: shown, pinned: false, touch: touch)]
    }

    private func symbolDown(_ text: String, code: UInt16?, shift: Bool) {
        // a character is itself whatever Shift is: a Shift tapped is used up, and the PC is not told of it (it would
        // keep another character in its line, 1 as !)
        _ = takeShift()
        if exact != .off {
            exactDown(.text(text))
            return
        }
        _ = clearSelectionForTyping()
        guard online else {
            typeOffline(.text(text), LocalInput.pinned(text))
            return
        }
        guard let code else {
            // the PC has no key for it (it is on one of its ten)
            typeHere(text)
            return
        }
        sendKey(code: code, mods: shift ? 1 : 0, own: .text(text), literal: .text(text),
                local: LocalInput.pinned(text))
    }

    /// A character of the 123 plane the PC has no key for: typed here exactly once the keys before it are, ending the
    /// PC's line (it reads the field again from there).
    private func typeHere(_ text: String) {
        guard pending.isEmpty, afterPending.isEmpty else {
            afterPending.append(Waiting(.text(text)) { [weak self] in self?.typeHere(text) })
            return
        }
        guard online else {
            typeOffline(.text(text), LocalInput.pinned(text))
            return
        }
        epoch += 1
        acceptPosts = false
        link.send(["t": "break", "why": "key"])
        if takesOwnSpace(.text(text)) {
            performLocal(.delete)
            line = PCLine()
        }
        typeOwn(.text(text), key: nextID)
        sendAbove()
    }

    private func whitespaceDown(_ text: String, code: UInt16) {
        let shifted = takeShift()
        if exact != .off {
            exactDown(.text(text))
            return
        }
        _ = clearSelectionForTyping()
        let input: LocalInput = text == "\n" ? .enter : .key(" ", shown: " ", pinned: false)
        if online {
            sendKey(code: code, mods: shifted ? 1 : 0, own: .text(text), literal: .text(text), local: [input])
            return
        }
        typeOffline(.text(text), [input])
    }

    private func deleteDown() {
        let shifted = takeShift()
        // deleting a selection is the whole key: no repeat into the text before it
        if exact != .waiting, clearSelectionForTyping() { return }
        if exact != .off || !undoCorrection() && !undoOnceAnswered(shifted: shifted) {
            deleteOnce(shifted: shifted, rep: false)
        }
        deleteRepeat?.cancel()
        deleteRepeat = scheduler.after(Self.repeatDelay) { [weak self] in self?.repeatDelete() }
    }

    private func repeatDelete() {
        keysTyped += 1
        deleteOnce(shifted: false, rep: true)
        deleteRepeat = scheduler.after(Self.repeatEvery) { [weak self] in self?.repeatDelete() }
        publish()
    }

    private func deleteOnce(shifted: Bool, rep: Bool) {
        if exact != .off {
            exactDown(.delete)
        } else if online {
            sendKey(code: PCKey.delete, mods: shifted ? 1 : 0, own: .delete, literal: .delete, local: [.delete], rep: rep)
        } else {
            typeOffline(.delete, [.delete])
        }
    }

    /// No PC to type for the key: the iPhone's decoder reads it, or it types itself.
    private func typeOffline(_ edit: Edit, _ local: [LocalInput]) {
        if isLocal {
            local.forEach { localInput($0) }
        } else {
            typeLiterally(edit)
        }
    }

    /// A key for the PC, in order: behind a character typed here that still waits for the keys before it (typeHere), it
    /// waits too, and is told as pressed and lifted at once (or typed here, if the PC is gone by then).
    private func sendKey(code: UInt16, mods: Int, own: Edit, literal: Edit, local: [LocalInput], rep: Bool = false) {
        guard afterPending.isEmpty else {
            afterPending.append(Waiting(own) { [weak self] in
                guard let self else { return }
                guard self.online else {
                    self.typeOffline(literal, local)
                    return
                }
                self.sendKey(code: code, mods: mods, own: own, literal: literal, local: local, rep: rep)
                if !rep { self.keyUp(code) }
            })
            return
        }
        if ownSpace, line.spaced, pending.isEmpty {
            // the PC knows nothing of the space: it goes without a word to it
            if own == .delete, verifyContext() {
                ownSpace = false
                dropSpaceThere()
                return
            }
            if takesOwnSpace(own) { dropSpaceThere() }
        } else if case let .text(text) = own, ownSpace, ClosedWord.takesSpace(text) {
            // the PC has it in its line, or in the text before it: the mark ends both
            typeHere(text)
            return
        }
        ownSpace = false
        tellSpaceThere()
        if pending.isEmpty, own.keepsWordOpen, line.endsCorrected(after: 0) {
            // the space after a word chosen was deleted, and that word is typed on or into: the PC reads it as it is
            epoch += 1
            acceptPosts = false
            resync()
        }
        send(code: code, mods: mods, own: own, literal: literal, local: local, rep: rep)
    }

    private func send(code: UInt16, mods: Int, own: Edit, literal: Edit, local: [LocalInput], rep: Bool) {
        nextID += 1
        let id = nextID
        let timeout = scheduler.after(Self.answerWait) { [weak self] in self?.timedOut(id) }
        pending[id] = Pending(own: own, literal: literal, local: local, timeout: timeout, epoch: epoch,
                              document: host.document, generation: link.generation)
        if !rep { pcDown[code, default: 0] += 1 }
        link.send(["t": "key", "id": id, "code": Int(code), "mods": mods, "rep": rep, "time": scheduler.now])
    }

    private func keyUp(_ code: UInt16) {
        guard let count = pcDown[code], count > 0 else { return }
        if count == 1 {
            pcDown.removeValue(forKey: code)
        } else {
            pcDown[code] = count - 1
        }
        link.send(["t": "up", "code": Int(code), "time": scheduler.now])
    }

    // ---- the iPhone's decoder

    /// Characters of the field before the run that the decoder reads as context (the proxy gives a few hundred).
    static let contextLimit = 128

    /// One key for the iPhone's decoder, in order: behind a return or a suggestion still waiting, it waits too, and a
    /// delete takes back the last one waiting (the return or the suggestion, in the end). Without `request`, the caller
    /// asks for the decode once its keys are all in.
    private func localInput(_ input: LocalInput, force: Bool = false, request: Bool = true) {
        if !localBacklog.isEmpty, !force {
            guard input == .delete else {
                localBacklog.append(input)
                return
            }
            localBacklog.removeLast()
            guard localBacklog.isEmpty else { return }
            localWait?.cancel()
            localWait = nil
            if localRun.epoch == epoch, verifyContext() {
                let shown = localRun.shown
                localRun.reopen()
                rewrite(shown, localRun.shown)
                if request { requestDecode() }
            }
            return
        }
        if localRun.epoch != epoch {
            startLocalRun()
        } else if !localRun.keys.isEmpty, !verifyContext() {
            // the field moved and the host has not said so yet: the run so far stays as it is
            externalChange()
            if case .suggestion = input { return }
            startLocalRun()
        }
        switch input {
        case let .key(key, shown, pinned, touch):
            if takesOwnSpace(.text(String(shown))) {
                performLocal(.delete)
                localRun.removeLast()
            }
            performLocal(.text(String(shown)))
            localRun.append(key, shown: shown, pinned: pinned, touch: touch)
            if request { requestDecode() }
        case .delete:
            ownSpace = false
            performLocal(.delete)
            if !localRun.keys.isEmpty {
                localRun.removeLast()
                if request { requestDecode() }
            }
        case .enter:
            ownSpace = false
            if !force, localRun.settled {
                if corrector != nil, localReadsSlips {
                    // the decoder read the last word as still open: it reads it again as closed, return waits
                    localRun.readAgain()
                } else {
                    correctLocalWords(ending: true)
                }
            }
            if force || localRun.settled {
                let last = localRun.undoable
                let shown = localRun.shown
                performLocal(.text("\n"))
                undo = last.map { Undo(typed: $0.typedShown, word: Array(shown[$0.range]),
                                       after: shown[$0.range.upperBound...] + ["\n"], signature: $0.signature) }
                startLocalRun()
            } else {
                // a chat app may send the line at once: its last word is decoded first
                waitLocally(.enter, request: request)
            }
        case let .suggestion(word):
            // its last letters are read first: what showed may not be the whole word
            if force || localRun.settled {
                write(word, inRun: true)
                if request { requestDecode() }
            } else {
                waitLocally(input, request: request)
            }
        }
    }

    /// `input` waits for the run to be decoded, at most `answerWait`.
    private func waitLocally(_ input: LocalInput, request: Bool) {
        localBacklog.append(input)
        if request { requestDecode() }
        localWait?.cancel()
        localWait = scheduler.after(Self.answerWait) { [weak self] in
            self?.drainLocalBacklog(force: true)
            self?.publish()
        }
    }

    /// A new run from the cursor: what is before it is context, fixed.
    private func startLocalRun() {
        runSerial += 1
        localRun = LocalRun(epoch: epoch, serial: runSerial)
    }

    /// Types a waiting return or suggestion and the keys behind it once its run is decoded (or, forced, as it is now), then
    /// asks for one decode of them (`request`: not when the run ends right after, as the PC or the normal keyboard takes
    /// over: none of them waits again then).
    private func drainLocalBacklog(force: Bool, request: Bool = true) {
        guard !localBacklog.isEmpty, force || localRun.epoch != epoch || localRun.settled else { return }
        localWait?.cancel()
        localWait = nil
        let items = localBacklog
        localBacklog.removeAll()
        for (index, item) in items.enumerated() { localInput(item, force: index == 0 || !request, request: false) }
        if request { requestDecode() }
    }

    /// Asks the decoder to read the run, unless it is reading one already: its answer asks again for the keys typed
    /// meanwhile, so keys are coalesced and none is left out.
    private func requestDecode() {
        guard let local, visible, !decodeBusy, localRun.epoch == epoch, !localRun.settled else { return }
        localRun.trim()
        decodeBusy = true
        let keys = localRun.keys
        let run = localRun.serial
        // slips only in the words not looked at yet (from the one the next closer may end), when they are corrected
        let unseen = keys[..<min(localRun.looked, keys.count)].lastIndex(of: " ").map { $0 + 1 } ?? 0
        let slips = corrector == nil ? nil : SlipQuery(from: unseen, closed: localBacklog.first == .enter,
                                                           touches: localRun.touches)
        local.decode(String(keys), context: localContext(), personal: profile.phrases,
                     slips: slips) { [weak self] reading in
            self?.decoded(reading, keys: keys, run: run)
        }
    }

    private func decoded(_ reading: LocalReading?, keys: [Character], run: Int) {
        decodeBusy = false
        if let reading {
            localReadsSlips = reading.slips != nil
            localOpen = (keys, reading.open)
        }
        if localRun.serial == run, localRun.epoch == epoch, visible {
            if let reading {
                switch localRun.answer(reading.text, for: keys) {
                case .stale:
                    break
                case .unusable:
                    localRun.giveUp(through: keys.count)
                case let .shown(characters):
                    if verifyContext() {
                        rewrite(localRun.shown, characters)
                        localRun.show(characters, decoded: keys.count)
                        correctLocalWords(ending: localBacklog.first == .enter && localRun.settled, reading: reading,
                                          asked: keys)
                        localRun.trim()
                    } else {
                        externalChange()
                    }
                }
            } else {
                // no weights after all: the letters stay as touched
                localRun.giveUp(through: localRun.keys.count)
            }
        }
        requestDecode()
        drainLocalBacklog(force: false)
        publish()
    }

    /// Looks at the words of the run closed since the last answer (`ending`: its last word too, return waits): the keys
    /// of a slip become those that were meant, the field shows the word, and the decoder reads the run again. A decoder
    /// that reads slips (`reading` for the keys `asked`) says which words have one; the typo corrector, otherwise.
    private func correctLocalWords(ending: Bool, reading: LocalReading? = nil, asked: [Character] = []) {
        while let closer = localRun.nextCloser(ending: ending) {
            undo = nil
            // typed on the normal keyboard while this was read, behind the return too
            let since = localRun.keys.count - closer + max(localBacklog.count, ending ? 1 : 0)
            guard corrector != nil, !Self.takesBack(since, exactBacklog.map(\.length)) else { continue }
            let head = Array(host.before ?? "").dropLast(localRun.shown.count)
            let text = Array(head) + localRun.shown[..<closer]
            guard let word = ClosedWord(endOf: text, from: head.count) else { continue }
            let range = (word.range.lowerBound - head.count)..<(word.range.upperBound - head.count)
            guard !localRun.pinned[range].contains(true) else { continue }
            let touches = Array(localRun.touches[range])
            var meant: (signature: [UInt8], text: [Character])?
            let read = reading?.slips.flatMap { slip(of: word, at: range, in: text, slips: $0, asked: asked) }
            if let read, read.sure {
                meant = (read.signature, read.text)
            } else if reading?.slips == nil || Self.correctorAlongside {
                meant = correction(of: word, touches: touches, in: text, reread: true)
                // the decoder in doubt: only what both of them read; else the word stays as typed (the one meant was among
                // the suggestions)
                if let read, meant?.signature != read.signature { meant = nil }
            }
            guard let meant else { continue }
            let shown = localRun.shown
            localRun.correct(range, typed: word.signature, closer: closer, to: meant.signature, shown: meant.text)
            rewrite(shown, localRun.shown)
            profile.corrected(word.signature, to: meant.signature)
        }
    }

    /// The decoder's reading of `word` (keys `range` of the run, as they were `asked`) as typed with a slip: the keys
    /// meant, its spelling in the word's case, and whether it is sure enough to be written; nil when it read none there,
    /// or the person kept those keys.
    private func slip(of word: ClosedWord, at range: Range<Int>, in text: [Character], slips: [TinyDecoder.Edit],
                      asked: [Character]) -> (signature: [UInt8], text: [Character], sure: Bool)? {
        guard let corrector, !profile.protects(word.signature), range.upperBound <= asked.count,
              asked[range].elementsEqual(localRun.keys[range]),
              let edit = slips.first(where: { $0.range == range }) else { return nil }
        var signature: [UInt8] = []
        for key in edit.keys.lowercased() {
            guard let column = LocalRun.columnKeys.firstIndex(of: key) else { return nil }
            signature.append(UInt8(48 + column))
        }
        return (signature, Array(SelectionWord.styled(edit.text, like: String(text[word.range]))),
                corrector.trusts(edit, for: signature, over: word.signature))
    }

    /// The text before the run, at most `contextLimit` characters of it.
    private func localContext() -> String {
        let before = Array(host.before ?? "")
        let head = before.dropLast(min(localRun.shown.count, before.count))
        return String(head.suffix(Self.contextLimit))
    }

    private func localChanged(_ state: LocalEngine.State) {
        if state == .failed, usesLocal, visible { tell("O modelo local não carregou: modo literal", 2.5) }
        publish()
    }
}
