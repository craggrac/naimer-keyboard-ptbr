// The keyboard's typing logic without UIKit, so the Linux tests drive it with a fake field and the real PC protocol.
// Online every key of a column is the same PC key (the PC picks the word and its accents); offline, without Full Access,
// while the PC loads or types with 26 keys, or while a word is being retyped, the keys type their own QWERTY letters.
// Answers are matched to keys by id (ids start at random, so an answer meant for an earlier keyboard is never taken for
// one of this one's keys) and applied only if nothing moved since the key: same field, same text around the cursor, no
// selection. A key the PC does not answer in time is typed here, and the PC counts as stalled until it is heard again,
// so the next keys do not wait as well. The PC's later changes ("post") are taken only after it answered a key of the
// current run, and its edits never reach before the run: a word corrected by hand stays as it is.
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
    /// fallback if the PC never answers); on the symbols plane, an accented letter.
    case letter(String, column: Int)
    /// Digits and punctuation: `code` is the PC key (nil: the PC has none, it is typed here), `shift` part of it.
    case symbol(String, code: UInt16?, shift: Bool)
    case space
    case enter
    case delete
}

/// What shows above the keys: nothing, the alternatives of a selected word, or the retyping banner.
enum KeyboardStrip: Equatable {
    case none
    case alternatives(SelectionWord, candidates: [String])
    /// Retyping a selected word literally: `armed` until its first letter replaces the selection.
    case retyping(armed: Bool)
}

final class KeyboardSession {
    static let answerWait: TimeInterval = 1.5
    static let repeatDelay: TimeInterval = 0.45
    static let repeatEvery: TimeInterval = 0.08
    /// The host's callbacks this soon after the keyboard's own edit are its echo, not someone else's change.
    static let echoWindow: TimeInterval = 0.15

    var onStrip: (KeyboardStrip) -> Void = { _ in }
    /// Whether the letters type themselves (shown as separate keys) or are the PC's ten keys (ten whole columns).
    var onLiteral: (Bool) -> Void = { _ in }
    var onShift: (Bool) -> Void = { _ in }
    var onToast: (String, TimeInterval) -> Void = { _, _ in }

    private(set) var strip: KeyboardStrip = .none
    private(set) var typesLiterally = true
    private(set) var shiftLit = false
    /// Full Access: without it the keyboard may not reach the PC and always types literally.
    var fullAccess = true

    let link: Link
    private let host: TextHost
    private let scheduler: Scheduler
    private let alternatives: (String) -> [String]

    enum Edit: Equatable {
        case text(String)
        case delete
    }

    private struct Pending {
        let own: Edit       // what the key types when the PC lets it through
        let literal: Edit   // what it types here if the PC never answers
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

    private struct Armed {
        let full: String
        let word: SelectionWord
        let snapshot: Snapshot
    }

    private enum Literal {
        case off
        case armed(Armed)
        case typing
    }

    private enum Phase: Equatable {
        case offline, connecting, loading, keys26, ready, stalled
    }

    private var nextID: Int
    private var pending: [Int: Pending] = [:]
    private var afterPending: [() -> Void] = []
    private var epoch = 0
    private var expected: Snapshot?
    /// Characters this keyboard typed since the PC's run began (the last "above"): its edits stay within them.
    private var runLength = 0
    private var acceptPosts = false
    private var selection: Selection?
    private var literal: Literal = .off
    private var literalPCBroken = false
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

    init(host: TextHost, link: Link, scheduler: Scheduler, alternatives: @escaping (String) -> [String]) {
        self.host = host
        self.link = link
        self.scheduler = scheduler
        self.alternatives = alternatives
        nextID = Int.random(in: 1...(1 << 40))
        link.onState = { [weak self] state in self?.linkChanged(state) }
        link.onMessage = { [weak self] message in self?.message(message) }
    }

    // ---- state the UI and the tests read

    var pendingCount: Int { pending.count }
    var isRetyping: Bool { if case .off = literal { return false } else { return true } }
    private var online: Bool { link.isReady && !isRetyping }
    private var shiftActive: Bool { !shiftsHeld.isEmpty || oneShot }
    private var hostSelection: String { host.selected ?? "" }

    private func publish() {
        let newStrip = currentStrip()
        if newStrip != strip {
            strip = newStrip
            onStrip(newStrip)
        }
        let literally = !online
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
        switch literal {
        case .armed: return .retyping(armed: true)
        case .typing: return .retyping(armed: false)
        case .off:
            guard let selection, let word = selection.word else { return .none }
            return .alternatives(word, candidates: selection.candidates)
        }
    }

    // ---- showing up and going away

    func appear() {
        visible = true
        epoch += 1
        cancelPending()
        selection = nil
        literal = .off
        literalPCBroken = false
        acceptPosts = false
        expected = snapshot()
        runLength = 0
        phase = .offline
        failureToasted = false
        if fullAccess {
            link.start()
            // shown again on a connection still up (no disappear between): it says nothing new, so start from here
            if link.isReady, phase != .ready {
                phase = .ready
                startRun()
            }
        } else {
            onToast("Sem Acesso Total: modo literal, sem PC", 3)
        }
        refreshSelection()
        publish()
    }

    func disappear() {
        visible = false
        releaseAll()
        cancelPending()
        selection = nil
        literal = .off
        literalPCBroken = false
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
                    onToast("O PC está com 26 teclas: 3 toques no Alt direito dele voltam a 10", 3)
                } else {
                    onToast("PC conectado, carregando o modelo…", 2)
                }
            }
        case .stalled:
            phase = .stalled
            if was == .ready { flushPendingLocally(resync: false) }
            if was != .stalled { onToast("O PC não respondeu: digitando aqui", 2) }
        case let .failed(why):
            phase = .offline
            flushPendingLocally(resync: false)
            pcDown.removeAll()
            pcShiftSent.removeAll()
            if visible, !failureToasted {
                failureToasted = true
                announced = false
                if link.host.isEmpty {
                    onToast("Abra o app Naimer e informe o PC; digitando literal", 3)
                } else {
                    onToast("Sem PC: modo literal (\(why))", 2.5)
                }
            }
        }
        publish()
    }

    /// The PC types for this field (again): what is around the cursor starts its line.
    private func startRun() {
        if !announced {
            announced = true
            onToast("PC conectado", 1.4)
        }
        cancelPending()
        epoch += 1
        acceptPosts = false
        if isRetyping {
            link.send(["t": "break", "why": "key"])
            literalPCBroken = true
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
              link.isReady, !isRetyping, selection == nil, hostSelection.isEmpty else { return }
        guard verifyContext() else {
            externalChange()
            return
        }
        switch way {
        case "pass":
            acceptPosts = true
            performLocal(item.own)
        case "edit":
            guard replaceLocal(d, text) else {
                externalChange()
                return
            }
            acceptPosts = true
            if then { performLocal(item.own) }
        default:
            acceptPosts = true
        }
    }

    private func applyPost(d: Int, text: String) {
        guard acceptPosts, link.isReady, !isRetyping, selection == nil, hostSelection.isEmpty else { return }
        guard verifyContext() else {
            externalChange()
            return
        }
        if d <= 0 && text.isEmpty { return }
        guard replaceLocal(d, text) else {
            externalChange()
            return
        }
    }

    private func timedOut(_ id: Int) {
        guard pending[id] != nil else { return }
        flushPendingLocally(resync: true)
        link.probe()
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
        runLength = 0
        link.send(["t": "above", "before": now.before, "after": now.after])
    }

    /// The text or the cursor moved, or another field took over: the PC starts over from what is there now.
    private func resync() {
        if link.connected {
            link.send(["t": "break", "why": "mouse"])
            sendAbove()
        } else {
            expected = snapshot()
            runLength = 0
        }
    }

    private func cancelPending() {
        for item in pending.values { item.timeout.cancel() }
        pending.removeAll()
        afterPending.removeAll()
    }

    private func runAfterPending() {
        let work = afterPending
        afterPending.removeAll()
        for item in work { item() }
    }

    /// Types the keys still waiting for the PC as they read here, in order, if the field is still as they left it.
    private func flushPendingLocally(resync: Bool) {
        let items = pending.keys.sorted().compactMap { pending[$0] }
        for item in items { item.timeout.cancel() }
        pending.removeAll()
        let hadPending = !items.isEmpty
        if hadPending, !isRetyping, verifyContext() {
            for item in items where item.epoch == epoch && item.document == host.document {
                performLocal(item.literal)
            }
        }
        runAfterPending()
        if resync || hadPending {
            epoch += 1
            acceptPosts = false
            self.resync()
        }
    }

    private func externalChange() {
        cancelPending()
        epoch += 1
        acceptPosts = false
        if case .typing = literal, snapshot().document == expected?.document {
            // a word being retyped stays literal until space, return or Concluir: only the field is read again
            expected = snapshot()
            return
        }
        if case .typing = literal {
            literal = .off
            literalPCBroken = false
        }
        resync()
    }

    private func noteLocalEdit() {
        lastLocalEdit = scheduler.now
        expected = snapshot()
        let stamp = lastLocalEdit
        // some hosts tell the proxy about an edit (above all a cursor move) a moment later
        scheduler.after(0.12) { [weak self] in
            guard let self, self.lastLocalEdit == stamp, !self.applying, self.hostSelection.isEmpty else { return }
            self.expected = self.snapshot()
        }
    }

    private func performLocal(_ edit: Edit) {
        applying = true
        switch edit {
        case let .text(text):
            if !text.isEmpty { host.insert(text) }
            runLength += text.count
        case .delete:
            host.deleteBackward()
            runLength = max(0, runLength - 1)
        }
        applying = false
        noteLocalEdit()
    }

    /// The PC's change: delete `d` characters before the cursor, type `text`. Never past the start of its run.
    private func replaceLocal(_ d: Int, _ text: String) -> Bool {
        guard d >= 0, d <= runLength else { return false }
        applying = true
        for _ in 0..<d { host.deleteBackward() }
        if !text.isEmpty { host.insert(text) }
        applying = false
        runLength += text.count - d
        noteLocalEdit()
        return true
    }

    // ---- the host's callbacks (text or selection changed)

    func hostChanged() {
        guard visible, !applying else { return }
        if !hostSelection.isEmpty {
            refreshSelection()
            return
        }
        if selection != nil || isArmed {
            selectionEnded()
            return
        }
        if scheduler.now - lastLocalEdit < Self.echoWindow { return }
        if snapshot() == expected { return }
        externalChange()
        publish()
    }

    private var isArmed: Bool { if case .armed = literal { return true } else { return false } }

    private func refreshSelection() {
        let selected = hostSelection
        guard !selected.isEmpty else {
            if selection != nil || isArmed { selectionEnded() }
            return
        }
        if let selection, selection.full == selected {
            if case let .armed(armed) = literal, snapshot() != armed.snapshot {
                literal = .off
                literalPCBroken = false
            }
            publish()
            return
        }
        startSelection(selected)
    }

    private func startSelection(_ selected: String) {
        literal = .off
        literalPCBroken = false
        cancelPending()
        epoch += 1
        acceptPosts = false
        if link.connected { link.send(["t": "break", "why": "mouse"]) }
        let word = SelectionWord.parse(selected)
        selection = Selection(full: selected, word: word, candidates: word.map { alternatives($0.token) } ?? [])
        publish()
    }

    private func selectionEnded() {
        selection = nil
        if isArmed {
            literal = .off
            literalPCBroken = false
        }
        cancelPending()
        epoch += 1
        acceptPosts = false
        resync()
        publish()
    }

    // ---- the strip: alternatives and retyping

    /// Replaces the selected word with `candidate` (in the selection's case), keeping the punctuation around it.
    func pick(_ candidate: String) {
        guard let selection, let word = selection.word, !isRetyping else { return }
        guard hostSelection == selection.full else {
            refreshSelection()
            return
        }
        cancelPending()
        epoch += 1
        acceptPosts = false
        self.selection = nil
        applying = true
        host.insert(word.prefix + SelectionWord.styled(candidate, like: word.token) + word.suffix)
        applying = false
        noteLocalEdit()
        resync()
        publish()
    }

    /// Redigitar: the next letters are typed exactly as touched; the first one replaces the selected word.
    func retype() {
        guard let selection, let word = selection.word, !isRetyping else { return }
        guard hostSelection == selection.full else {
            refreshSelection()
            return
        }
        cancelPending()
        epoch += 1
        acceptPosts = false
        literal = .armed(Armed(full: selection.full, word: word, snapshot: snapshot()))
        literalPCBroken = false
        breakForLiteral()
        publish()
    }

    /// Cancelar (before the first letter: the word stays selected, with its alternatives) or Concluir (after it).
    func endRetyping() {
        switch literal {
        case .off:
            return
        case .armed:
            literal = .off
            literalPCBroken = false
            refreshSelection()
        case .typing:
            endLiteral()
        }
        publish()
    }

    private func endLiteral() {
        literal = .off
        literalPCBroken = false
        cancelPending()
        epoch += 1
        acceptPosts = false
        resync()
    }

    private func breakForLiteral() {
        guard link.connected, !literalPCBroken else { return }
        link.send(["t": "break", "why": "key"])
        literalPCBroken = true
    }

    private func typeFirstLiteral(_ text: String, armed: Armed) {
        guard hostSelection == armed.full, snapshot() == armed.snapshot else {
            // the selection moved under the keyboard: nothing is typed, its alternatives come back
            literal = .off
            literalPCBroken = false
            refreshSelection()
            return
        }
        cancelPending()
        epoch += 1
        acceptPosts = false
        selection = nil
        literal = .typing
        applying = true
        host.insert(armed.word.replacingToken(with: text))
        let back = armed.word.cursorOffsetBeforeSuffix
        if back > 0 { host.moveCursor(by: -back) }
        applying = false
        noteLocalEdit()
    }

    // ---- keys

    func press(_ key: TypedKey) {
        switch key {
        case let .letter(letter, column):
            letterDown(letter, column: column)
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
        case let .letter(_, column):
            keyUp(NaimerColumns.pcCodes[column])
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

    /// Typing over a selection (not retyping it): the selection goes first, as on any keyboard. True if it did.
    private func clearSelectionForTyping() -> Bool {
        guard !isRetyping, !hostSelection.isEmpty else { return false }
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

    private func letterDown(_ letter: String, column: Int) {
        let shifted = takeShift()
        let typed = shifted ? letter.uppercased() : letter
        if case let .armed(armed) = literal {
            typeFirstLiteral(typed, armed: armed)
            return
        }
        _ = clearSelectionForTyping()
        guard online else {
            typeLiterally(.text(typed))
            return
        }
        let home = NaimerColumns.homeChars[column]
        let own = shifted ? (home == ";" ? ":" : home.uppercased()) : home
        sendKey(code: NaimerColumns.pcCodes[column], mods: shifted ? 1 : 0, own: .text(own), literal: .text(typed))
    }

    private func symbolDown(_ text: String, code: UInt16?, shift: Bool) {
        let shifted = takeShift()
        if isArmed {
            endRetyping()
            return
        }
        _ = clearSelectionForTyping()
        guard online else {
            typeLiterally(.text(text))
            return
        }
        guard let code else {
            // the PC has no key for it (it is on one of its ten): typed here once the keys before it are, ending the line
            whenSettled { [weak self] in
                guard let self, self.online else {
                    self?.typeLiterally(.text(text))
                    return
                }
                self.epoch += 1
                self.acceptPosts = false
                self.link.send(["t": "break", "why": "key"])
                self.performLocal(.text(text))
                self.sendAbove()
            }
            return
        }
        sendKey(code: code, mods: (shift || shifted) ? 1 : 0, own: .text(text), literal: .text(text))
    }

    private func whitespaceDown(_ text: String, code: UInt16) {
        let shifted = takeShift()
        if isArmed {
            endRetyping()
            return
        }
        _ = clearSelectionForTyping()
        if online {
            sendKey(code: code, mods: shifted ? 1 : 0, own: .text(text), literal: .text(text))
            return
        }
        let retyping = isRetyping
        typeLiterally(.text(text))
        if retyping { endLiteral() }
    }

    private func deleteDown() {
        let shifted = takeShift()
        if isArmed {
            endRetyping()
            return
        }
        // deleting a selection is the whole key: no repeat into the text before it
        if clearSelectionForTyping() { return }
        deleteOnce(shifted: shifted, rep: false)
        deleteRepeat?.cancel()
        deleteRepeat = scheduler.after(Self.repeatDelay) { [weak self] in self?.repeatDelete() }
    }

    private func repeatDelete() {
        deleteOnce(shifted: false, rep: true)
        deleteRepeat = scheduler.after(Self.repeatEvery) { [weak self] in self?.repeatDelete() }
        publish()
    }

    private func deleteOnce(shifted: Bool, rep: Bool) {
        if online {
            sendKey(code: PCKey.delete, mods: shifted ? 1 : 0, own: .delete, literal: .delete, rep: rep)
        } else {
            typeLiterally(.delete)
        }
    }

    private func typeLiterally(_ edit: Edit) {
        if isRetyping { breakForLiteral() }
        performLocal(edit)
    }

    private func whenSettled(_ work: @escaping () -> Void) {
        if pending.isEmpty {
            work()
        } else {
            afterPending.append(work)
        }
    }

    private func sendKey(code: UInt16, mods: Int, own: Edit, literal: Edit, rep: Bool = false) {
        nextID += 1
        let id = nextID
        let timeout = scheduler.after(Self.answerWait) { [weak self] in self?.timedOut(id) }
        pending[id] = Pending(own: own, literal: literal, timeout: timeout, epoch: epoch, document: host.document,
                              generation: link.generation)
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
}
