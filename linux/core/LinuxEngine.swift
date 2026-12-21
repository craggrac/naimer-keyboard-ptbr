// The keyboard while it is on, on Linux: the Mac app's Engine (app/Sources/App/Engine.swift) without what only macOS has.
// The same typist, decoder client, both-Shift gestures and holds; the host (linux/naimer_linux.py) grabs the keys, tells
// the window in front and types what this answers. Everything here runs on the main queue.
import Foundation

struct LinuxKey {
    var keyCode: UInt16
    var modifiers: Modifiers
    var isRepeat: Bool
    var time: TimeInterval
    // the hand typing alone when the key went down (three taps of its Shift, or recognised), nil with both hands
    var hand: Hand? = nil
}

enum KeyAnswer: Equatable {
    case pass
    case swallow
    case edit(deleteCount: Int, text: String, thenPass: Bool)
}

final class LinuxEngine {
    let decoder: ServerDecoder
    let typist: Typist
    private let edit = ShiftEdit<LinuxKey>()
    private var holds = HoldWatch(holdTime: LinuxEngine.holdTime)
    private var holdTimer: DispatchWorkItem?
    private var timer: DispatchSourceTimer?
    private(set) var isOn = false
    // the decoder (main.swift chooses it): naimer-tiny, or Python's homerow.server (the language model) where chosen; nil
    // when none can read, and then, as when it fails to load or keeps failing, every key goes through as typed (the
    // typist passes the keys while its decoder is down). Nothing takes its place.
    private let config: ServerDecoder.Config?
    // one hand typing alone (three quick taps of its Shift key, or recognised by itself), as in the Mac app; neither
    // with a decoder that takes no hands
    private var alone = HandAlone()
    private var recognised: Hand?
    private var handCountsKept: HandOdds.Counts?
    // a mark typed before a line (the typist's lead), when and where: one from another place, or too long ago, is
    // forgotten (the Mac app's markAt)
    private var markAt: (at: TimeInterval, app: String?, window: String?)?
    private var markBefore: (at: TimeInterval, app: String?, window: String?)?
    private var shiftsDown: Set<UInt16> = []
    private var spaceHeld = false
    // the key a key went down as (with the left hand alone, Tab is Return and the key left of 1 is Tab), for its release
    // and the host
    private var remapped: [UInt16: UInt16] = [:]
    private(set) var passAs: UInt16?
    private var lastKeyAt: TimeInterval = 0
    private var counts: [String: Int] = [:]
    private var keys = 0
    private var aboveSent = false
    // the place: the app in front (its window class), its window and the kind of place ("prompt" in a terminal)
    private(set) var app: String?
    private var window: String?
    private var kind: String?
    private var terminal = false
    // a password is asked for in the terminal in front (its echo is off): keys pass untouched, nothing is read
    private var guarded = false
    var post: (Int, String) -> Void = { _, _ in }
    var onReady: (Bool) -> Void = { _ in }
    // the keyboard switched itself off (the left Option key tapped twice while the left hand types alone)
    var onSelfOff: () -> Void = {}
    // the Mac app's setting autoHand, read at each switch-on: one hand recognised by itself unless it is off (main.swift
    // reads it from the support folder's apps.json); its four counts, read once and kept as they change
    var autoHand: () -> Bool = { true }
    var keptHandCounts: () -> [Int]? = { nil }
    var keepHandCounts: ([Int]) -> Void = { _ in }

    // the place naimer_linux.py gives while the iPhone keyboard types (to_phone): no hand of the PC's keyboard there
    static let phoneApp = "iphone"

    static let holdTime: TimeInterval = 0.2
    static let pauseHold: TimeInterval = 0.1
    static let idleEnd: TimeInterval = 20
    static let selectReachLong = 400

    init(config: ServerDecoder.Config?) {
        self.config = config
        decoder = ServerDecoder(config: config ?? .init(python: "", repo: "", decoder: "none"))
        var s = TypistSettings()
        // the Mac app's own defaults (AppDelegate, Engine), less reading the field's words: Linux has no field to read for
        // it. The whole line stays open: earlier words may still change, up to 50 back
        s.maxRewriteChars = 400
        s.rewriteWords = 50
        s.pauseLine = true
        s.pauseHold = Self.pauseHold
        s.slips = true
        s.exactShift = true
        s.learn = true
        s.wordDeleteByField = false
        typist = Typist(decoder: decoder, settings: s)
        decoder.onEvent = { [weak self] name, fields in
            Log.event(name, fields)
            if "\(name)" == "decoder-died" { DispatchQueue.main.async { self?.aloneDecoder() } }
        }
        decoder.onReady = { [weak self] in
            guard let self else { return }
            self.aloneDecoder()
            self.typist.decoderReady()
            self.aboveSent = false
            self.onReady(true)
        }
        decoder.onNotReady = { [weak self] in self?.onReady(false) }
        typist.onCount = { [weak self] name in self?.count("\(name)") }
        typist.onCorrection = { [weak self] d, t in
            guard let self, self.isOn, !self.guarded else { return false }
            self.post(d, t)
            return true
        }
        typist.mayCorrect = { [weak self] in
            guard let self else { return false }
            return self.isOn && !self.guarded
        }
        typist.onLatePick = { [weak self] earlier in
            guard let self, earlier else { return }
            if !self.edit.pickArrived() { self.typist.selectionEnded() }
        }
        typist.settings.forwardDeleteNext = false
        wireEdit()
    }

    func load() {
        guard config != nil else {
            onReady(false)
            return
        }
        decoder.start()
    }

    func shutdown() {
        setOn(false)
        decoder.stop()
    }

    // ---- on and off

    func setOn(_ on: Bool) {
        guard on != isOn else { return }
        if on {
            edit.reset()
            holds.reset()
            typist.endRun()
            isOn = true
            alone.odds.on = autoHand()
            if alone.odds.on && handCountsKept == nil {
                alone.odds.counts = HandOdds.Counts(kept: keptHandCounts()) ?? .start
                handCountsKept = alone.odds.counts
            }
            aloneEvent(alone.homeRow(on: true))
            let t = DispatchSource.makeTimerSource(queue: .main)
            t.schedule(deadline: .now() + 0.25, repeating: 0.25)
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            timer = t
            Log.event("on")
        } else {
            aloneEvent(alone.homeRow(on: false))
            markAt = nil
            shiftsDown = []
            spaceHeld = false
            remapped = [:]
            edit.end("off")
            edit.pair.reset()
            if let (d, t) = typist.finishRun(), !guarded { post(d, t) }
            holdTimer?.cancel()
            holdTimer = nil
            holds.reset()
            timer?.cancel()
            timer = nil
            if aboveSent {
                decoder.above(.drop, app: nil, kind: nil)
                aboveSent = false
            }
            typist.endRun()
            typist.lineToRecent()
            isOn = false
            flushCounts()
            Log.event("off")
        }
    }

    // ---- ten keys or all 26 (three quick taps of the right Alt key): the decoder starts again for the other keys

    var allKeys: Bool { Keys.map.hand == .all }

    func setKeys(all: Bool) {
        let was = isOn
        setOn(false)
        Keys.map = KeyMap.linux(hand: all ? Hand.all.rawValue : nil)
        let why = config.map { decoder.ensure($0).0.rawValue } ?? -1
        Log.event("keys-changed", [("keys", Double(Keys.map.homeKeys.count)), ("decoder", Double(why)),
                                   ("was_on", was ? 1 : 0)])
        setOn(true)
    }

    // ---- the window in front, told by the host

    func front(app: String?, window: String?, kind: String?, terminal: Bool) {
        // the phone types with ten keys of its own: a hand the PC's keys typed alone ends there
        if isOn && app == Self.phoneApp && self.app != Self.phoneApp {
            aloneEvent(alone.homeRow(on: false))
            _ = alone.homeRow(on: true)
        }
        if window != self.window || app != self.app {
            if typist.isComposing { count("run-ended-window") }
            edit.end("run-ended")
            typist.endRun()
            if aboveSent && app != self.app {
                decoder.above(.drop, app: nil, kind: nil)
                aboveSent = false
            }
        }
        self.app = app
        self.window = window
        self.kind = kind
        self.terminal = terminal
    }

    func setGuarded(_ g: Bool) {
        guard g != guarded else { return }
        guarded = g
        if g {
            count("run-ended-password")
            edit.end("run-ended")
            edit.pair.reset()
            typist.drop()
        }
    }

    // the text around the field and above it, read by the host (screen.py): what the decoder reads before the line
    func above(_ send: AboveSend) {
        guard isOn, !guarded, let app else { return }
        if send.isDrop {
            guard aboveSent else { return }
            decoder.above(.drop, app: nil, kind: nil)
            aboveSent = false
            return
        }
        decoder.above(send, app: app, kind: kind)
        aboveSent = true
        count("above-sent")
    }

    // a click, the window going to sleep and the like: the line is over
    func breakRun(_ reason: String) {
        if reason == "mouse" { typist.dropLatePick(.click) }
        edit.end("run-ended")
        if typist.isComposing { count("run-ended-\(reason)") }
        typist.endRun()
    }

    // ---- keys

    func key(_ key: LinuxKey) -> KeyAnswer {
        passAs = nil
        guard isOn else { return .pass }
        if guarded { return .pass }
        var k = key
        alone.anyKey()
        markBefore = markAt
        markAt = nil
        if let a = spaceAsShift(k) {
            alone.held(Keys.space, at: k.time)
            return a
        }
        // a key already held when the left hand began typing alone repeats as itself
        if let to = remapped[k.keyCode] ?? (k.isRepeat ? nil : leftKey(k)) {
            remapped[k.keyCode] = to
            k.keyCode = to
            passAs = to
        }
        if !(k.keyCode == Keys.forwardDelete && typist.settings.forwardDeleteNext) { typist.dropLatePick(.key) }
        if edit.pair.noCapital && !k.modifiers.contains(.shift) && !(edit.pair.spaceShift != nil && spaceHeld) {
            count("shifts-release-missed")
            edit.end("off")
            edit.pair.reset()
        }
        k.hand = aloneKey(k)
        let gesture = edit.noteKey()
        if let a = selectionKey(k, gesture: gesture) { return a }
        if k.isRepeat && holds.isHeld(k.keyCode) { return .swallow }
        let before = (run: typist.runsEnded, stamp: typist.stamps.last)
        recognised = nil
        let answer = keyDown(k)
        if !k.isRepeat {
            let took = HandAlone.map(recognised ?? k.hand).home[k.keyCode] != nil
                && k.modifiers.intersection([.command, .control, .option]).isEmpty
                && typist.isComposing && typist.stamps.last != nil
                && (typist.runsEnded != before.run || typist.stamps.last != before.stamp)
            holds.keyDown(k.keyCode, stamp: took ? typist.stamps.last : nil, at: k.time)
            if took, let s = typist.stamps.last { typist.watchOwnLetter(s) }
            scheduleHold()
        }
        return answer
    }

    private func input(_ k: LinuxKey) -> KeyInput {
        var m = k.modifiers
        if edit.pair.noCapital { m.remove(.shift) }
        // Ctrl+Backspace deletes a word on Linux as Option+Backspace does on the Mac
        if k.keyCode == Keys.backspace && m.contains(.control) && m.subtracting([.control, .shift, .capsLock]).isEmpty {
            return KeyInput(keyCode: Keys.backspace, modifiers: .option, character: nil)
        }
        let ch = m.intersection([.control, .option, .command]).isEmpty
            ? Keys.table[k.keyCode].map { m.contains(.shift) ? $0.1 : $0.0 } : nil
        return KeyInput(keyCode: k.keyCode, modifiers: m, character: ch, hand: k.hand)
    }

    // ---- one hand alone

    // in the left hand's own mode (set, tapped or recognised) Tab is Return and the key left of 1 is Tab
    private func leftKey(_ k: LinuxKey) -> UInt16? {
        guard alone.now == .left,
              let to = Keys.leftAlone(k.keyCode, shortcut: !k.modifiers.intersection([.command, .control, .option]).isEmpty)
        else { return nil }
        count(to == Keys.returnKey ? "left-tab-return" : "left-tilde-tab")
        return to
    }

    private func aloneKey(_ k: LinuxKey) -> Hand? {
        if let s = alone.ended { recognisedOver(s, back: false) }
        let r = alone.key(k.keyCode, shortcut: !k.modifiers.intersection([.command, .control]).isEmpty, at: k.time,
                          takes: self.decoder.takesHands)
        aloneEvent(r.event)
        return r.mark
    }

    // one hand recognised by itself from the keys typed since the last key of the other half (the Mac app's autoHand):
    // the keys of the line it typed are read again as that hand's. Not for the phone's keys, nor with a decoder that
    // takes no hands (alone.goesIn asks it), nor from a mark typed as it is (typedMark)
    private func recognise(_ k: LinuxKey, _ input: inout KeyInput) {
        guard alone.odds.on, app != Self.phoneApp else { return }
        if let s = alone.ended { recognisedOver(s) }
        // with both hands on the ten keys, , . / (Shift: < > ?) are the marks typed as they are: no evidence of one hand
        // (they are the only keys off the home row both hands use there) and never read again as a mirror's letter
        if typedMark(input) { return }
        if !k.isRepeat, case let .recognised(h)? = alone.goesIn(
            k.keyCode, shortcut: !k.modifiers.intersection([.command, .control]).isEmpty, takes: self.decoder.takesHands,
            standing: self.typist.standing(ofRun:), ofOneHand: self.typist.wordIsOf) {
            // a mark the typist takes in (typist.tookIn) is on the screen already: Linux has no copy of the field to mend
            let again = typist.handAlone(h, run: alone.odds.run)
            count("hand-recognised-\(h.rawValue)")
            Log.event("hand-recognised", [("left", h == .left ? 1 : 0), ("keys", Double(alone.odds.keys)),
                                          ("off_row", Double(alone.odds.offRow)), ("log_odds", alone.odds.logOdds),
                                          ("typed_again", Double(again))])
            input.hand = h
            recognised = h
        }
        input.run = alone.run
    }

    // a key off the home row that writes a mark (, . / and Shift's < > ?), with the ten keys and no hand typing alone
    private func typedMark(_ input: KeyInput) -> Bool {
        guard Keys.map.hand == nil, alone.now == nil, HandAlone.half(input.keyCode) != nil,
              !KeyMap.codes[1].contains(input.keyCode), let c = input.character else { return false }
        return !c.isLetter && !c.isNumber
    }

    // a hand recognised by itself is over (a key of the other half): its line is read again with both hands unless it
    // still looks like that hand's
    private func recognisedOver(_ s: HandAlone.Stretch, back: Bool = true) {
        alone.endTold()
        let keys = typist.standing(ofRun: s.run), odds = alone.odds
        let again = back ? typist.bothHands(run: s.run) { odds.stays(s.hand, whole: $0, begun: $1) } : 0
        if again > 0 && s.lines == 0 { alone.odds.over(both: keys) }
        count("hand-recognised-over-\(again > 0 ? "taken-back" : "held")")
        Log.event("hand-recognised-over", [("left", s.hand == .left ? 1 : 0), ("lasted", Double(s.lasted)), ("keys", Double(s.keys)),
                                           ("off_row", Double(s.offRow)), ("returns", Double(s.lines)), ("typed_again", Double(again))])
    }

    private func keepCounts() {
        let c = alone.odds.counts
        guard alone.odds.on, c != handCountsKept else { return }
        handCountsKept = c
        keepHandCounts(c.kept)
        Log.event("hand-odds", [("runs", Double(c.runs)), ("tapped", Double(c.tapped)), ("keys", Double(c.keys)),
                                ("off_row", Double(c.offRow))])
    }

    private func aloneDecoder() { aloneEvent(alone.decoder(takes: decoder.takesHands)) }

    private func aloneEvent(_ e: HandAlone.Event?) {
        guard let e else { return }
        switch e {
        case let .on(hand, was):
            count("hand-alone-on-\(hand.rawValue)")
            Log.event("hand-alone-on", [("left", hand == .left ? 1 : 0), ("other_before", was == nil ? 0 : 1)])
        case .recognised:
            break
        case let .off(why):
            count("hand-alone-off-\(why.rawValue)")
            Log.event("hand-alone-off", [("other_half_key", why == .otherHalfKey ? 1 : 0),
                                         ("home_row_off", why == .homeRowOff ? 1 : 0), ("decoder", why == .decoder ? 1 : 0)])
            if why != .otherHalfKey, let s = alone.ended { recognisedOver(s, back: false) }
        case .same:
            count("triple-tap-same-hand")
        case .notTaken:
            count("triple-tap-decoder-takes-no-hands")
        case .handSet:
            count("triple-tap-hand-set")
        case .switchOff:
            count("hand-alone-left-option-off")
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isOn else { return }
                Log.event("off-left-option-hand-alone")
                self.setOn(false)
                self.onSelfOff()
            }
        }
    }

    // while one hand types alone, Space held is the other Shift key
    private func spaceAsShift(_ k: LinuxKey) -> KeyAnswer? {
        guard k.keyCode == Keys.space, alone.now != nil else { return nil }
        if k.isRepeat { return edit.pair.spaceShift != nil ? .swallow : nil }
        guard k.modifiers.intersection([.command, .control, .option, .function]).isEmpty, typist.isComposing,
              edit.pair.spaceFor() != nil, let code = edit.pair.spaceDown() else { return nil }
        count("space-as-shift")
        spaceHeld = true
        shiftEvent(code, down: true, at: k.time)
        return .swallow
    }

    // a modifier key other than Shift (the left Option key's double tap), told by the host
    func modifier(_ code: UInt16, down: Bool, at t: TimeInterval) {
        guard isOn else { return }
        aloneEvent(alone.modifier(code, flags: down && code == Keys.leftOption ? HandAlone.optionFlag : 0, at: t,
                                  password: self.guarded, takes: self.decoder.takesHands))
    }

    private func keyDown(_ k: LinuxKey) -> KeyAnswer {
        let now = ProcessInfo.processInfo.systemUptime
        if typist.isComposing && now - lastKeyAt > Self.idleEnd {
            count("run-ended-idle")
            typist.endRun()
        }
        lastKeyAt = now
        decoder.contextApp = app
        decoder.keyTime = k.time
        decoder.contextKind = PlaceKind.of(launcher: false, bar: false, field: kind, app: app, terminal: terminal)
        typist.longWait = nil
        typist.splits = true
        typist.keyTime = k.time
        typist.pauseHolds = decoder.contextKind != "address"
        if typist.leads, markBefore.map({ now - $0.at > Self.idleEnd || $0.app != app || $0.window != window }) ?? true {
            typist.forgetLead()
        }
        var ki = input(k)
        recognise(k, &ki)
        let outcome = typist.key(ki)
        markAt = typist.leads ? (now, app, window) : nil
        keys += 1
        if keys % 200 == 0 { flushCounts() }
        switch outcome {
        case .pass: return .pass
        case .swallow: return .swallow
        case let .edit(d, t): return .edit(deleteCount: d, text: t, thenPass: false)
        case let .editThenPass(d, t): return .edit(deleteCount: d, text: t, thenPass: true)
        }
    }

    // ---- both Shift keys

    // mods: the other modifier keys held (Modifiers bits), for the taps that set one hand alone
    func shift(_ code: UInt16, down: Bool, at time: TimeInterval, mods: Modifiers = []) {
        if down { shiftsDown.insert(code) } else { shiftsDown.remove(code) }
        guard isOn, !guarded else {
            edit.pair.reset()
            return
        }
        var flags: UInt64 = shiftsDown.isEmpty ? 0 : 0x20000
        if shiftsDown.contains(Keys.leftShift) { flags |= Keys.leftShiftBit }
        if shiftsDown.contains(Keys.rightShift) { flags |= Keys.rightShiftBit }
        if mods.contains(.control) { flags |= 0x40000 }
        if mods.contains(.option) { flags |= HandAlone.optionFlag }
        if mods.contains(.command) { flags |= 0x100000 }
        aloneEvent(alone.modifier(code, flags: flags, at: time, password: self.guarded, takes: self.decoder.takesHands))
        shiftEvent(code, down: down, at: time)
    }

    private func shiftEvent(_ code: UInt16, down: Bool, at time: TimeInterval) {
        guard let g = edit.shift(code, down: down, at: time) else { return }
        if g == .hold { typist.dropLatePick(.hold) }
        edit.act(g)
    }

    private func selectionKey(_ k: LinuxKey, gesture: Bool) -> KeyAnswer? {
        var held = k
        if edit.pair.noCapital { held.modifiers.remove(.shift) }
        return edit.key(input(k), held: held, isRepeat: k.isRepeat, gesture: gesture) ? .swallow : nil
    }

    private func wireEdit() {
        edit.count = { [weak self] in self?.count($0) }
        edit.log = { Log.event("selection", $0) }
        edit.fit = { [weak self] keys in
            guard let self else { return .noWord }
            return self.typist.selectFit(keys, reach: self.selectReachNow(), hands: self.edit.asked)
        }
        edit.pick = { [weak self] keys, letters, fresh in self?.selectTap(keys, letters, fresh) ?? .none }
        edit.next = { [weak self] sequence in self?.nextByShifts(sequence: sequence) }
        edit.typeAgain = { [weak self] keys in self?.typeAgain(keys) }
        edit.ended = { [weak self] in self?.typist.selectionEnded() }
        edit.canOpen = { [weak self] in self?.isOn == true && self?.guarded == false }
    }

    private func selectReachNow() -> Int { terminal ? Self.selectReachLong : typist.settings.maxRewriteChars }

    private func typeAgain(_ keys: [LinuxKey]) {
        for k in keys {
            let ch = Keys.table[k.keyCode].map { k.modifiers.contains(.shift) ? $0.1 : $0.0 }.map { String($0) } ?? ""
            switch keyDown(k) {
            case .swallow: break
            case .pass: if !ch.isEmpty { post(0, ch) }
            case let .edit(d, t, thenPass): post(d, thenPass ? t + ch : t)
            }
            count("select-key-typed-again")
        }
    }

    private func selectTap(_ sel: [Character], _ letters: [Int: Character], _ fresh: Bool) -> ShiftEdit<LinuxKey>.Pick {
        typist.selectKeys = sel
        typist.selectLetters = letters
        typist.selectHands = edit.asked
        typist.selectFresh = fresh
        typist.selectReach = selectReachNow()
        defer {
            typist.selectKeys = nil
            typist.selectLetters = [:]
            typist.selectHands = []
        }
        nextByShifts()
        return typist.selected != nil ? .changed : typist.selectMissed ? .none : .same
    }

    private func nextByShifts(sequence: Bool = false) {
        typist.nextByShifts = true
        typist.nextSequence = sequence
        typist.backByShifts = edit.backing
        if sequence { typist.selectReach = selectReachNow() }
        defer {
            typist.nextByShifts = false
            typist.nextSequence = false
            typist.backByShifts = false
        }
        let fd = LinuxKey(keyCode: Keys.forwardDelete, modifiers: .function, isRepeat: false,
                          time: ProcessInfo.processInfo.systemUptime)
        switch keyDown(fd) {
        case .pass: count("shifts-no-run")
        case .swallow: count("shifts-no-change")
        case let .edit(d, t, _):
            count(d == 0 && t.isEmpty ? "shifts-no-change" : "shifts-changed")
            if d > 0 || !t.isEmpty { post(d, t) }
        }
    }

    // ---- holding a home-row key types its own letter

    func keyUp(_ key: UInt16, at t: TimeInterval) {
        let code = remapped.removeValue(forKey: key) ?? key
        alone.keyUp(code)
        if code == Keys.space, let shift = edit.pair.spaceUp() {
            spaceHeld = false
            shiftEvent(shift, down: false, at: t)
            return
        }
        if let r = holds.keyUp(code, at: t), !r.pinned, typist.watchesOwnLetter(r.stamp) { typist.unwatchOwnLetter(r.stamp) }
        if holds.dueAt == nil {
            holdTimer?.cancel()
            holdTimer = nil
        } else if holdTimer == nil {
            scheduleHold()
        }
    }

    private func scheduleHold() {
        holdTimer?.cancel()
        holdTimer = nil
        guard let at = holds.dueAt else { return }
        let w = DispatchWorkItem { [weak self] in
            self?.holdTimer = nil
            self?.holdDue()
        }
        holdTimer = w
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, at - ProcessInfo.processInfo.systemUptime), execute: w)
    }

    private func holdDue() {
        guard isOn, !guarded else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard let at = holds.dueAt else { return }
        if at > now {
            scheduleHold()
            return
        }
        guard let h = holds.due(at: now) else { return }
        if typist.pin(stamp: h.stamp) {
            holds.pinned(h.keyCode)
            count("hold-pinned")
        }
    }

    // ---- time

    private func tick() {
        guard typist.isComposing else { return }
        if ProcessInfo.processInfo.systemUptime - lastKeyAt > Self.idleEnd {
            count("run-ended-idle")
            typist.endRun()
        }
    }

    private func count(_ name: String) { counts[name, default: 0] += 1 }

    private func flushCounts() {
        keepCounts()
        guard !counts.isEmpty else { return }
        Log.event("counts", counts.sorted { $0.key < $1.key }.map { ($0.key, Double($0.value)) })
        counts = [:]
    }
}
