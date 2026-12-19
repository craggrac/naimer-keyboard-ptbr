// The keyboard while it is on, on Linux: the Mac app's Engine (app/Sources/App/Engine.swift) without what only macOS has.
// The same typist, decoder client, both-Shift gestures and holds; the host (linux/naimer_linux.py) grabs the keys, tells
// the window in front and types what this answers. Everything here runs on the main queue.
import Foundation

struct LinuxKey {
    var keyCode: UInt16
    var modifiers: Modifiers
    var isRepeat: Bool
    var time: TimeInterval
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

    static let holdTime: TimeInterval = 0.2
    static let idleEnd: TimeInterval = 20
    static let selectReachLong = 400

    init(config: ServerDecoder.Config) {
        decoder = ServerDecoder(config: config)
        var s = TypistSettings()
        // the Mac app's own defaults (AppDelegate), less reading the field's words: Linux has no field to read for it
        s.maxRewriteChars = 96
        s.rewriteWords = 4
        s.slips = true
        s.exactShift = true
        s.learn = true
        s.wordDeleteByField = false
        typist = Typist(decoder: decoder, settings: s)
        decoder.onEvent = { name, fields in Log.event(name, fields) }
        decoder.onReady = { [weak self] in
            guard let self else { return }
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

    func load() { decoder.start() }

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
            let t = DispatchSource.makeTimerSource(queue: .main)
            t.schedule(deadline: .now() + 0.25, repeating: 0.25)
            t.setEventHandler { [weak self] in self?.tick() }
            t.resume()
            timer = t
            Log.event("on")
        } else {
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
            isOn = false
            flushCounts()
            Log.event("off")
        }
    }

    // ---- the window in front, told by the host

    func front(app: String?, window: String?, kind: String?, terminal: Bool) {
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

    func key(_ k: LinuxKey) -> KeyAnswer {
        guard isOn else { return .pass }
        if guarded { return .pass }
        if !(k.keyCode == Keys.forwardDelete && typist.settings.forwardDeleteNext) { typist.dropLatePick(.key) }
        if edit.pair.noCapital && !k.modifiers.contains(.shift) {
            count("shifts-release-missed")
            edit.end("off")
            edit.pair.reset()
        }
        let gesture = edit.noteKey()
        if let a = selectionKey(k, gesture: gesture) { return a }
        if k.isRepeat && holds.isHeld(k.keyCode) { return .swallow }
        let before = (run: typist.runsEnded, stamp: typist.stamps.last)
        let answer = keyDown(k)
        if !k.isRepeat {
            let took = Keys.map.home[k.keyCode] != nil && k.modifiers.intersection([.command, .control, .option]).isEmpty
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
        return KeyInput(keyCode: k.keyCode, modifiers: m, character: ch)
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
        let outcome = typist.key(input(k))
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

    func shift(_ code: UInt16, down: Bool, at time: TimeInterval) {
        guard isOn, !guarded else {
            edit.pair.reset()
            return
        }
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
            return self.typist.selectFit(keys, reach: self.selectReachNow())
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
        typist.selectFresh = fresh
        typist.selectReach = selectReachNow()
        defer {
            typist.selectKeys = nil
            typist.selectLetters = [:]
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

    func keyUp(_ code: UInt16, at t: TimeInterval) {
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
        guard !counts.isEmpty else { return }
        Log.event("counts", counts.sorted { $0.key < $1.key }.map { ($0.key, Double($0.value)) })
        counts = [:]
    }
}
