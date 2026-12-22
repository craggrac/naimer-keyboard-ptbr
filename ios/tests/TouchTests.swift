// Tests of the horizontal place of a touch (TouchModel, KeyGrid.offset, TypedKey.letter's `touch`): from the key's view
// to the typo corrector, and what it is worth on a simulated thumb. The thumb is a model, not a person: each touch falls
// around the middle of the column aimed at with a normal error, and is the key of whatever column it falls in. The height
// is drawn at random and never told apart.
import Foundation

/// A simulated thumb: touches `spread` columns (standard deviation) from the middle of the column aimed at.
struct Thumb {
    let spread: Double
    private var hand: Hand

    init(spread: Double, seed: UInt64) {
        self.spread = spread
        hand = Hand(seed: seed)
    }

    private mutating func normal() -> Double {
        (-2 * log(1 - hand.next())).squareRoot() * cos(2 * .pi * hand.next())
    }

    /// Aims at each column of `meant`: the columns touched and where across them. The outer columns reach the edges of
    /// the screen.
    mutating func type(_ meant: [UInt8]) -> (keys: [UInt8], touches: [Double?]) {
        var keys: [UInt8] = [], touches: [Double?] = []
        for key in meant {
            let at = min(9.999, max(0, Double(key - 48) + 0.5 + spread * normal()))
            keys.append(48 + UInt8(at))
            touches.append(at - at.rounded(.down) - 0.5)
        }
        return (keys, touches)
    }

    /// Where the keys `typed` were touched, given those meant: the one of a slip to the column beside as a touch aimed at
    /// the other that fell in it, any other as one aimed at its own column.
    mutating func touches(for typed: [UInt8], meant: [UInt8]) -> [Double?] {
        let wrong = typed.count == meant.count ? typed.indices.filter { typed[$0] != meant[$0] } : []
        return typed.indices.map { i in
            let aimed = wrong == [i] ? Double(meant[i]) - Double(typed[i]) : 0
            while true {
                let at = aimed + spread * normal()
                if abs(at) <= 0.5 { return at }
            }
        }
    }
}

/// A word trigram that has seen only these words, each this often after anything.
private final class SeenWords: WordContext {
    private let words: [String: Double]
    init(_ words: [String: Double]) { self.words = words }
    func following(_ line: String) -> (String) -> Double? { { self.words[$0] } }
}

func testTouches(corrector: TypoCorrector) {
    testTouchModel()
    testWhatTheTouchesSay(corrector)
    testTouchesInTheRun()
    testTouchesInTheSession()
    testSuggestionsByTouch(corrector)
}

private func testTouchModel() {
    checkEqual(TouchModel.beside(offset: 0.5, side: 1), 0, "touch: at the edge either column may be meant")
    checkEqual(TouchModel.beside(offset: -0.5, side: -1), 0, "touch: at the left one too")
    check(TouchModel.beside(offset: 0, side: 1) < -8, "touch: in the middle the one beside hardly is")
    check(TouchModel.beside(offset: 0.5, side: -1) < -8, "touch: nor the one across")
    var last = -Double.infinity
    for step in -50...50 {
        let offset = Double(step) / 100
        let log = TouchModel.beside(offset: offset, side: 1)
        check(log >= last && log <= 0, "touch: nearer the edge, likelier (\(offset))")
        checkEqual(log, TouchModel.beside(offset: -offset, side: -1), "touch: the same on both sides (\(offset))")
        last = log
    }
    checkEqual(TouchModel.beside(offset: 0.7, side: 1), 0, "touch: past the edge as at it")

    // the view's own arithmetic: any point of a slot, at every width, and never the height
    for width in [320, 375, 390, 428, 667] as [CGFloat] {
        let grid = KeyboardLayout(width: width, height: KeyboardLayout.preferredHeight(width: width), stripShown: false,
                                  digits: true).keysGrid
        for column in 0..<10 {
            let slot = grid.slot(column)
            for part in [0, 0.1, 0.5, 0.9, 1] as [CGFloat] {
                let offset = KeyGrid.offset(atX: slot.width * part, slotWidth: slot.width) ?? .nan
                check(abs(offset - Double(part) + 0.5) < 1e-9, "touch: \(part) across column \(column) at \(width) points (\(offset))")
            }
        }
    }
    checkEqual(KeyGrid.offset(atX: -3, slotWidth: 39), -0.5, "touch: past the left edge")
    checkEqual(KeyGrid.offset(atX: 50, slotWidth: 39), 0.5, "touch: past the right one")
    checkEqual(KeyGrid.offset(atX: 3, slotWidth: 0), nil, "touch: no keys yet, no place")
}

private func testWhatTheTouchesSay(_ corrector: TypoCorrector) {
    func corrected(_ typed: [UInt8], _ touches: [Double?], _ context: WordContext? = nil) -> String? {
        corrector.correction(for: typed, touches: touches, after: "", context: context, reread: true)?.word
    }
    let list = (try? String(contentsOf: repoRoot.appendingPathComponent("decoder/lang/pt/words-casual.tsv"), encoding: .utf8)) ?? ""
    let common = list.split(separator: "\n").dropFirst(3).prefix(3000).map { String($0.split(separator: "\t")[0]) }
        .filter { NaimerColumns.signature(for: $0)?.count == $0.count && !$0.contains("-") }
    check(common.count > 2500, "touch: the words")

    // touches not known: every answer as without them
    var hand = Hand(seed: 0x70C4), answered = 0
    for n in 0..<4000 {
        let meant = columns(common[hand.below(common.count)])
        guard let typed = hand.slip(TypoCorrector.Slip.allCases[n % 4], in: meant) else { continue }
        for reread in [true, false] {
            let without = corrector.correction(for: typed, after: "", context: nil, reread: reread)
            let unknown = corrector.correction(for: typed, touches: Array(repeating: nil, count: typed.count), after: "",
                                               context: nil, reread: reread)
            answered += without == nil ? 0 : 1
            checkEqual(unknown?.word, without?.word, "touch: not known, \(meant) typed \(typed)")
            checkEqual(unknown?.score, without?.score, "touch: not known, the same score")
        }
    }
    check(answered > 1000, "touch: such slips corrected (\(answered))")

    // in the middle of their columns, common words stay, even where the words before are all for another
    for word in common {
        let typed = columns(word)
        for place in [0, 0.2, -0.2] {
            checkEqual(corrected(typed, Array(repeating: place, count: typed.count)), nil, "touch: \(word) touched at \(place)")
        }
    }
    let seen = SeenWords(["você": 1e-2, "doce": 1e-7])
    let doce = columns("doce"), voce = columns("você")
    checkEqual(zip(doce, voce).filter { $0 != $1 }.count, 1, "touch: doce and você are one key apart")
    checkEqual(corrected(doce, [0, 0, 0, 0], seen), nil, "touch: doce touched in the middle, whatever is likelier")
    checkEqual(corrected(doce, [0.45, 0, 0, 0], seen), "você", "touch: its first key at the edge of the column of v")
    checkEqual(corrected(doce, [-0.45, 0, 0, 0], seen), nil, "touch: at its other edge")
    checkEqual(corrected(doce, [0, 0.45, 0, 0], seen), nil, "touch: another key at its edge")
    checkEqual(corrected(doce, [0.45, 0, 0, 0], SeenWords(["você": 1e-4, "doce": 1e-4])), nil,
               "touch: the edge alone, no word likelier, changes nothing")
    checkEqual(corrected(doce, [], seen), nil, "touch: nor does the likelier word with no touch known")
    checkEqual(corrected(doce, [0.45, 0, 0, 0]), "você", "touch: by how often each is written, with no trigram")

    // two keys of a word past their edges, which no single slip explains
    let meant = columns("trabalho")
    var typed = meant
    typed[1] += 1
    typed[5] -= 1
    var touches = [Double?](repeating: 0, count: meant.count)
    checkEqual(corrected(typed, touches), nil, "touch: two keys beside, touched in the middle")
    touches[1] = -0.45
    touches[5] = 0.45
    checkEqual(corrected(typed, touches), "trabalho", "touch: two keys beside, both at the edge")
    // a slip that is not one of place is corrected as ever
    checkEqual(corrected(columns("obirgado"), Array(repeating: 0, count: 8)), "obrigado", "touch: two keys swapped, touched right")
    checkEqual(corrected(columns("obrugado"), Array(repeating: 0, count: 8)), "obrigado",
               "touch: the column beside touched in its middle, where nobody writes what was typed")
}

/// The run keeps one place for each key through everything done to it.
private func testTouchesInTheRun() {
    var hand = Hand(seed: 0x2E9)
    for round in 0..<200 {
        var run = LocalRun(epoch: 0, serial: round)
        for step in 0..<300 {
            switch hand.below(20) {
            case 0...13:
                let key = LocalRun.columnKeys[hand.below(10)]
                run.append(key, shown: key, pinned: false, touch: hand.next() - 0.5)
            case 14, 15: run.append(" ", shown: " ", pinned: false)
            case 16: run.removeLast()
            case 17: run.show(run.shown, decoded: run.keys.count)
            case 18: run.trim()
            default:
                guard let end = run.keys.lastIndex(of: " "), let word = run.keys[..<end].lastIndex(of: " "), end - word > 3 else { continue }
                let range = (word + 1)..<end
                let before = run
                let typed = run.keys[range].map { UInt8(48 + LocalRun.column(of: $0)!) }
                run.correct(range, typed: typed, closer: end, to: typed + [48], shown: Array(repeating: "x", count: typed.count + 1))
                check(run.touches[range.lowerBound...end].dropLast().allSatisfy { $0 == nil }, "touch, run: none for keys nobody typed")
                if end == before.keys.count - 1 {
                    run.undoCorrection()
                    checkEqual(run.touches, before.touches, "touch, run: undone, the keys' own places back")
                    checkEqual(run.keys, before.keys, "touch, run: and the keys")
                }
            }
            checkEqual(run.touches.count, run.keys.count, "touch, run, round \(round), step \(step): one for each key")
            check(zip(run.keys, run.touches).allSatisfy { $0 != " " || $1 == nil }, "touch, run, round \(round), step \(step): each at its key")
        }
    }
}

private func testTouchesInTheSession() {
    let doce = columns("doce"), edge: [Double?] = [0.45, 0, 0, 0]
    func phone() -> (ManualWorker, FakeDecoder, Rig) {
        let worker = ManualWorker()
        let decoder = FakeDecoder(words: ["doce", "você"])
        let engine = LocalEngine(worker: worker, loadContext: { SeenWords(["você": 1e-2, "doce": 1e-7]) }, load: { decoder })
        return (worker, decoder, Rig(online: false, fullAccess: false, local: engine))
    }
    var hand = Hand(seed: 0xED6E)

    // on the iPhone: the key at the edge, the word likelier there; backspace takes it back for good
    do {
        let (worker, decoder, rig) = phone()
        rig.touch(doce, at: edge, hand: &hand)
        worker.runAll()
        checkEqual(rig.host.text, "doce", "touch, iPhone: nothing before the word is closed")
        rig.tap(.space)
        worker.runAll()
        checkEqual(rig.host.text, "você ", "touch, iPhone: the column over the edge")
        checkEqual(decoder.calls.last?.keys, FakeDecoder.keys(of: "você")! + " ", "touch, iPhone: the decoder reads the keys meant")
        rig.tap(.delete)
        worker.runAll()
        checkEqual(rig.host.text, "doce ", "touch, iPhone: backspace puts it back")
        rig.tap(.delete)
        rig.tap(.space)
        worker.runAll()
        checkEqual(rig.host.text, "doce ", "touch, iPhone: and it stays")
        rig.touch(doce, at: edge, hand: &hand)
        rig.tap(.space)
        worker.runAll()
        checkEqual(rig.host.text, "doce doce ", "touch, iPhone: those keys left alone from then on")
    }
    // touched right, not known, or a word chosen by hand: as typed; whatever row is touched, the same
    for (touches, want) in [([0, 0, 0, 0], "doce "), ([], "doce "), (edge, "você ")] as [([Double?], String)] {
        var read: Set<String> = []
        for row in 0..<3 {
            let (worker, _, rig) = phone()
            for (i, key) in doce.enumerated() {
                let letters = NaimerColumns.columnLetters[Int(key) - 48]
                rig.tap(.letter(letters[min(row, letters.count - 1)], column: Int(key) - 48, touch: touches.isEmpty ? nil : touches[i]))
            }
            rig.tap(.space)
            worker.runAll()
            read.insert(rig.host.text)
        }
        checkEqual(read, [want], "touch, iPhone: at \(touches), at any height")
    }
    do {
        let worker = ManualWorker()
        let profile = LocalProfile()
        profile.learn("doce")
        let engine = LocalEngine(worker: worker, loadContext: { SeenWords(["você": 1e-2, "doce": 1e-7]) },
                                 load: { FakeDecoder(words: ["doce", "você"]) })
        let rig = Rig(online: false, fullAccess: false, local: engine, profile: profile)
        rig.touch(doce, at: edge, hand: &hand)
        rig.tap(.space)
        worker.runAll()
        checkEqual(rig.host.text, "doce ", "touch, iPhone: a word chosen by hand stays")
        // the normal keyboard: exactly the letters
        rig.session.enterExact()
        rig.touch(doce, at: edge, hand: &hand)
        rig.typeExact(" doce ")
        check(rig.host.text.hasSuffix(" doce "), "touch: ABC as typed (\(rig.host.text))")
    }
    // a mark typed exactly closes the word and stays; none is ever added
    do {
        let (worker, _, rig) = phone()
        rig.touch(doce, at: edge, hand: &hand)
        rig.tap(.symbol("!", code: 18, shift: true))
        rig.touch(doce, at: [0, 0, 0, 0], hand: &hand)
        rig.tap(.symbol("€", code: nil, shift: false))
        worker.runAll()
        // the fake decoder reads no word with a mark in it: only the columns are told
        checkEqual(rig.host.text.map { NaimerColumns.column(for: $0).map { String($0) } ?? String($0) }.joined(), "3822!2822€",
                   "touch, iPhone: the word before the ! corrected, the marks as touched, no other")
    }
    // the PC: told nothing more than without them, its word not judged by them
    do {
        var sent: [String] = [], texts: [String] = []
        for touches in [[], edge] {
            let rig = Rig()
            rig.touch(doce, at: touches, hand: &hand)
            for (count, key) in rig.pc.keys.enumerated() {
                rig.pc.answer(key, way: "edit", d: count, text: String("doce".prefix(count + 1)))
            }
            rig.tap(.space)
            rig.pc.answer(rig.lastKey, way: "pass")
            texts.append(rig.host.text)
            sent.append(rig.sent.map { message in
                message.filter { $0.key != "id" && $0.key != "time" }.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: ",")
            }.joined(separator: ";"))
        }
        checkEqual(sent[1], sent[0], "touch, PC: the same messages")
        checkEqual(texts, ["doce ", "doce "], "touch, PC: the same field")
    }
    // a PC that stalls: the keys it never answered reach the iPhone's decoder with where they were touched
    do {
        let worker = ManualWorker()
        let engine = LocalEngine(worker: worker, loadContext: { SeenWords(["você": 1e-2, "doce": 1e-7]) },
                                 load: { FakeDecoder(words: ["doce", "você"]) })
        let rig = Rig(local: engine)
        rig.touch(doce, at: edge, hand: &hand)
        rig.tap(.space)
        rig.scheduler.advance(KeyboardSession.answerWait + 0.01)
        worker.runAll()
        checkEqual(rig.host.text, "você ", "touch: kept for the iPhone when the PC never answers")
    }
}

/// The options shown while a word is typed: the column beside is offered, and put before or after the others, by where the
/// keys were touched, with the PC too.
private func testSuggestionsByTouch(_ corrector: TypoCorrector) {
    let doce = columns("doce"), edge: [Double?] = [0.45, 0, 0, 0], middle: [Double?] = [0, 0, 0, 0]
    let seen = SeenWords(["você": 1e-3, "doce": 1e-3, "doze": 1e-4])
    func options(_ typed: String, _ touches: [Double?], _ context: WordContext? = nil) -> [String] {
        corrector.suggestions(for: typed, typed: columns(typed), touches: touches, after: "", context: context)
    }
    // not known: as before there were any
    var hand = Hand(seed: 0x5E6)
    for _ in 0..<1500 {
        let word = String((0..<(1 + hand.below(9))).map { _ in Array("qwertyuiop")[hand.below(10)] })
        checkEqual(options(word, Array(repeating: nil, count: word.count)), options(word, []), "touch, options: not known, \(word)")
        // known: the reading first, none twice, three at most
        let shown = options(word, (0..<word.count).map { _ in hand.next() - 0.5 })
        check(shown.first == word && shown.count <= 3 && Set(shown).count == shown.count, "touch, options: \(word): \(shown)")
    }
    checkEqual(options("doce", edge, seen).prefix(2), ["doce", "você"], "touch, options: the column over the edge first")
    check(options("doce", middle, seen).firstIndex(of: "você") != 1, "touch, options: touched in the middle, not first (\(options("doce", middle, seen)))")
    check(options("doce", [-0.45, 0, 0, 0], seen).firstIndex(of: "você") != 1, "touch, options: nor at the other edge")
    // two keys: only a touch near an edge offers the column beside
    let eu: [Double?] = [0, 0.45]
    func others(_ shown: [String]) -> Set<[UInt8]> { Set(shown.map { columns($0) }) }
    checkEqual(others(options("eu", [])), [columns("eu")], "touch, options: two keys, not known: the same keys alone")
    checkEqual(others(options("eu", [0, 0])), [columns("eu")], "touch, options: two keys touched in the middle")
    checkEqual(others(options("eu", eu)), [columns("eu"), columns("ei")], "touch, options: the second at the edge (\(options("eu", eu)))")
    // two keys past their edges
    var typed = columns("trabalho")
    typed[1] += 1
    typed[5] -= 1
    let reading = typed.map { NaimerColumns.columnLetters[Int($0) - 48][0] }.joined()
    check(!options(reading, []).contains("trabalho"), "touch, options: two slips, not known")
    check(options(reading, [0, -0.45, 0, 0, 0, 0.45, 0, 0]).contains("trabalho"), "touch, options: two, both at the edge")

    // in the session: on the iPhone and with the PC, which is told nothing of it; the key typed again elsewhere counts
    for online in [false, true] {
        let worker = ManualWorker()
        let engine = LocalEngine(worker: worker, loadContext: { seen }, load: { FakeDecoder(words: ["doce", "você"]) })
        let rig = Rig(online: online, fullAccess: online, local: engine)
        let name = online ? "PC" : "iPhone"
        func type(_ keys: [UInt8], _ touches: [Double?], from start: Int) {
            for (i, key) in keys.enumerated() {
                rig.touch([key], at: [touches[i]], hand: &hand)
                if online { rig.pc.answer(rig.lastKey, way: "edit", d: start + i, text: String("doce".prefix(start + i + 1))) }
            }
            worker.runAll()
        }
        type(doce, middle, from: 0)
        let plain = rig.session.suggestions
        check(plain.firstIndex(of: "você") != 1, "touch, options, \(name): touched in the middle (\(plain))")
        for count in stride(from: 3, through: 0, by: -1) {
            rig.tap(.delete)
            if online { rig.pc.answer(rig.lastKey, way: "edit", d: count + 1, text: String("doce".prefix(count))) }
        }
        type(doce, edge, from: 0)
        checkEqual(rig.host.text, "doce", "touch, options, \(name): typed again")
        checkEqual(rig.session.suggestions.prefix(2), ["doce", "você"], "touch, options, \(name): the first key at its edge")
        rig.session.holdSuggestion(1)
        rig.session.takeSuggestion()
        worker.runAll()
        checkEqual(rig.host.text, "você ", "touch, options, \(name): chosen")
        checkEqual(rig.pc.keys.contains { $0["touch"] != nil }, false, "touch, options: the PC is not told")
    }
    // the last key deleted and touched again before the decoder reads: its new place
    do {
        let worker = ManualWorker()
        let engine = LocalEngine(worker: worker, loadContext: { seen }, load: { FakeDecoder(words: ["doce", "doze"]) })
        let rig = Rig(online: false, fullAccess: false, local: engine)
        rig.touch(doce, at: middle, hand: &hand)
        worker.runAll()
        let plain = rig.session.suggestions
        for _ in doce { rig.tap(.delete) }
        rig.touch(doce, at: edge, hand: &hand)
        worker.runAll()
        check(rig.session.suggestions != plain, "touch, options: the same word, touched elsewhere (\(plain))")
    }
}

/// The real decoder and a simulated thumb, its error from small to large: the same touches read with where they fell and
/// without (as before), on the public tweets of testTyposWithTheModel or, one sentence a line, the file NAIMER_TOUCH_TEXT.
func testTouchesWithTheModel(engine: (DecodeWorker) -> LocalEngine) {
    let environment = ProcessInfo.processInfo.environment
    let path = environment["NAIMER_TOUCH_TEXT"] ?? repoRoot.appendingPathComponent("tools/ptbr/tweets-test.txt").path
    let spreads = (environment["NAIMER_TOUCH_SPREADS"] ?? "0.25").split(separator: ",").compactMap { Double($0) }
    let file: String = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
    let lines = file.split(separator: "\n").filter { !$0.hasPrefix("#") }
    let sentences: [[String]] = lines.map { (line: Substring) -> [String] in
        let words: [String] = line.split(separator: " ").map { (token: Substring) -> String in
            token.lowercased().filter(\.isLetter)
        }
        return words.filter { NaimerColumns.signature(for: $0)?.count == $0.count }
    }
    let count = environment["NAIMER_TOUCH_LINES"].flatMap { Int($0) } ?? 60
    let chosen = sentences.filter { $0.count >= 4 }.prefix(count)
    check(!chosen.isEmpty, "tiny touches: the text")

    struct Result {
        var words = 0, right = 0, keys = 0, missed = 0, slipped = 0, fixed = 0, harmed = 0
    }
    func type(_ spread: Double, told: Bool) -> Result {
        var result = Result()
        var thumb = Thumb(spread: spread, seed: 0x7078), hand = Hand(seed: 0x4E16)
        let worker = ManualWorker()
        let shared = engine(worker)
        for words in chosen {
            let rig = Rig(online: false, fullAccess: false, local: shared, mode: .local)
            var typed: [[UInt8]] = []
            for (index, word) in words.enumerated() {
                let (keys, touches) = thumb.type(columns(word))
                typed.append(keys)
                result.keys += keys.count
                result.missed += zip(keys, columns(word)).filter { $0 != $1 }.count
                rig.touch(keys, at: told ? touches : [], hand: &hand)
                rig.tap(index + 1 == words.count ? .enter : .space)
                worker.runAll()
            }
            let read = rig.host.text.split(whereSeparator: \.isWhitespace).map(String.init)
            checkEqual(read.count, words.count, "tiny touches: no word glued or cut (\(rig.host.text))")
            guard read.count == words.count else { continue }
            for (index, word) in words.enumerated() {
                result.words += 1
                if read[index] == word { result.right += 1 }
                if typed[index] != columns(word) {
                    result.slipped += 1
                    if read[index] == word { result.fixed += 1 }
                } else if columns(read[index]) != columns(word) {
                    result.harmed += 1
                }
            }
        }
        return result
    }
    func percent(_ a: Int, _ b: Int) -> Double { 100 * Double(a) / Double(max(1, b)) }
    for spread in spreads {
        let without = type(spread, told: false), with = type(spread, told: true)
        checkEqual([with.words, with.slipped], [without.words, without.slipped], "tiny touches: the same keys")
        print("tiny touches, SIMULATED, error of \(spread) columns: " + String(
            format: "%d words, %.1f%% of the keys beside; without → with the place: words read right %.1f%% → %.1f%%; words with "
                + "a key beside %d → %d of %d read right; words typed right given other keys %d → %d", with.words,
            percent(with.missed, with.keys), percent(without.right, without.words), percent(with.right, with.words),
            without.fixed, with.fixed, with.slipped, without.harmed, with.harmed))
        check(with.right >= without.right + with.slipped / 5, "tiny touches: \(spread): a fifth of them more read right")
        check(with.harmed <= without.harmed + with.words / 200, "tiny touches: \(spread): words typed right stay")
    }
}
