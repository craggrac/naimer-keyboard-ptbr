// Portable tests for the iPhone keyboard's pure-Swift parts (columns, selection, word index, geometry, the typing
// session, the link to the PC) and for its protocol against the real linux/naimer_linux.py (ios/tests/pc_harness.py).
// The UIKit controller itself is tested in the Simulator (ios/KeyboardTests). Build and run (Linux or macOS):
//   ios/tests/run.sh
import Foundation

var failures = 0

func check(_ condition: Bool, _ message: String, file: String = #file, line: Int = #line) {
    if condition { return }
    failures += 1
    print("FAIL \(URL(fileURLWithPath: file).lastPathComponent):\(line): \(message)")
}

func checkEqual<T: Equatable>(_ got: T, _ want: T, _ message: String, file: String = #file, line: Int = #line) {
    if got == want { return }
    failures += 1
    print("FAIL \(URL(fileURLWithPath: file).lastPathComponent):\(line): \(message): got \(got), want \(want)")
}

// ---- ten columns

checkEqual(NaimerColumns.count, 10, "ten logical columns")
checkEqual(NaimerColumns.pcCodes, [0, 1, 2, 3, 5, 4, 38, 40, 37, 41], "PC home-row key codes")
checkEqual(NaimerColumns.homeChars, ["a", "s", "d", "f", "g", "h", "j", "k", "l", ";"], "PC home-row characters")
checkEqual(NaimerColumns.letterRows.count, 3, "three QWERTY letter rows")
for row in NaimerColumns.letterRows {
    for pair in row {
        checkEqual(NaimerColumns.column(for: pair.letter.first!), pair.column, "column of \(pair.letter)")
        check(pair.column >= 0 && pair.column < NaimerColumns.count, "column in range for \(pair.letter)")
    }
}
for pair in NaimerColumns.accentedLetters {
    checkEqual(NaimerColumns.column(for: pair.letter.first!), pair.column, "column of accented \(pair.letter)")
}
// ç and d share the same column (viação and viadão use the same keys).
checkEqual(NaimerColumns.column(for: "ç"), NaimerColumns.column(for: "d"), "ç and d share a column")
checkEqual(NaimerColumns.column(for: "ç"), 2, "ç is in column 2")
checkEqual(NaimerColumns.signature(for: "viação"), "370208", "signature of viação")
checkEqual(NaimerColumns.signature(for: "viadão"), "370208", "signature of viadão")
checkEqual(NaimerColumns.signature(for: "VIAÇÃO"), "370208", "signature ignores case")
checkEqual(NaimerColumns.signature(for: "viadão"), NaimerColumns.signature(for: "viação"), "viação/viadão signature")
check(NaimerColumns.signature(for: "viação!") == nil, "non-column punctuation rejects signature")
check(NaimerColumns.signature(for: "") == nil, "empty word has no signature")
check(NaimerColumns.signature(for: "-") == nil, "separator only has no signature")

// ---- selection parsing, punctuation and case

guard let wrapped = SelectionWord.parse("  (Viação), ") else {
    check(false, "parse selection with spaces and punctuation")
    fatalError("cannot continue")
}
checkEqual(wrapped.full, "  (Viação), ", "keeps the selected text")
checkEqual(wrapped.prefix, "  (", "keeps leading spaces and punctuation")
checkEqual(wrapped.token, "Viação", "extracts the word")
checkEqual(wrapped.suffix, "), ", "keeps trailing punctuation and spaces")
checkEqual(wrapped.signature, "370208", "selection signature")
checkEqual(wrapped.prefix + SelectionWord.styled("viadão", like: wrapped.token) + wrapped.suffix,
           "  (Viadão), ", "replacement preserves punctuation and spaces and case")
checkEqual(wrapped.prefix + "v" + wrapped.suffix, "  (v), ", "first retyped letter preserves punctuation")

let plain = SelectionWord.parse("viação!")
checkEqual(plain?.prefix ?? "?", "", "no leading punctuation")
checkEqual(plain?.token ?? "?", "viação", "word before punctuation")
checkEqual(wrapped.replacingToken(with: "c"), "  (c), ", "first literal keeps comma and space suffix")
checkEqual(wrapped.cursorOffsetBeforeSuffix, 3, "cursor moves back over comma and space suffix")
checkEqual(plain?.replacingToken(with: "c") ?? "?", "c!", "first literal keeps suffix")
checkEqual(plain?.cursorOffsetBeforeSuffix ?? -1, 1, "cursor moves back over suffix")
if let emoji = SelectionWord.parse("😀viação, ") {
    checkEqual(emoji.prefix, "😀", "emoji stays in prefix")
    checkEqual(emoji.suffix, ", ", "emoji selection keeps suffix")
    checkEqual(emoji.replacingToken(with: "c"), "😀c, ", "first literal keeps emoji prefix and suffix")
    checkEqual(emoji.cursorOffsetBeforeSuffix, 2, "cursor offset counts UTF-16 of suffix")
    checkEqual(SelectionWord.parse("viação😀")?.suffix, "😀", "emoji suffix kept")
    checkEqual(SelectionWord.parse("viação😀")?.cursorOffsetBeforeSuffix, 2, "emoji suffix offset is UTF-16 units")
} else {
    check(false, "parse selection with emoji prefix")
}
if let noSuffix = SelectionWord.parse("viação") {
    checkEqual(noSuffix.suffix, "", "selection without suffix")
    checkEqual(noSuffix.cursorOffsetBeforeSuffix, 0, "no cursor move without suffix")
    checkEqual(noSuffix.replacingToken(with: "c"), "c", "first literal without suffix")
} else {
    check(false, "parse selection without suffix")
}
checkEqual(plain?.suffix ?? "?", "!", "keeps trailing punctuation")

check(SelectionWord.parse("viação viadão") == nil, "two-word selection has no single-word candidates")
check(SelectionWord.parse("  duas palavras! ") == nil, "spaced two-word selection has no candidates")
check(SelectionWord.parse("...!?  ") == nil, "punctuation-only selection has no candidates")

checkEqual(SelectionWord.styled("viadão", like: "viação"), "viadão", "lowercase stays lowercase")
checkEqual(SelectionWord.styled("viadão", like: "Viação"), "Viadão", "capitalized keeps initial capital")
checkEqual(SelectionWord.styled("viadão", like: "VIAÇÃO"), "VIADÃO", "uppercase stays uppercase")
checkEqual(SelectionWord.styled("viação", like: "VIADÃO"), "VIAÇÃO", "uppercase candidate is uppercased")

func checkClose(_ got: CGFloat, _ want: CGFloat, _ message: String, file: String = #file, line: Int = #line) {
    check(abs(got - want) < 0.001, "\(message): got \(got), want \(want)", file: file, line: line)
}

// ---- real bundled-data index (built from decoder/lang/pt by the same script the build uses)

let testsDir = URL(fileURLWithPath: #filePath).standardizedFileURL.deletingLastPathComponent()
let repoRoot = testsDir.deletingLastPathComponent().deletingLastPathComponent()
let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("naimer-index-test-\(UUID().uuidString)")
let indexURL = tempDir.appendingPathComponent("ptbr-index.bin")
var realIndex: WordIndex?
do {
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["python3", repoRoot.appendingPathComponent("ios/scripts/build_word_index.py").path,
                         "--out", indexURL.path]
    try process.run()
    process.waitUntilExit()
    checkEqual(process.terminationStatus, 0, "build_word_index.py succeeds on real data")
    realIndex = WordIndex(path: indexURL.path)
} catch {
    check(false, "could not build real index: \(error)")
}
if let index = realIndex {
    let fromViacao = index.alternatives(for: "viação", limit: 8)
    check(fromViacao.contains("viadão"), "real index offers viadão as an alternative to viação (got \(fromViacao))")
    check(!fromViacao.contains("viação"), "real index excludes the selected spelling itself")
    let fromViadao = index.alternatives(for: "viadão", limit: 8)
    check(fromViadao.contains("viação"), "real index offers viação as an alternative to viadão (got \(fromViadao))")
    check(index.alternatives(for: "VIAÇÃO", limit: 8).contains("viadão"), "real index lookup ignores case")
    check(index.alternatives(for: "viação viadão", limit: 8).isEmpty, "two-word selection offers no candidates")
} else {
    check(false, "WordIndex opens the real index built from decoder/lang/pt")
}
let alternatives: (String) -> [String] = { realIndex?.alternatives(for: $0, limit: 8) ?? [] }

// ---- the ten columns as ten keys

checkEqual(NaimerColumns.columnLetters, [["q", "a", "z"], ["w", "s", "x"], ["e", "d", "c"], ["r", "f", "v"],
                                         ["t", "g", "b"], ["y", "h", "n"], ["u", "j", "m"], ["i", "k"], ["o", "l"], ["p"]],
           "each column's letters, top row down")

for width in [428, 414, 390, 375, 320, 926, 667] as [CGFloat] {
    for strip in [false, true] {
        let height = KeyboardLayout.preferredHeight(width: width)
        let layout = KeyboardLayout(width: width, height: height, stripShown: strip)
        let name = "\(Int(width))pt\(strip ? " with strip" : "")"
        let grid = layout.keysGrid

        // touch areas tile the keyboard from top to bottom: no dead band between strip, columns and bottom row
        checkClose(layout.stripArea.maxY, layout.keysArea.minY, "\(name): strip area meets the columns")
        checkClose(layout.keysArea.maxY, layout.bottomArea.minY, "\(name): columns meet the bottom row")
        checkClose(layout.bottomArea.maxY, height, "\(name): bottom row reaches the bottom")
        if !strip { checkClose(layout.keysArea.minY, 0, "\(name): columns reach the top edge") }
        checkClose(layout.keysFaceBottom + layout.rowGap, layout.bottomFaceTop, "\(name): one row gap above the bottom row")
        check(grid.faceTop > 0 && grid.faceBottom < grid.size.height, "\(name): column faces inside their area")
        let minimumRow: CGFloat = layout.landscape ? (strip ? 25 : 38) : (strip ? 33 : 44)
        check(grid.rowHeight >= minimumRow, "\(name): letters keep key-sized rows (\(grid.rowHeight))")

        // ten equal slots edge to edge; faces one gap apart, half a gap from the screen edges
        var x: CGFloat = 0
        for column in 0..<10 {
            let slot = grid.slot(column)
            checkClose(slot.minX, x, "\(name): slot \(column) starts where the previous one ends")
            checkClose(slot.width, width / 10, "\(name): slot \(column) is a tenth of the width")
            x = slot.maxX
            let face = grid.columnFace(slotWidth: slot.width)
            checkClose(face.minX, layout.columnGap / 2, "\(name): face \(column) half a gap into its slot")
            checkClose(face.width, slot.width - layout.columnGap, "\(name): face \(column) width")
            checkClose(face.minY, grid.faceTop, "\(name): face \(column) top")
            checkClose(face.height, grid.faceHeight, "\(name): face \(column) is one face the whole height")
        }
        checkClose(x, width, "\(name): slots reach the right edge")

        // every point of every column is that column: slot edges, centers, and the junction with the next column
        for column in 0..<10 {
            let slot = grid.slot(column)
            for px in [slot.minX + 0.01, slot.midX, slot.maxX - 0.01] {
                checkEqual(grid.index(atX: px), column, "\(name): x \(px) is column \(column)")
            }
            if column > 0 { checkEqual(grid.index(atX: slot.minX), column, "\(name): a junction goes to the right column") }
        }
        checkEqual(grid.index(atX: -4), 0, "\(name): left of the screen edge: first column")
        checkEqual(grid.index(atX: width + 4), 9, "\(name): right of the screen edge: last column")

        // rows (for the letter typed literally): centers, edges and the junctions halfway through the gaps
        for row in 0..<3 { checkEqual(grid.row(atY: grid.rowCenterY(row)), row, "\(name): center of row \(row)") }
        checkEqual(grid.row(atY: 0), 0, "\(name): the top edge is the top row")
        checkEqual(grid.row(atY: grid.size.height), 2, "\(name): the bottom edge is the bottom row")
        let junction1 = grid.rowTop(1) - grid.splitGap / 2
        let junction2 = grid.rowTop(2) - grid.splitGap / 2
        checkEqual(grid.row(atY: junction1 - 0.01), 0, "\(name): above the first junction")
        checkEqual(grid.row(atY: junction1), 1, "\(name): at the first junction")
        checkEqual(grid.row(atY: junction2 - 0.01), 1, "\(name): above the second junction")
        checkEqual(grid.row(atY: junction2), 2, "\(name): at the second junction")
        check(grid.faceTop < grid.rowCenterY(0) && grid.rowCenterY(0) < grid.rowCenterY(1)
                && grid.rowCenterY(1) < grid.rowCenterY(2) && grid.rowCenterY(2) < grid.faceBottom,
              "\(name): letters stacked in the rows' places inside the face")

        // letters as separate keys: one gap apart, the column's last letter down to the bottom (no hole under K, L, P)
        for letters in NaimerColumns.columnLetters {
            var previousBottom: CGFloat?
            for row in 0..<letters.count {
                let face = grid.letterFace(row: row, count: letters.count, slotWidth: width / 10)
                if let previousBottom { checkClose(face.minY - previousBottom, grid.splitGap, "\(name): gap above \(letters[row])") }
                previousBottom = face.maxY
            }
            checkClose(previousBottom ?? 0, grid.faceBottom, "\(name): \(letters.joined()) reaches the bottom when split")
        }

        // the bottom row: both Shift keys and delete, ten columns' worth, edge to edge, every point a key
        for globe in [false, true] {
            let row = BottomRow(globe: globe)
            checkClose(row.weights.reduce(0, +), 10, "bottom row weighs ten columns")
            checkEqual(row.keys.contains(.globe), globe, "globe only when the phone has none")
            check([.shiftLeft, .shiftRight, .delete, .enter, .space, .plane].allSatisfy(row.keys.contains),
                  "both Shift keys, delete, return, space and 123 in the bottom row")
            let slots = row.slots(width: width, height: layout.bottomArea.height)
            checkClose(slots.first?.minX ?? -1, 0, "\(name): bottom row starts at the left edge")
            checkClose(slots.last?.maxX ?? -1, width, "\(name): bottom row reaches the right edge")
            for (i, slot) in slots.enumerated() {
                checkEqual(row.index(atX: slot.midX, width: width), i, "\(name): middle of \(row.keys[i])")
                check(slot.width - layout.columnGap >= 26, "\(name): \(row.keys[i]) wide enough (\(slot.width))")
            }
            checkEqual(row.index(atX: width + 2, width: width), slots.count - 1, "\(name): past the right edge")
        }
    }
}
checkEqual(KeyboardLayout.preferredHeight(width: 428), 244, "iPhone 13 Pro Max keyboard height")
checkEqual(KeyboardLayout.preferredHeight(width: 375), 234, "narrow iPhone keyboard height")
checkEqual(KeyboardLayout.preferredHeight(width: 926), 196, "sideways: a lower keyboard")

// ---- one press per touch

var tracker = PressTracker()
checkEqual(tracker.begin("one"), [.press], "a touch presses")
checkEqual(tracker.begin("two"), [.release, .press], "a second finger on the same key ends the first press first")
checkEqual(tracker.end("one"), [], "the first finger lifting later changes nothing")
checkEqual(tracker.end("two"), [.release], "the owner lifting releases")
checkEqual(tracker.end("two"), [], "released once")
checkEqual(tracker.cancel(), [], "nothing to cancel")
_ = tracker.begin("three")
checkEqual(tracker.cancel(), [.release], "a key going away releases its press")

// ---- the link: greeting, keys, split lines, stalls, drops

do {
    let scheduler = ManualScheduler()
    let pc = FakePC()
    let link = Link(scheduler: scheduler, makeTransport: pc.makeTransport)
    var states: [Link.State] = []
    var messages: [[String: Any]] = []
    link.onState = { states.append($0) }
    link.onMessage = { messages.append($0) }
    link.start()
    checkEqual(states, [.failed("sem o endereço do PC (abra o app Naimer)")], "no PC address: nothing dialled")
    checkEqual(pc.connections.count, 0, "no PC address: no connection")
    link.host = "pc"
    link.stop()
    link.start()
    checkEqual(states.last, .connecting, "dialling")
    pc.current?.open()
    checkEqual(pc.current?.sent("hello").count, 1, "hello once connected")
    pc.current?.receive(["ready": true])
    check(!link.isReady, "the PC's greeting alone does not say its ten keys are on")
    pc.current?.receive(["ready": true, "keys": 10])
    check(link.isReady, "the answer to hello does")
    pc.current?.receive(["ready": false, "keys": 26])
    check(!link.isReady && link.pcKeys26, "the PC on 26 keys: not for the phone")
    pc.current?.receive(["ready": true, "keys": 10])
    messages.removeAll()
    pc.current?.receiveRaw("{\"po")
    pc.current?.receiveRaw("st\":[1,\"a\"]}\n{\"pong\":0}\n{\"id\"")
    checkEqual(messages.count, 2, "whole lines only")
    pc.current?.receiveRaw(":5,\"way\":\"pass\"}\nnot json\n")
    checkEqual(messages.compactMap { $0.keys.sorted().first }, ["post", "pong", "id"], "lines split anywhere, in order")

    link.probe()
    check(link.stalled && !link.isReady, "an unanswered key: stalled")
    checkEqual(states.last, .stalled, "stalled is told")
    pc.current?.receive(["pong": 0])
    check(!link.stalled && link.isReady, "heard again: ready again")
    checkEqual(states.last, .ready(true), "ready is told again")

    let generation = link.generation
    link.probe()
    scheduler.advance(Link.probeWait + 0.01)
    check(!link.connected, "stalled and silent: dropped")
    checkEqual(states.last, .failed("o PC parou de responder"), "the drop is told")
    scheduler.advance(Link.retryAfter)
    checkEqual(pc.connections.count, 2, "dialled again")
    pc.connect()
    check(link.isReady && link.generation == generation + 1, "a new connection, a new generation")

    scheduler.advance(Link.pingEvery + 0.01)
    check((pc.current?.sent("ping").count ?? 0) >= 1, "pings while connected")
    scheduler.advance(Link.silenceLimit + Link.pingEvery)
    check(!link.connected, "a PC silent for long is dropped")
    let gone = pc.connections[1]
    gone.receive(["ready": true, "keys": 10])
    check(!link.connected, "a closed connection's late lines change nothing")

    scheduler.advance(Link.retryAfter)
    pc.connect()
    check(link.isReady, "connected a third time")
    pc.current?.drop()
    check(!link.connected && !link.isReady, "a dropped connection")
    link.stop()
    scheduler.advance(30)
    checkEqual(pc.connections.count, 3, "stopped: no more dialling")
}

// ---- the typing session against a fake PC and a fake field

final class Rig {
    let scheduler = ManualScheduler()
    let pc = FakePC()
    let host = FakeTextHost()
    let link: Link
    let session: KeyboardSession
    var toasts: [String] = []

    init(text: String = "", online: Bool = true, fullAccess: Bool = true) {
        link = Link(scheduler: scheduler, makeTransport: pc.makeTransport)
        link.host = "pc"
        session = KeyboardSession(host: host, link: link, scheduler: scheduler, alternatives: alternatives)
        host.set(text)
        session.fullAccess = fullAccess
        session.onToast = { [unowned self] text, _ in self.toasts.append(text) }
        session.appear()
        if online { pc.connect() }
    }

    var sent: [[String: Any]] { pc.current?.sent ?? [] }
    var kinds: [String] { sent.compactMap { $0["t"] as? String } }
    func sent(_ t: String) -> [[String: Any]] { pc.current?.sent(t) ?? [] }
    var lastKey: [String: Any] { pc.keys.last ?? [:] }

    func tap(_ key: TypedKey) {
        session.press(key)
        session.release(key)
    }

    func type(_ letters: [(String, Int)]) {
        for (letter, column) in letters { tap(.letter(letter, column: column)) }
    }

    func select(_ part: String) {
        check(host.select(part), "select \(part)")
        session.hostChanged()
    }
}

do {
    let rig = Rig()
    check(!rig.session.typesLiterally, "online: ten whole columns")
    checkEqual(rig.kinds, ["hello", "break", "above"], "connected: hello, then the PC's line starts from the field")
    rig.type([("q", 0), ("a", 0), ("z", 0)])
    checkEqual(rig.pc.keys.map { JSONValue.int($0["code"]) ?? -1 }, [0, 0, 0], "Q, A and Z are one PC key")
    checkEqual(rig.sent("up").count, 3, "each key goes up")
    checkEqual(rig.host.text, "", "nothing typed before the PC answers")
    let keys = rig.pc.keys
    rig.pc.answer(keys[0], way: "edit", text: "a")
    rig.pc.answer(keys[1], way: "edit", d: 1, text: "as")
    rig.pc.answer(keys[2], way: "pass")
    checkEqual(rig.host.text, "asa", "edits retype the run; pass types the PC key's own character")
    checkEqual(rig.session.pendingCount, 0, "all answered")

    rig.tap(.letter("w", column: 1))
    rig.pc.answer(rig.lastKey, way: "edit", d: 4, text: "x")
    checkEqual(rig.host.text, "asa", "an edit reaching before the PC's run is refused")
    checkEqual(Array(rig.kinds.suffix(2)), ["break", "above"], "and the PC reads the field again")

    rig.pc.current?.receive(["id": -7, "way": "edit", "d": 0, "text": "zzz"])
    rig.pc.answer(keys[0], way: "edit", text: "again")
    checkEqual(rig.host.text, "asa", "answers to no key, or answered already, change nothing")
}

do {
    let rig = Rig()
    rig.type([("v", 3), ("i", 7)])
    rig.scheduler.advance(KeyboardSession.answerWait + 0.01)
    checkEqual(rig.host.text, "vi", "keys the PC leaves unanswered are typed as touched")
    check(rig.link.stalled && rig.session.typesLiterally, "the PC counts as stalled: letters type themselves")
    let sentKeys = rig.pc.keys.count
    rig.tap(.letter("a", column: 0))
    checkEqual(rig.host.text, "via", "while stalled a key types at once")
    checkEqual(rig.pc.keys.count, sentKeys, "and does not wait for the PC")
    rig.pc.answer(rig.pc.keys[0], way: "edit", text: "XX")
    checkEqual(rig.host.text, "via", "the late answer is not applied")
    check(!rig.session.typesLiterally, "the PC heard again: online")
    checkEqual(rig.sent("above").last?["before"] as? String, "via", "and it starts from what is typed")
}

do {
    let rig = Rig(text: "olá")
    rig.tap(.letter("q", column: 0))
    rig.scheduler.advance(0.2)
    rig.host.set("olá mundo")
    rig.session.hostChanged()
    checkEqual(rig.session.pendingCount, 0, "the field changed under the keyboard: pending answers dropped")
    rig.pc.answer(rig.lastKey, way: "edit", text: "a")
    checkEqual(rig.host.text, "olá mundo", "an answer from before the change is not applied")
    checkEqual(rig.sent("above").last?["before"] as? String, "olá mundo", "the PC reads the field again")
}

do {
    let rig = Rig(text: "a viação, ok")
    rig.select("viação")
    guard case let .alternatives(word, candidates) = rig.session.strip else {
        fatalError("selecting a word shows its alternatives (got \(rig.session.strip))")
    }
    checkEqual(word.token, "viação", "the selected word")
    check(candidates.contains("viadão"), "viadão is offered for viação (got \(candidates))")
    checkEqual(rig.sent("break").last?["why"] as? String, "mouse", "selecting ends the PC's line")
    check(!rig.session.typesLiterally, "alternatives keep the ten columns")
    rig.session.pick("viadão")
    checkEqual(rig.host.text, "a viadão, ok", "picking replaces just the selected word")
    checkEqual(rig.session.strip, .none, "the strip goes away")
    checkEqual(rig.sent("above").last?["before"] as? String, "a viadão", "the PC starts after the correction")
    rig.scheduler.advance(0.2)
    rig.pc.current?.receive(["post": [6, "viação"]])
    rig.pc.current?.receive(["post": [0, "!"]])
    checkEqual(rig.host.text, "a viadão, ok", "a late change from the PC never undoes the correction")

    rig.host.placeCursor(12)
    rig.session.hostChanged()
    rig.tap(.space)
    rig.pc.answer(rig.lastKey, way: "pass")
    checkEqual(rig.host.text, "a viadão, ok ", "typing goes on")
    rig.pc.current?.receive(["post": [1, "!"]])
    checkEqual(rig.host.text, "a viadão, ok!", "the PC's changes within its new run apply")

    rig.select("viadão, ok")
    checkEqual(rig.session.strip, .none, "two words selected: no alternatives")
}

do {
    let rig = Rig(text: "a viação, ok")
    rig.select("viação,")
    rig.session.retype()
    checkEqual(rig.session.strip, .retyping(armed: true), "Redigitar waits for the first letter")
    check(rig.session.typesLiterally, "retyping: separate letters")
    checkEqual(rig.sent("break").last?["why"] as? String, "key", "the PC's line ends")
    let keysBefore = rig.pc.keys.count
    rig.type([("v", 3), ("i", 7), ("a", 0), ("d", 2), ("ã", 0), ("o", 8)])
    checkEqual(rig.host.text, "a viadão, ok", "the letters exactly as touched, the comma kept after the word")
    checkEqual(rig.host.cursor, 8, "the cursor stays before the comma")
    checkEqual(rig.pc.keys.count, keysBefore, "nothing goes to the PC while retyping")
    checkEqual(rig.session.strip, .retyping(armed: false), "retyping goes on until Concluir, space or return")
    rig.session.endRetyping()
    check(!rig.session.typesLiterally, "Concluir: the ten columns again")
    checkEqual(rig.session.strip, .none, "no strip")
    checkEqual(rig.sent("above").last?["before"] as? String, "a viadão", "the PC starts after the retyped word")
    rig.pc.current?.receive(["post": [6, "viação"]])
    checkEqual(rig.host.text, "a viadão, ok", "the retyped word stays")

    rig.select("viadão")
    rig.session.retype()
    rig.session.endRetyping()
    guard case .alternatives = rig.session.strip else { fatalError("Cancelar brings the alternatives back") }
    checkEqual(rig.host.text, "a viadão, ok", "Cancelar changes nothing")
    rig.session.retype()
    rig.tap(.space)
    checkEqual(rig.host.text, "a viadão, ok", "a key other than a letter before the first letter cancels too")
    rig.session.retype()
    rig.tap(.letter("q", column: 0))
    rig.tap(.space)
    checkEqual(rig.host.text, "a q , ok", "space after retyping types a space and ends it")
    check(!rig.session.typesLiterally, "online again")
}

do {
    let rig = Rig(text: "uma casa")
    rig.select("casa")
    rig.tap(.letter("q", column: 0))
    checkEqual(rig.host.text, "uma ", "typing over a selection removes it first")
    checkEqual(JSONValue.int(rig.lastKey["code"]), 0, "then the key goes to the PC")
    rig.pc.answer(rig.lastKey, way: "edit", text: "a")
    checkEqual(rig.host.text, "uma a", "and its answer applies")
    rig.select("uma")
    let keysBefore = rig.pc.keys.count
    rig.session.press(.delete)
    rig.scheduler.advance(1)
    rig.session.release(.delete)
    checkEqual(rig.host.text, " a", "delete on a selection deletes the selection only")
    checkEqual(rig.pc.keys.count, keysBefore, "and does not repeat into the text")
}

do {
    let rig = Rig(text: "abc")
    rig.session.press(.delete)
    rig.scheduler.advance(KeyboardSession.repeatDelay + 2 * KeyboardSession.repeatEvery + 0.001)
    let deletes = rig.pc.keys.filter { JSONValue.int($0["code"]) == 51 }
    checkEqual(deletes.map { JSONValue.bool($0["rep"]) ?? false }, [false, true, true, true], "held delete repeats")
    rig.session.release(.delete)
    for key in deletes { rig.pc.answer(key, way: "pass") }
    checkEqual(rig.host.text, "", "each repeat deletes")
    checkEqual(rig.sent("up").filter { JSONValue.int($0["code"]) == 51 }.count, 1, "one release")
    rig.scheduler.advance(1)
    checkEqual(rig.pc.keys.count, deletes.count, "released: no more repeats")
}

do {
    let rig = Rig()
    rig.session.press(.letter("q", column: 0))
    rig.session.press(.letter("w", column: 1))
    rig.session.release(.letter("q", column: 0))
    rig.session.release(.letter("w", column: 1))
    let events = rig.sent.compactMap { m -> String? in
        guard let t = m["t"] as? String, t == "key" || t == "up" else { return nil }
        return "\(t)\(JSONValue.int(m["code"]) ?? -1)"
    }
    checkEqual(events, ["key0", "key1", "up0", "up1"], "overlapping presses on two columns keep their order")
}

do {
    let rig = Rig()
    rig.session.press(.letter("p", column: 9))
    let dropped = rig.pc.current!
    dropped.drop()
    checkEqual(rig.host.text, "p", "a key in flight when the PC drops is typed as touched")
    check(rig.session.typesLiterally, "offline: separate letters")
    rig.session.release(.letter("p", column: 9))
    checkEqual(dropped.sent("up").count, 0, "no release told to a connection that is gone")
    rig.tap(.letter("l", column: 8))
    checkEqual(rig.host.text, "pl", "offline every key types its letter")
    rig.scheduler.advance(Link.retryAfter)
    rig.pc.connect()
    check(!rig.session.typesLiterally, "dialled again: online")
    checkEqual(rig.sent("above").last?["before"] as? String, "pl", "the PC starts from the field")
    checkEqual(rig.toasts.filter { $0 == "PC conectado" }.count, 2, "connected is said again after a drop")
}

do {
    let rig = Rig()
    rig.pc.current?.receive(["ready": false, "keys": 26])
    check(rig.session.typesLiterally, "the PC on 26 keys: letters type themselves")
    check(rig.toasts.contains { $0.contains("26 teclas") }, "and the person is told how to switch back")
    rig.tap(.letter("z", column: 0))
    checkEqual(rig.host.text, "z", "typed here")
    checkEqual(rig.pc.keys.count, 0, "not sent")
    rig.pc.current?.receive(["ready": true, "keys": 10])
    check(!rig.session.typesLiterally, "ten keys again: online")
}

do {
    let rig = Rig(online: false)
    rig.pc.current?.open()
    rig.pc.current?.receive(["ready": true])
    check(rig.session.typesLiterally, "the greeting alone keeps the letters literal")
    rig.tap(.letter("q", column: 0))
    checkEqual(rig.host.text, "q", "typed here")
    checkEqual(rig.pc.keys.count, 0, "no key sent before the PC answered hello")
}

do {
    let rig = Rig()
    rig.session.shiftDown(PCKey.leftShift)
    rig.session.shiftUp(PCKey.leftShift)
    check(rig.session.shiftLit, "a lone Shift tap: the next letter is a capital")
    rig.tap(.letter("q", column: 0))
    checkEqual(JSONValue.int(rig.lastKey["mods"]), 1, "sent with Shift")
    check(!rig.session.shiftLit, "used once")
    rig.pc.answer(rig.lastKey, way: "pass")
    checkEqual(rig.host.text, "A", "the PC key's own character, shifted")
    checkEqual(rig.sent("shift").count, 2, "the PC sees Shift go down and up")
}

do {
    let rig = Rig()
    rig.session.press(.letter("q", column: 0))
    rig.session.shiftDown(PCKey.rightShift)
    let transport = rig.pc.current!
    rig.session.disappear()
    checkEqual(transport.sent("up").count, 1, "hidden with a key down: the PC is told it went up")
    checkEqual(transport.sent("shift").filter { JSONValue.bool($0["down"]) == false }.count, 1, "and Shift too")
    check(transport.cancelled, "the connection is closed")
}

do {
    let rig = Rig()
    rig.tap(.letter("q", column: 0))
    rig.tap(.symbol(":", code: nil, shift: false))
    checkEqual(rig.host.text, "", "':' waits for the key before it")
    rig.pc.answer(rig.lastKey, way: "edit", text: "a")
    checkEqual(rig.host.text, "a:", "then it comes after it")
    checkEqual(rig.sent("above").last?["before"] as? String, "a:", "and the PC starts after it")
}

do {
    let rig = Rig(text: "oi")
    rig.session.appear()
    check(!rig.session.typesLiterally, "shown again on a live connection: still online")
    checkEqual(Array(rig.kinds.suffix(2)), ["break", "above"], "and the PC starts from the field again")
    checkEqual(rig.pc.connections.count, 1, "without dialling again")
}

do {
    let rig = Rig(online: false, fullAccess: false)
    checkEqual(rig.pc.connections.count, 0, "no Full Access: the PC is not dialled")
    check(rig.toasts.contains { $0.contains("Acesso Total") }, "and the person is told why")
    rig.type([("z", 0), ("k", 7), ("p", 9)])
    checkEqual(rig.host.text, "zkp", "every key types its own letter")
}

do {
    let first = Rig()
    let second = Rig()
    first.tap(.letter("q", column: 0))
    second.tap(.letter("q", column: 0))
    check(JSONValue.int(first.lastKey["id"]) != JSONValue.int(second.lastKey["id"]),
          "ids start at random: an answer meant for another keyboard is not taken for this one's key")
}

// ---- the protocol against the real PC side: linux/naimer_linux.py and linux/phone.py (ios/tests/pc_harness.py)

/// The harness process: the phone's bytes go to its stdin, the PC's lines come back on its stdout.
final class HarnessPC {
    let transport = PipeTransport()
    private(set) var core: [[String: Any]] = []
    private(set) var linesToPhone: [[String: Any]] = []
    /// Called after each line the PC sent was handed to the phone.
    var afterLine: ([String: Any]) -> Void = { _ in }
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let lock = NSLock()
    private var incoming = Data()
    private var partial = Data()

    init?(arguments: [String] = []) {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", testsDir.appendingPathComponent("pc_harness.py").path] + arguments
        process.standardInput = input
        process.standardOutput = output
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            guard let self else { return }
            self.lock.lock()
            self.incoming.append(data)
            self.lock.unlock()
        }
        do { try process.run() } catch { return nil }
        transport.write = { [weak self] data in self?.input.fileHandleForWriting.write(data) }
    }

    func control(_ line: String) {
        input.fileHandleForWriting.write(Data((line + "\n").utf8))
    }

    private func pump() {
        lock.lock()
        partial.append(incoming)
        incoming = Data()
        lock.unlock()
        while let newline = partial.firstIndex(of: 10) {
            let line = String(decoding: partial[partial.startIndex..<newline], as: UTF8.self)
            partial.removeSubrange(partial.startIndex...newline)
            if line.hasPrefix("P ") {
                let json = String(line.dropFirst(2))
                let message = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
                linesToPhone.append(message)
                transport.onData(Data((json + "\n").utf8))
                afterLine(message)
            } else if line.hasPrefix("#core ") {
                let json = Data(line.dropFirst(6).utf8)
                core.append((try? JSONSerialization.jsonObject(with: json)) as? [String: Any] ?? [:])
            } else if line == "#closed" {
                transport.onClose("o PC fechou a conexão")
            }
        }
    }

    @discardableResult
    func wait(_ what: String, timeout: TimeInterval = 5, until condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        repeat {
            pump()
            if condition() { return true }
            usleep(2_000)
        } while Date() < end
        check(false, "protocol: \(what) (timed out)")
        return false
    }

    func core(_ t: String) -> [[String: Any]] { core.filter { $0["t"] as? String == t } }

    func stop() {
        try? input.fileHandleForWriting.close()
        process.waitUntilExit()
    }
}

/// The phone's end of the harness: the pipe is open as soon as it starts.
final class PipeTransport: LinkTransport {
    var onReady: () -> Void = {}
    var onData: (Data) -> Void = { _ in }
    var onClose: (String) -> Void = { _ in }
    var write: (Data) -> Void = { _ in }
    func start() { onReady() }
    func send(_ data: Data) { write(data) }
    func cancel() {}
}

if let pc = HarnessPC() {
    let scheduler = ManualScheduler()
    let host = FakeTextHost()
    let link = Link(scheduler: scheduler) { _, _ in pc.transport }
    let session = KeyboardSession(host: host, link: link, scheduler: scheduler, alternatives: alternatives)
    var readyAfterLine: [Bool] = []
    pc.afterLine = { _ in readyAfterLine.append(link.isReady) }
    link.host = "127.0.0.1"
    session.appear()
    pc.wait("the phone goes online") { link.isReady }
    checkEqual(readyAfterLine.first, false, "protocol: naimer_linux's greeting {\"ready\":true} alone keeps the phone literal")
    pc.wait("naimer-core is told the phone's field") { !pc.core("above").isEmpty }
    checkEqual(pc.core("front").first?["app"] as? String, "iphone", "protocol: naimer-core types for the phone")

    func press(_ letter: String, _ column: Int) {
        session.press(.letter(letter, column: column))
        session.release(.letter(letter, column: column))
        pc.wait("the answer to \(letter)") { session.pendingCount == 0 }
    }
    for (letter, column) in [("v", 3), ("i", 7), ("a", 0), ("c", 2), ("a", 0), ("o", 8)] { press(letter, column) }
    checkEqual(host.text, "riaeao", "protocol: each column's key answered with an edit of the word so far")
    session.press(.space)
    session.release(.space)
    pc.wait("the answer to space") { session.pendingCount == 0 }
    checkEqual(host.text, "viação ", "protocol: space retypes the word with its accents and lets the space through")
    checkEqual(pc.core("key").map { JSONValue.int($0["code"]) ?? -1 },
               [3, 7, 0, 2, 0, 8].map { Int(NaimerColumns.pcCodes[$0]) } + [Int(PCKey.space)],
               "protocol: naimer-core got the columns' PC keys and space")
    pc.wait("every release reaches naimer-core") { pc.core("up").count == 7 }

    host.select("viação")
    session.hostChanged()
    if case let .alternatives(_, candidates) = session.strip {
        check(candidates.contains("viadão"), "protocol: selecting viação offers viadão")
    } else {
        check(false, "protocol: selecting a word shows alternatives")
    }
    session.pick("viadão")
    checkEqual(host.text, "viadão ", "protocol: the alternative replaces the selection")
    pc.wait("naimer-core reads the corrected field") { pc.core("above").last?["before"] as? String == "viadão" }
    let linesBefore = pc.linesToPhone.count
    pc.control("#post 6 viação")
    pc.control("#post 0 !")
    pc.wait("the late changes reach the phone") { pc.linesToPhone.count >= linesBefore + 2 }
    checkEqual(host.text, "viadão ", "protocol: naimer-core's late change does not undo the correction")

    pc.control("#keys 26")
    pc.wait("the PC on 26 keys") { !link.isReady }
    let keysSent = pc.core("key").count
    host.placeCursor(7)
    scheduler.advance(0.2)
    session.hostChanged()
    session.press(.letter("q", column: 0))
    session.release(.letter("q", column: 0))
    checkEqual(host.text, "viadão q", "protocol: with the PC on 26 keys the phone types the letter itself")
    pc.control("#keys 10")
    pc.wait("ten keys again") { link.isReady }
    pc.wait("naimer-core reads the field again") { pc.core("above").last?["before"] as? String == "viadão q" }
    checkEqual(pc.core("key").count, keysSent, "protocol: no key reached naimer-core meanwhile")

    session.press(.letter("p", column: 9))
    pc.control("#close")
    pc.wait("the PC drops the phone") { !link.connected }
    session.release(.letter("p", column: 9))
    checkEqual(host.text, "viadão qp", "protocol: a key pressed as the PC drops is typed once")
    check(session.typesLiterally, "protocol: offline the letters type themselves")
    pc.stop()
} else {
    check(false, "protocol: could not start ios/tests/pc_harness.py")
}

try? FileManager.default.removeItem(at: tempDir)

if failures > 0 {
    print("\(failures) test(s) failed")
    exit(1)
}
print("OK: columns, selection, real index, geometry and hit areas, presses, link, typing session, protocol with naimer_linux.py")
