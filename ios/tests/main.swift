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

// ---- the PC's marks on I K, O L and P: the same as the PC's own map (decoder/homerow/keymap.py, QWERTY, both hands)

do {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["python3", "-c", """
        import json, sys
        from homerow import keymap
        json.dump({'columns': keymap.COLUMNS, 'shifted': keymap.SHIFTED, 'keys': keymap.HOME_KEYS}, sys.stdout)
        """]
    process.currentDirectoryURL = repoRoot.appendingPathComponent("decoder")
    var environment = ProcessInfo.processInfo.environment
    environment["HOMEROW_LAYOUT"] = "qwerty"
    environment["HOMEROW_HAND"] = ""
    environment["NAIMER_SUPPORT"] = tempDir.path
    process.environment = environment
    process.standardOutput = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    checkEqual(process.terminationStatus, 0, "keymap.py reads")
    let map = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    let columns = map?["columns"] as? [String: String] ?? [:]
    let shifted = map?["shifted"] as? [String: String] ?? [:]
    checkEqual(map?["keys"] as? String, String(LocalRun.columnKeys), "the PC's home keys, one per column")
    for (column, key) in LocalRun.columnKeys.enumerated() {
        let pcMarks = (columns[String(key)] ?? "").filter { !$0.isLetter }
        let mine = NaimerColumns.marks.filter { $0.column == column }
        checkEqual(String(mine.map(\.plain)), pcMarks, "column \(column): the PC's marks, in its order")
        let letters = NaimerColumns.columnLetters[column]
        for (i, mark) in mine.enumerated() {
            // down the column after its letters, the last two (/ and ') sharing the bottom place
            checkEqual(mark.row, min(2, letters.count + i), "\(mark.plain): its place under \(letters.joined())")
            checkEqual(shifted[String(mark.shifted)], String(mark.plain), "\(mark.plain) with Shift is \(mark.shifted)")
            checkEqual(LocalRun.key(for: mark.plain), key, "\(mark.plain) is the \(key) key for the decoder")
            checkEqual(LocalRun.key(for: mark.shifted), Character(key.uppercased()), "\(mark.shifted) is \(key) with Shift")
            checkEqual(NaimerColumns.shifted(String(mark.plain)), String(mark.shifted), "Shift makes \(mark.plain) \(mark.shifted)")
            checkEqual(NaimerColumns.unshifted(String(mark.shifted)), String(mark.plain), "and back")
        }
    }
    checkEqual(shifted.count, NaimerColumns.marks.count, "every shifted mark of the PC is on a column")
    checkEqual(NaimerColumns.shifted("ç"), "Ç", "a letter with Shift is its capital")
    checkEqual(NaimerColumns.unshifted("Ç"), "ç", "and back")
} catch {
    check(false, "keymap.py: \(error)")
}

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

        // what a touch shows: the touched row's letter; while the columns are whole, the PC's mark in the empty places
        // under K, L and P (the touched side's of / and '); when letters type themselves, K, L and P below them
        let slotWidth = width / 10
        for column in 0..<10 {
            let letters = NaimerColumns.columnLetters[column]
            for row in 0..<3 {
                for y in [grid.rowCenterY(row), grid.rowTop(row) + 1, grid.rowTop(row) + grid.rowHeight - 1] {
                    for x in [1, slotWidth * 0.3, slotWidth / 2 - 0.01, slotWidth / 2, slotWidth * 0.7, slotWidth - 1] {
                        let point = CGPoint(x: x, y: y)
                        let marks = NaimerColumns.marks(column: column, row: row)
                        let whole = grid.reading(column: column, at: point, slotWidth: slotWidth, whole: true)
                        let split = grid.reading(column: column, at: point, slotWidth: slotWidth, whole: false)
                        if row < letters.count {
                            checkEqual(whole, letters[row], "\(name): (\(column), \(row)) is its letter")
                        } else {
                            let side = marks.count > 1 && x >= slotWidth / 2 ? 1 : 0
                            checkEqual(whole, String(marks[side].plain), "\(name): (\(column), \(row)) x \(x) is its mark")
                        }
                        checkEqual(split, letters[min(row, letters.count - 1)], "\(name): split, (\(column), \(row)) a letter")
                    }
                }
            }
            checkEqual(grid.reading(column: column, at: CGPoint(x: 1, y: grid.size.height), slotWidth: slotWidth,
                                    whole: true), column >= 7 ? String(NaimerColumns.marks(column: column, row: 2)[0].plain)
                                                               : letters[2], "\(name): the bottom edge of column \(column)")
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

    init(text: String = "", online: Bool = true, fullAccess: Bool = true, local: LocalEngine? = nil,
         mode: KeyboardMode = .auto, profile: LocalProfile = LocalProfile()) {
        link = Link(scheduler: scheduler, makeTransport: pc.makeTransport)
        link.host = "pc"
        session = KeyboardSession(host: host, link: link, scheduler: scheduler, local: local, profile: profile,
                                  alternatives: alternatives)
        host.set(text)
        session.fullAccess = fullAccess
        session.mode = mode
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

    /// Touches the keys of lower-case QWERTY letters and spaces.
    func typeLetters(_ text: String) {
        for character in text {
            if character == " " {
                tap(.space)
            } else {
                tap(.letter(String(character), column: NaimerColumns.column(for: character)!))
            }
        }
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

// the marks under K, L and P online: the column's PC key like its letters (Shift with it), the PC's reading typed as
// it comes; unanswered, what was touched, with Shift's mark
do {
    let rig = Rig()
    rig.tap(.letter("o", column: 8))
    rig.tap(.letter("i", column: 7))
    rig.tap(.letter(",", column: 7))
    let keys = rig.pc.keys
    checkEqual(keys.map { JSONValue.int($0["code"]) ?? -1 }, [37, 40, 40], "the comma's place is the IK key, as i is")
    checkEqual(keys.map { JSONValue.int($0["mods"]) ?? -1 }, [0, 0, 0], "no Shift")
    rig.pc.answer(keys[0], way: "edit", text: "o")
    rig.pc.answer(keys[1], way: "edit", d: 1, text: "oi")
    rig.pc.answer(keys[2], way: "edit", d: 2, text: "ok")
    checkEqual(rig.host.text, "ok", "the PC reads the column: the comma's place gives no preference")
    rig.tap(.letter(".", column: 8))
    rig.pc.answer(rig.lastKey, way: "edit", d: 2, text: "ok.")
    checkEqual(rig.host.text, "ok.", "and its marks are typed when it reads them")
    for (mark, column, code) in [(",", 7, 40), (".", 8, 37), (";", 9, 41), ("/", 9, 41), ("'", 9, 41)] {
        rig.session.shiftDown(PCKey.rightShift)
        rig.tap(.letter(mark, column: column))
        rig.session.shiftUp(PCKey.rightShift)
        checkEqual(JSONValue.int(rig.lastKey["code"]), code, "\(mark) with Shift: its column's PC key")
        checkEqual(JSONValue.int(rig.lastKey["mods"]), 1, "\(mark) with Shift: Shift goes with it")
    }
    rig.scheduler.advance(KeyboardSession.answerWait + 0.01)
    checkEqual(rig.host.text, "ok.<>:?\"", "unanswered: the marks touched, as Shift made them")
    check(rig.session.typesLiterally, "the PC stalled: letters type themselves")
}

// ---- the iPhone's decoder: a fake one on a worker run by hand

checkEqual(String(LocalRun.columnKeys), "asetgynioh", "the decoder's keys, one per column (cols.py KEYS)")
checkEqual(String("Venda sem? 3, é: çá".map { LocalRun.key(for: $0) ?? $0 }), "Teyea senH 3i eH ea",
           "compact keys as cols.py writes them: capitals and : ? shifted, digits literal")

func localEngine(_ words: [String] = [], failing: Bool = false) -> (ManualWorker, FakeDecoder, LocalEngine) {
    let worker = ManualWorker()
    let decoder = FakeDecoder(words: words)
    let engine = LocalEngine(worker: worker) {
        if failing { throw CocoaError(.fileReadCorruptFile) }
        return decoder
    }
    return (worker, decoder, engine)
}

do {
    let (worker, decoder, engine) = localEngine(["venda", "sem"])
    let rig = Rig(online: false, fullAccess: false, local: engine)
    checkEqual(rig.pc.connections.count, 0, "local: no Full Access, the PC is not dialled")
    check(rig.session.isLocal, "no PC, the weights bundled: the iPhone reads the columns")
    check(!rig.session.typesLiterally, "local: ten whole columns")
    check(rig.toasts.contains { $0.contains("Acesso Total") && $0.contains("iPhone") }, "and the person is told so")
    checkEqual(engine.state, .idle, "the keyboard showing loads nothing")
    checkEqual(worker.waiting, 0, "not even on the worker")
    rig.typeLetters("f")
    checkEqual(engine.state, .loading, "the first key to decode loads the weights")
    rig.typeLetters("dhcq")
    checkEqual(rig.host.text, "fdhcq", "each key shows the letter touched at once")
    checkEqual(worker.waiting, 2, "the load, then one decode: keys typed meanwhile wait for its answer")
    check(!rig.session.localSettled, "not decoded yet")
    worker.runAll()
    checkEqual(engine.state, .ready, "loaded")
    checkEqual(decoder.calls.map(\.keys), ["t", "teyea"], "keys typed during a decode are coalesced into the next one")
    checkEqual(rig.host.text, "venda", "the decoder's reading replaces the run")
    check(rig.session.localSettled, "settled")
    rig.typeLetters(" wdm")
    checkEqual(rig.host.text, "venda wdm", "typed at once")
    worker.runAll()
    checkEqual(decoder.calls.map(\.keys), ["t", "teyea", "teyea ", "teyea sen"], "one decode per answer, the last with every key")
    checkEqual(rig.host.text, "venda sem", "the whole line read again")
    checkEqual(rig.host.inserts.last, "sem", "only what changed is rewritten")
    check(decoder.calls.allSatisfy { $0.context.isEmpty && $0.personal.isEmpty }, "an empty field: no context, nothing personal")
    rig.tap(.delete)
    checkEqual(rig.host.text, "venda se", "delete takes the last character at once")
    worker.runAll()
    checkEqual(decoder.calls.last?.keys, "teyea se", "and the shorter run is read again")
    for _ in 0..<5 { rig.tap(.delete) }
    checkEqual(rig.host.text, "ven", "each delete takes a character at once")
    worker.runAll()
    checkEqual(decoder.calls.last?.keys, "tey", "the run is read again once, as it is now")
    checkEqual(rig.sent.count, 0, "nothing ever goes to a PC")
}

do {
    var loads = 0
    let worker = ManualWorker()
    let decoder = FakeDecoder(words: ["venda", "sem"])
    let engine = LocalEngine(worker: worker) {
        loads += 1
        return decoder
    }
    let rig = Rig(online: false, fullAccess: false, local: engine)
    rig.typeLetters("fdhcq")
    worker.runAll()
    checkEqual(rig.host.text, "venda", "decoded")
    rig.typeLetters(" ")
    engine.unload()
    checkEqual(engine.state, .idle, "a memory warning lets the weights go")
    worker.runAll()
    checkEqual(decoder.calls.last?.keys, "teyea ", "a decode asked before it still runs")
    checkEqual(loads, 1, "with the weights it had")
    rig.typeLetters("w")
    checkEqual(engine.state, .loading, "the next key loads them again")
    rig.typeLetters("dm")
    worker.runAll()
    checkEqual(loads, 2, "once")
    checkEqual(engine.state, .ready, "ready again")
    checkEqual(rig.host.text, "venda sem", "and the run is decoded as before")
    engine.unload()
    worker.runAll()
    engine.unload()
    checkEqual(worker.waiting, 0, "nothing to let go twice")
    rig.typeLetters(" ")
    rig.typeLetters("q")
    engine.unload()
    worker.runAll()
    checkEqual(loads, 4, "unloaded while loading: that load's answer is dropped, the next decode loads again")
    checkEqual(engine.state, .ready, "and ends ready")
    checkEqual(rig.host.text, "venda sem q", "no key lost")
}

do {
    let (worker, decoder, engine) = localEngine(["venda", "sem"])
    let rig = Rig(text: "olá, tudo bem? ", online: false, fullAccess: false, local: engine)
    rig.typeLetters("wdm")
    rig.tap(.enter)
    checkEqual(rig.host.text, "olá, tudo bem? wdm", "return waits for its run to be decoded")
    rig.typeLetters("fd")
    checkEqual(rig.host.text, "olá, tudo bem? wdm", "keys after a waiting return wait behind it, in order")
    check(!rig.session.localSettled, "waiting")
    worker.runAll()
    checkEqual(rig.host.text, "olá, tudo bem? sem\nre", "the run decoded, then return, then the keys after it")
    checkEqual(decoder.calls.first?.context, "olá, tudo bem? ", "the text before the run is the context")
    checkEqual(decoder.calls.last?.context, "olá, tudo bem? sem\n", "a return ends the run: what is before is context")
    check(rig.session.localSettled, "settled")

    let long = String(repeating: "a", count: 300)
    rig.host.set(long)
    rig.scheduler.advance(0.2)
    rig.session.hostChanged()
    rig.typeLetters("q")
    worker.runAll()
    checkEqual(decoder.calls.last?.context.count, KeyboardSession.contextLimit, "the context is the last 128 characters")
}

do {
    let (worker, _, engine) = localEngine()
    let rig = Rig(online: false, fullAccess: false, local: engine)
    rig.typeLetters("lk")
    rig.tap(.enter)
    rig.typeLetters("p")
    rig.scheduler.advance(KeyboardSession.answerWait + 0.01)
    checkEqual(rig.host.text, "lk\np", "a decoder too slow: return and the keys after it go as they stand")
    rig.typeLetters("l")
    worker.runAll()
    checkEqual(rig.host.text, "lk\npo", "a late answer never reaches into the next run; that one is decoded")
}

do {
    let (worker, decoder, engine) = localEngine(["venda"])
    let rig = Rig(online: false, fullAccess: false, local: engine)
    rig.session.shiftDown(PCKey.leftShift)
    rig.session.shiftUp(PCKey.leftShift)
    rig.typeLetters("fdhcq ")
    rig.tap(.symbol("!", code: 18, shift: true))
    rig.tap(.symbol("7", code: 26, shift: false))
    rig.tap(.letter("é", column: 2))
    rig.tap(.symbol(",", code: 43, shift: false))
    rig.tap(.symbol("?", code: 44, shift: true))
    checkEqual(rig.host.text, "Fdhcq !7é,?", "shown as typed")
    worker.runAll()
    checkEqual(decoder.calls.last?.keys, "Teyea !7eiH", "a capital is its column in upper case; é , ? their columns")
    checkEqual(rig.host.text, "Venda !7é,?", "the capital kept whatever the decoder says; the 123 plane's characters too")
}

// the marks under K, L and P with the iPhone's decoder: shown as touched, read as their column like a letter (no
// preference), its reading taken with the case Shift gave it
do {
    let (worker, decoder, engine) = localEngine(["oi,", "ok", "bem?"])
    let rig = Rig(online: false, fullAccess: false, local: engine)
    rig.tap(.letter("o", column: 8))
    rig.tap(.letter("i", column: 7))
    rig.tap(.letter(",", column: 7))
    checkEqual(rig.host.text, "oi,", "the comma touched shows at once")
    worker.runAll()
    checkEqual(decoder.calls.last?.keys, "oii", "the comma's place is the IK column's key, as i is")
    checkEqual(rig.host.text, "oi,", "the decoder's comma is taken")
    rig.tap(.space)
    rig.tap(.letter("o", column: 8))
    rig.tap(.letter(",", column: 7))
    checkEqual(rig.host.text, "oi, o,", "shown as touched")
    worker.runAll()
    checkEqual(decoder.calls.last?.keys, "oii oi", "the same key wherever the column is touched")
    checkEqual(rig.host.text, "oi, ok", "and the decoder reads it as a letter: the mark's place is no preference")
    rig.tap(.space)
    rig.typeLetters("bem")
    rig.session.shiftDown(PCKey.leftShift)
    rig.session.shiftUp(PCKey.leftShift)
    rig.tap(.letter("/", column: 9))
    checkEqual(rig.host.text, "oi, ok bem?", "Shift makes / a ?")
    worker.runAll()
    checkEqual(decoder.calls.last?.keys, "oii oi genH", "? is the P column with Shift")
    checkEqual(rig.host.text, "oi, ok bem?", "the question mark read back")
    rig.tap(.enter)
    rig.typeLetters("bem")
    rig.tap(.letter("'", column: 9))
    worker.runAll()
    checkEqual(decoder.calls.last?.keys, "genh", "' is the P column without Shift")
    checkEqual(rig.host.text, "oi, ok bem?\nbem/", "a reading against Shift takes Shift's case: ? without it is /")
    check(rig.session.localSettled, "settled")
}

do {
    let (worker, decoder, engine) = localEngine(["sem"])
    let rig = Rig(online: false, fullAccess: false, local: engine)
    for _ in 0..<30 {
        rig.typeLetters("wdm ")
        worker.runAll()
    }
    checkEqual(rig.host.text, String(repeating: "sem ", count: 30), "a long line, decoded")
    let longest = decoder.calls.map(\.keys.count).max() ?? 0
    check(longest <= LocalRun.window, "a decode reads at most the window's keys (read \(longest))")
    check(decoder.calls.last?.context.hasSuffix("sem sem ") == true, "older words are context")

    rig.typeLetters(String(repeating: "q", count: 140))
    checkEqual(worker.waiting, 1, "one decode at a time")
    worker.runAll()
    check(decoder.calls.last.map { $0.keys.count <= LocalRun.window } == true,
          "a run the decoder fell behind on is cut at twice the window (read \(decoder.calls.last?.keys.count ?? -1))")
    checkEqual(rig.host.text.count, 120 + 140, "no key lost")
}

do {
    let (worker, decoder, engine) = localEngine(["sem"])
    decoder.broken = true
    let rig = Rig(online: false, fullAccess: false, local: engine)
    rig.typeLetters("wdm")
    worker.runAll()
    checkEqual(rig.host.text, "wdm", "an answer of the wrong length changes nothing")
    check(rig.session.localSettled && worker.waiting == 0, "and is not asked again and again")
    checkEqual(decoder.calls.count, 2, "two decodes")
}

do {
    let (worker, _, engine) = localEngine(failing: true)
    let rig = Rig(online: false, fullAccess: false, local: engine)
    check(!rig.session.typesLiterally, "loading: whole columns")
    rig.typeLetters("ab")
    rig.tap(.enter)
    worker.runAll()
    checkEqual(engine.state, .failed, "weights that do not load")
    check(rig.session.typesLiterally, "the keyboard falls back to letters that type themselves")
    check(rig.toasts.contains { $0.contains("não carregou") }, "and says so")
    checkEqual(rig.host.text, "ab\n", "the keys typed meanwhile stay as touched, return after them")
    rig.typeLetters("c")
    checkEqual(rig.host.text, "ab\nc", "then literal")
}

do {
    let (_, _, engine) = localEngine()
    let rig = Rig(online: false, fullAccess: false, local: engine, mode: .pc)
    checkEqual(engine.state, .idle, "Anterior: the weights are not even loaded")
    check(rig.session.typesLiterally, "the keyboard as before: letters type themselves")
    check(rig.toasts.contains("Sem Acesso Total: modo literal, sem PC"), "and says so as before")
    rig.typeLetters("zk")
    checkEqual(rig.host.text, "zk", "literal")

    let (_, _, onlyPhone) = localEngine()
    let phone = Rig(online: false, local: onlyPhone, mode: .local)
    checkEqual(phone.pc.connections.count, 0, "Só no iPhone: the PC is never dialled, even with Full Access")
    check(phone.session.isLocal && !phone.session.typesLiterally, "the iPhone reads the columns")
    check(phone.toasts.contains { $0.hasPrefix("Só no iPhone") }, "and says so")

    let missing = Rig(online: false, mode: .local)
    checkEqual(missing.pc.connections.count, 1, "Só no iPhone without the weights: the keyboard as before, dialling the PC")
    check(missing.session.typesLiterally && !missing.session.isLocal, "literal until the PC answers")
}

do {
    let (worker, decoder, engine) = localEngine(["vi"])
    let rig = Rig(local: engine)
    worker.runAll()
    check(!rig.session.isLocal && !rig.session.typesLiterally, "automático: the PC answers, it reads the columns")
    checkEqual(engine.state, .idle, "and the iPhone's weights stay on disk")
    rig.typeLetters("fk")
    checkEqual(rig.host.text, "", "nothing before the PC answers")
    rig.scheduler.advance(KeyboardSession.answerWait + 0.01)
    check(rig.session.isLocal, "the PC stalled: the iPhone reads the columns")
    check(rig.toasts.contains { $0.contains("o iPhone decide") }, "and says so")
    checkEqual(rig.host.text, "fk", "the keys the PC left unanswered go to the iPhone's decoder, in order")
    worker.runAll()
    checkEqual(rig.host.text, "vi", "and are decoded")
    checkEqual(decoder.calls.last?.keys, "ti", "both keys")
    rig.pc.answer(rig.pc.keys[0], way: "edit", text: "XX")
    check(!rig.session.isLocal, "the PC heard again: it reads the columns again")
    checkEqual(rig.host.text, "vi", "its late answer is not applied")
    checkEqual(rig.sent("above").last?["before"] as? String, "vi", "it starts from the iPhone's text")

    rig.typeLetters("q")
    rig.pc.current?.drop()
    checkEqual(rig.host.text, "viq", "a key in flight when the PC drops goes to the iPhone")
    worker.runAll()
    check(rig.toasts.last == "Sem PC: o iPhone decide as palavras", "the PC gone: the iPhone decides")
}

do {
    let (worker, decoder, engine) = localEngine(["venda"])
    let rig = Rig(online: false, fullAccess: false, local: engine)
    rig.typeLetters("fdhcq")
    rig.scheduler.advance(0.2)
    rig.host.set("outro texto")
    rig.session.hostChanged()
    worker.runAll()
    checkEqual(rig.host.text, "outro texto", "the field changed under the keyboard: a late answer is not applied")
    rig.typeLetters(" fdhcq")
    rig.host.set("mudou sem aviso")
    worker.runAll()
    checkEqual(rig.host.text, "mudou sem aviso", "nor when the host has not said so yet")
    rig.typeLetters("q")
    rig.session.disappear()
    let calls = decoder.calls.count
    worker.runAll()
    checkEqual(rig.host.text, "mudou sem avisoq", "hidden: an answer is not applied")
    checkEqual(decoder.calls.count, calls + 1, "and nothing more is decoded")
}

do {
    let (worker, decoder, engine) = localEngine(["sem"])
    let profile = LocalProfile()
    let rig = Rig(text: "a viação ", online: false, fullAccess: false, local: engine, profile: profile)
    worker.runAll()
    rig.typeLetters("wdm")
    rig.select("viação")
    guard case .alternatives = rig.session.strip else { fatalError("alternatives in local mode") }
    rig.session.pick("viadão")
    worker.runAll()
    checkEqual(rig.host.text, "a viadão wdm", "a correction while a decode runs: its answer is dropped, nothing rewritten")
    checkEqual(profile.phrases, ["viadão"], "the word picked is kept for the decoder, in memory")
    rig.host.placeCursor(rig.host.text.count)
    rig.scheduler.advance(0.2)
    rig.session.hostChanged()
    rig.typeLetters(" fkqdqo")
    worker.runAll()
    checkEqual(decoder.calls.last?.personal, ["viadão"], "the decoder gets the words corrected by hand")
    checkEqual(decoder.calls.last?.context, "a viadão wdm", "and the field before the run, the correction included")
    checkEqual(rig.host.text, "a viadão wdm viadão", "a corrected word comes back for the same keys")

    rig.select("wdm")
    rig.session.retype()
    rig.typeLetters("sem")
    rig.session.endRetyping()
    checkEqual(rig.host.text, "a viadão sem viadão", "retyped exactly")
    checkEqual(profile.phrases, ["viadão", "sem"], "a retyped word is kept too")
    check(rig.session.isLocal, "and the iPhone reads the columns again")
    for word in (0..<80).map({ "w\($0)" }) { profile.learn(word) }
    checkEqual(profile.phrases.count, LocalProfile.limit, "the profile keeps only the latest corrections")
}

// ---- the real decoder (tiny/*.swift) with weights, when this PC has them (tiny/naimer.bin or NAIMER_TINY_MODEL, never
// in git): a person typing with no PC, a correction by hand, the PC and the decoder timing out, latency and memory

/// Resident memory of this process in MB, Linux only (zeros elsewhere): anonymous (what an iPhone counts against the
/// extension's limit) and file-backed (the mapped weights, clean pages the system can drop and read again).
func residentMB() -> (anon: Double, file: Double) {
    guard let status = try? String(contentsOfFile: "/proc/self/status", encoding: .utf8) else { return (0, 0) }
    func field(_ name: String) -> Double {
        guard let line = status.split(separator: "\n").first(where: { $0.hasPrefix(name + ":") }),
              let kb = Double(line.split(separator: " ").dropFirst().first ?? "") else { return 0 }
        return kb / 1024
    }
    return (field("RssAnon"), field("RssFile"))
}

/// Runs the main queue (where QueueWorker answers) until `done`, at most `seconds`.
func spin(_ seconds: TimeInterval = 20, until done: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while !done() {
        guard Date() < end else { return false }
        RunLoop.main.run(until: Date().addingTimeInterval(0.002))
    }
    return true
}

/// A person's thumb, the same every run: splitmix64 from a seed.
struct Hand {
    var seed: UInt64

    mutating func next() -> Double {
        seed &+= 0x9E37_79B9_7F4A_7C15
        var z = seed
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((z ^ (z >> 31)) >> 11) / Double(UInt64(1) << 53)
    }
}

extension Rig {
    /// Types `text` as a person does on the 390-point keyboard, accents left to the decoder: the left Shift before a
    /// capital, then a touch anywhere in the letter's column (rarely its middle, at any height of the face: the letter
    /// or mark under the thumb is what the field shows at first), space on the space bar, , and ? on the 123 plane or,
    /// `marksOnColumns`, every mark of the PC (, . ; / ' and with Shift < > : ? ") touched in its place under K, L or P.
    /// `after` runs after each touch (the decoder catching up, or not). Returns what the touches showed.
    @discardableResult
    func touch(_ text: String, hand: inout Hand, marksOnColumns: Bool = false, after: () -> Void = {}) -> String {
        let width: CGFloat = 390
        let grid = KeyboardLayout(width: width, height: KeyboardLayout.preferredHeight(width: width), stripShown: false).keysGrid
        let slotWidth = width / 10
        var shown = ""
        for character in text {
            if marksOnColumns, let (column, shifted) = NaimerColumns.markColumn(for: character) {
                let plain = shifted ? Character(NaimerColumns.unshifted(String(character))) : character
                let mark = NaimerColumns.marks.first { $0.column == column && $0.plain == plain }!
                let pair = NaimerColumns.marks(column: column, row: mark.row)
                let side = CGFloat(pair.firstIndex(of: mark) ?? 0)
                let x = slotWidth * (side + 0.1 + 0.8 * hand.next()) / CGFloat(pair.count)
                let y = grid.rowTop(mark.row) + grid.rowHeight * hand.next()
                let reading = grid.reading(column: column, at: CGPoint(x: x, y: y), slotWidth: slotWidth,
                                           whole: !session.typesLiterally)
                checkEqual(reading, String(plain), "touch: \(character) in its place")
                if shifted {
                    session.shiftDown(PCKey.leftShift)
                    session.shiftUp(PCKey.leftShift)
                }
                tap(.letter(reading, column: column))
                shown += shifted ? NaimerColumns.shifted(reading) : reading
                after()
                continue
            }
            switch character {
            case " ":
                tap(.space)
                shown.append(" ")
            case ",":
                tap(.symbol(",", code: 43, shift: false))
                shown.append(",")
            case "?":
                tap(.symbol("?", code: 44, shift: true))
                shown.append("?")
            default:
                let plain = Character(String(character).folding(options: .diacriticInsensitive, locale: nil).lowercased())
                guard let column = NaimerColumns.column(for: plain) else {
                    check(false, "touch: no column for \(character)")
                    continue
                }
                let slot = grid.slot(column)
                let x = slot.minX + slot.width * (0.1 + 0.8 * hand.next())
                let y = grid.faceTop + (grid.faceBottom - grid.faceTop) * hand.next()
                checkEqual(grid.index(atX: x), column, "touch: \(character) lands in its column")
                // under K, L and P the thumb may land on a mark: the column all the same
                let letter = grid.reading(column: column, at: CGPoint(x: x - slot.minX, y: y), slotWidth: slot.width,
                                          whole: !session.typesLiterally)
                if character.isUppercase {
                    session.shiftDown(PCKey.leftShift)
                    session.shiftUp(PCKey.leftShift)
                }
                tap(.letter(letter, column: column))
                shown += character.isUppercase ? NaimerColumns.shifted(letter) : letter
            }
            after()
        }
        return shown
    }
}

let modelPath = ProcessInfo.processInfo.environment["NAIMER_TINY_MODEL"] ?? ""
if !modelPath.isEmpty, FileManager.default.fileExists(atPath: modelPath) {
    let modelURL = URL(fileURLWithPath: modelPath)
    var loads = 0
    func realEngine(_ worker: DecodeWorker) -> LocalEngine {
        LocalEngine(worker: worker) {
            loads += 1
            return try TinyDecoder(modelURL: modelURL)
        }
    }

    // latency and memory, first (before any other decoder of this process): public sentences typed key by key, each
    // key reading the run again (the keyboard's worst case)
    let sentences = ["Oi, tudo bem com você?", "Amanhã a gente se vê na escola.", "Preciso comprar pão e leite.",
                     "Você viu o jogo ontem à noite?", "Vou chegar um pouco atrasado hoje."]
    let memoryBefore = residentMB()
    let start = Date()
    do {
        let decoder = try TinyDecoder(modelURL: modelURL)
        let loadMs = Date().timeIntervalSince(start) * 1000
        var times: [Double] = []
        var exact = 0
        for sentence in sentences {
            let keys = sentence.map { LocalRun.key(for: $0) ?? $0 }
            var output = ""
            for n in 1...keys.count {
                let t0 = Date()
                output = decoder.decode(String(keys[..<n]), context: "", personal: [])
                times.append(Date().timeIntervalSince(t0) * 1000)
                checkEqual(output.count, n, "tiny: one character per key")
            }
            if output == sentence { exact += 1 }
        }
        let memory = residentMB()
        times.sort()
        let mean = times.reduce(0, +) / Double(times.count)
        let p95 = times[min(times.count - 1, Int(Double(times.count) * 0.95))]
        print("tiny \(modelURL.lastPathComponent): " + String(
            format: "load %.0f ms, %d keys, %.1f ms/key mean, %.1f p95, %.1f max; +%.1f MB anonymous (%d MB of it "
                + "weights dequantized), +%.1f MB mapped of a %d MB file; %d/%d sentences exact",
            loadMs, times.count, mean, p95, times.last ?? 0, memory.anon - memoryBefore.anon, decoder.residentBytes >> 20,
            memory.file - memoryBefore.file, decoder.fileBytes >> 20, exact, sentences.count))
        if memory.anon > 0 {
            check(memory.anon - memoryBefore.anon < 60, "tiny: the decoder fits a keyboard extension's memory")
        }
    } catch {
        check(false, "tiny: the weights at \(modelPath) do not load: \(error)")
    }

    // a person with no PC and no network (Só no iPhone, no Full Access), on the decoder's own background queue: lines
    // of public PT-BR (written for this test) touched anywhere in their columns, each sent with return
    do {
        let engine = realEngine(QueueWorker())
        let rig = Rig(online: false, fullAccess: false, local: engine, mode: .local)
        checkEqual(engine.state, .idle, "tiny: the keyboard showing does not load the weights")
        let lines = ["você não está", "obrigado pela ajuda", "Até amanhã", "olá, você está bem?"]
        var hand = Hand(seed: 0x5EED)
        var pace = Hand(seed: 0x9ACE)
        var touched: [String] = []
        for line in lines {
            touched.append(rig.touch(line, hand: &hand) {
                // the decoder sometimes keeps up with the thumb, sometimes not
                RunLoop.main.run(until: Date().addingTimeInterval(0.004 * pace.next()))
            })
            rig.tap(.enter)
            check(spin { rig.session.localSettled }, "tiny: \(line) decoded and sent")
        }
        checkEqual(loads, 1, "tiny: the weights loaded once, with the first key")
        checkEqual(engine.state, .ready, "tiny: loaded")
        check(touched != lines, "tiny: the touches alone do not spell the lines (\(touched))")
        checkEqual(rig.host.text, lines.joined(separator: "\n") + "\n", "tiny: each line read back in PT-BR, accents included")
        checkEqual(rig.sent.count, 0, "tiny: nothing went to a PC")
    }

    // the same with the PC's marks touched in their places under K, L and P, not on the 123 plane: the decoder's
    // punctuation (, . ' / and with Shift ? : ") comes back in the field
    do {
        let rig = Rig(online: false, fullAccess: false, local: realEngine(QueueWorker()), mode: .local)
        let lines = ["olá, você está bem?", "Vou chegar amanhã.", "a caixa d'água", "Atenção: amanhã tem aula.",
                     "Ele disse \"oi\" e saiu.", "e/ou"]
        var hand = Hand(seed: 0x51A5)
        for line in lines {
            rig.touch(line, hand: &hand, marksOnColumns: true)
            rig.tap(.enter)
            check(spin { rig.session.localSettled }, "tiny: \(line) decoded and sent")
        }
        checkEqual(rig.host.text, lines.joined(separator: "\n") + "\n", "tiny: punctuation touched on the columns read back")
    }

    // a correction by hand: an alternative picked for a word the decoder read otherwise comes back for the same keys
    do {
        let worker = ManualWorker()
        let profile = LocalProfile()
        let rig = Rig(online: false, fullAccess: false, local: realEngine(worker), profile: profile)
        var hand = Hand(seed: 0xC0FFEE)
        rig.touch("a viacao", hand: &hand)
        worker.runAll()
        let first = rig.host.text
        check(first.hasPrefix("a ") && first.count == 8, "tiny: one character per key (\(first))")
        let read = String(first.dropFirst(2))
        check(read != "viadão", "tiny: by itself the decoder does not read viadão")
        rig.select(read)
        guard case let .alternatives(_, candidates) = rig.session.strip else { fatalError("tiny: no alternatives for \(read)") }
        check(candidates.contains("viadão"), "tiny: viadão among the alternatives to \(read) (\(candidates))")
        rig.session.pick("viadão")
        checkEqual(rig.host.text, "a viadão", "tiny: the alternative replaces the word")
        checkEqual(profile.phrases, ["viadão"], "tiny: and is kept for the decoder")
        rig.host.placeCursor(rig.host.text.count)
        rig.scheduler.advance(0.2)
        rig.session.hostChanged()
        rig.tap(.enter)
        rig.touch("a viacao", hand: &hand)
        worker.runAll()
        checkEqual(rig.host.text, "a viadão\na viadão", "tiny: the same keys now read as the word picked")
    }

    // Automático, the PC stalls: after the wait, the keys it never answered are read on the iPhone
    do {
        let worker = ManualWorker()
        let engine = realEngine(worker)
        let rig = Rig(local: engine)
        var hand = Hand(seed: 0xBEEF)
        rig.touch("nao sei", hand: &hand)
        checkEqual(rig.host.text, "", "tiny: the PC up, nothing typed before it answers")
        checkEqual(engine.state, .idle, "tiny: and the weights stay on disk")
        rig.scheduler.advance(KeyboardSession.answerWait + 0.01)
        check(rig.session.isLocal, "tiny: the PC stalled: the iPhone reads the columns")
        checkEqual(engine.state, .loading, "tiny: the weights load now")
        worker.runAll()
        checkEqual(rig.host.text, "não sei", "tiny: the keys the PC left read in PT-BR on the iPhone")
        rig.pc.answer(rig.pc.keys[0], way: "edit", text: "XX")
        checkEqual(rig.host.text, "não sei", "tiny: the PC's late answer changes nothing")
    }

    // a decoder too slow for return: after the wait, return goes with the letters as touched, and the line after it is
    // read on its own
    do {
        let worker = ManualWorker()
        let rig = Rig(online: false, fullAccess: false, local: realEngine(worker))
        var hand = Hand(seed: 0xD00D)
        let touched = rig.touch("voce", hand: &hand)
        rig.tap(.enter)
        rig.touch("ja", hand: &hand)
        checkEqual(rig.host.text, touched, "tiny: return and the keys after it wait for the decoder")
        rig.scheduler.advance(KeyboardSession.answerWait + 0.01)
        check(rig.host.text.hasPrefix(touched + "\n"), "tiny: the wait over, return goes after the letters as touched")
        worker.runAll()
        checkEqual(rig.host.text, touched + "\njá", "tiny: the late answer stays out of the line sent; the next one is read")
        check(rig.session.localSettled, "tiny: settled")
    }
} else {
    print("tiny: no weights at \(modelPath.isEmpty ? "(unset)" : modelPath): the real decoder is not typed with")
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
print("OK: columns, selection, real index, geometry and hit areas, presses, link, typing session, local decoder, "
      + "protocol with naimer_linux.py")
