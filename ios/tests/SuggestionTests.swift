// Tests of the options shown while a word is typed (Suggestions.swift) and of the session taking one: with the PC (a fake
// one), on the iPhone (a fake decoder by hand, then the real one when its weights are there). What matters: the touch
// is for what showed as it began, only the word being typed changes, and nothing read later changes it.
import Foundation

private func columns(_ word: String) -> [UInt8] { Array((NaimerColumns.signature(for: word) ?? "").utf8) }

private let comma = TypedKey.symbol(",", code: 43, shift: false)

private extension Rig {
    /// Touches option `index` and lifts.
    func choose(_ index: Int) {
        session.holdSuggestion(index)
        session.takeSuggestion()
    }

    /// Touches the option `word`, if it is there.
    @discardableResult
    func choose(_ word: String) -> Bool {
        guard let index = session.suggestions.firstIndex(of: word) else { return false }
        choose(index)
        return true
    }

    /// The PC answers every key waiting, in order: a letter as itself, any other key let through.
    func answerWaiting(from first: Int) {
        var next = first
        while next < pc.keys.count {
            let key = pc.keys[next]
            next += 1
            if let column = NaimerColumns.pcCodes.firstIndex(of: UInt16(JSONValue.int(key["code"]) ?? -1)) {
                pc.answer(key, way: "edit", text: NaimerColumns.columnLetters[column][0])
            } else {
                pc.answer(key, way: "pass")
            }
        }
    }
}

private func phone(_ words: [String], text: String = "", profile: LocalProfile = LocalProfile()) -> (ManualWorker, FakeDecoder, Rig) {
    let (worker, decoder, engine) = localEngine(words)
    return (worker, decoder, Rig(text: text, online: false, fullAccess: false, local: engine, profile: profile))
}

func testSuggestions(corrector: TypoCorrector) {
    testWhatIsSuggested(corrector)
    testSuggestionsOnTheIPhone()
    testSuggestionsWithThePC()
    testNoSuggestions()
    testATouchIsForWhatItBeganOn()
    testSuggestionsAtRandom()
}

private func testWhatIsSuggested(_ corrector: TypoCorrector) {
    func suggested(_ reading: String, after line: String = "", chosen: String? = nil) -> [String] {
        corrector.suggestions(for: reading, typed: columns(reading), after: line, context: nil, chosen: chosen)
    }
    checkEqual(suggested("fé").prefix(2), ["fé", "vc"], "suggestions: the reading, then the commonest with its keys")
    checkEqual(suggested("Fé").prefix(2), ["Fé", "Vc"], "suggestions: in the word's case")
    checkEqual(suggested("obrugado").prefix(2), ["obrugado", "obrigado"], "suggestions: a slip of the thumb")
    checkEqual(suggested("fé", chosen: "Craggrac").prefix(2), ["fé", "craggrac"], "suggestions: the one chosen before goes first")
    checkEqual(suggested("wdfghwdfgh"), ["wdfghwdfgh"], "suggestions: nothing people write: the reading alone")
    // whatever is typed: the reading first, no option twice, no more than three, and none of them a word nobody writes
    var hand = Hand(seed: 0x5066)
    for _ in 0..<2000 {
        let typed = (0..<(1 + hand.below(12))).map { _ in 48 + UInt8(hand.below(10)) }
        let reading = typed.map { NaimerColumns.columnLetters[Int($0) - 48][0] }.joined()
        let words = suggested(reading)
        check(words.first == reading && words.count <= 3 && Set(words).count == words.count, "suggestions: for \(reading): \(words)")
        for word in words.dropFirst() {
            check(corrector.index.entries(columns(word)).contains { $0.word == word && $0.count > 0 }, "suggestions: \(word) is written")
        }
    }
    checkEqual(TypoCorrector.steady(["c", "a", "b"], over: ["a", "b", "c"]), ["c", "b", "a"], "suggestions: the one still there stays put")
    checkEqual(TypoCorrector.steady(["c", "b", "a"], over: ["a", "b", "c"]), ["c", "b", "a"], "suggestions: already there")
    checkEqual(TypoCorrector.steady(["c", "a"], over: ["a", "c"]), ["c", "a"], "suggestions: fewer than three")
}

private func testSuggestionsOnTheIPhone() {
    // shown once read, kept while the next key is read, gone with the word; taken: only the word, a space, for good
    let profile = LocalProfile()
    let (worker, decoder, rig) = phone(["fé", "venda", "sem", "vi"], text: "oi ", profile: profile)
    var shown: [[String]] = []
    rig.session.onSuggestions = { shown.append($0) }
    checkEqual(rig.session.suggestions, [], "suggestions, iPhone: no word, no option: the digits")
    rig.typeLetters("venda ")
    checkEqual(shown, [], "suggestions, iPhone: nothing before the keys are read")
    worker.runAll()
    rig.typeLetters("r")
    worker.runAll()
    let first = rig.session.suggestions
    check(!first.isEmpty, "suggestions, iPhone: from the first letter")
    rig.typeLetters("e")
    checkEqual(rig.session.suggestions, first, "suggestions, iPhone: a key not read yet: what showed stays")
    worker.runAll()
    checkEqual(rig.host.text, "oi venda fé", "suggestions, iPhone: read")
    checkEqual(rig.session.suggestions.prefix(2), ["fé", "vc"], "suggestions, iPhone: the reading first")
    checkEqual(shown.count, 2, "suggestions, iPhone: told once for each reading, never emptied between (\(shown))")
    check(rig.choose("vc"), "suggestions, iPhone: vc offered")
    checkEqual(rig.host.text, "oi venda vc ", "suggestions, iPhone: the word, and a space")
    checkEqual(rig.session.suggestions, [], "suggestions, iPhone: the digits again")
    check(rig.session.tookSuggestion, "suggestions, iPhone: a second tap is not for the digit there")
    rig.scheduler.advance(KeyboardSession.secondTap + 0.01)
    check(!rig.session.tookSuggestion, "suggestions, iPhone: not for long")
    checkEqual(profile.phrases, ["vc"], "suggestions, iPhone: chosen by hand")
    rig.typeLetters("wem ")
    worker.runAll()
    checkEqual(rig.host.text, "oi venda vc sem ", "suggestions, iPhone: what is read next leaves it")
    checkEqual(decoder.calls.last?.context, "oi venda vc ", "suggestions, iPhone: it is the text before")
    // backspace after it: the space, then the letters
    rig.typeLetters("re")
    worker.runAll()
    rig.choose(0)
    let field = rig.host.text
    rig.tap(.delete)
    checkEqual(rig.host.text, String(field.dropLast()), "suggestions, iPhone: backspace deletes the space")
    rig.tap(.delete)
    worker.runAll()
    checkEqual(rig.host.text, String(field.dropLast(2)), "suggestions, iPhone: then a letter")

    // a mark, a digit or return after it: exactly as touched, none added, no space taken
    for (key, text) in [(comma, ","), (.symbol("1", code: 18, shift: false), "1"), (.enter, "\n"), (.space, " ")] {
        let (worker, _, rig) = phone(["fé"])
        rig.typeLetters("re")
        worker.runAll()
        rig.choose("vc")
        rig.tap(key)
        worker.runAll()
        checkEqual(rig.host.text, "vc " + text, "suggestions, iPhone: \(text) after one, exactly")
    }

    // the words before still being read as it is touched: read first, then it, then the keys behind it
    do {
        let (worker, _, rig) = phone(["venda", "sem", "vi"])
        rig.typeLetters("we")
        worker.runAll()
        rig.typeLetters("m")
        rig.choose(0)
        let taken = rig.session.suggestions
        checkEqual(taken, [], "suggestions, iPhone: waiting: none")
        rig.typeLetters("fdhcq")
        worker.runAll()
        checkEqual(rig.host.text.suffix(6), " venda", "suggestions, iPhone: the keys behind it after it (\(rig.host.text))")
        checkEqual(rig.host.text.count, 8, "suggestions, iPhone: the whole word was replaced (\(rig.host.text))")
        // taken back before it was written
        rig.typeLetters(" we")
        worker.runAll()
        rig.typeLetters("m")
        rig.choose(0)
        rig.tap(.delete)
        worker.runAll()
        check(rig.host.text.hasSuffix(" sem"), "suggestions, iPhone: backspace before it is written cancels it (\(rig.host.text))")
        // the decoder too slow: written after the wait
        rig.typeLetters(" we")
        worker.runAll()
        let option = rig.session.suggestions[0]
        rig.typeLetters("m")
        rig.choose(0)
        rig.scheduler.advance(KeyboardSession.answerWait + 0.01)
        check(rig.host.text.hasSuffix(" " + option + " "), "suggestions, iPhone: written after the wait (\(rig.host.text))")
        let field = rig.host.text
        worker.runAll()
        checkEqual(rig.host.text, field, "suggestions, iPhone: a late reading changes nothing")
    }

    // a slip chosen, or the slip kept as typed: the corrector has nothing more to say
    do {
        let (worker, _, rig) = phone(["obrigado"])
        rig.typeLetters("obrugado")
        worker.runAll()
        let typed = rig.host.text
        check(rig.choose("obrigado"), "suggestions, iPhone: a slip's word offered (\(rig.session.suggestions))")
        checkEqual(rig.host.text, "obrigado ", "suggestions, iPhone: a slip chosen")
        rig.typeLetters("obrugado")
        worker.runAll()
        rig.choose(0)
        worker.runAll()
        checkEqual(rig.host.text, "obrigado " + typed + " ", "suggestions, iPhone: kept as read")
        rig.typeLetters("obrugado ")
        worker.runAll()
        checkEqual(rig.host.text, "obrigado " + typed + " " + typed + " ", "suggestions, iPhone: and never corrected from then on")
    }
    // the correction made by a space is still taken back by backspace, options or not
    do {
        let (worker, _, rig) = phone(["obrigado"])
        rig.typeLetters("obrugado ")
        worker.runAll()
        checkEqual(rig.host.text, "obrigado ", "suggestions, iPhone: corrected by the space")
        rig.tap(.delete)
        check(rig.host.text.hasSuffix(" ") && rig.host.text != "obrigado ", "suggestions, iPhone: taken back")
    }
}

private func testSuggestionsWithThePC() {
    do {
        let rig = Rig(text: "oi ")
        rig.typeOnPC("fe")
        checkEqual(rig.session.suggestions.prefix(2), ["fe", "vc"], "suggestions, PC: the PC's reading first")
        rig.pc.current?.receive(["post": [2, "fé"]])
        checkEqual(rig.session.suggestions.prefix(2), ["fé", "vc"], "suggestions, PC: as it changes")
        rig.choose("vc")
        checkEqual(rig.host.text, "oi vc ", "suggestions, PC: written")
        checkEqual(Array(rig.kinds.suffix(2)), ["break", "above"], "suggestions, PC: which reads the field from there")
        checkEqual(rig.sent("above").last?["before"] as? String, "oi vc ", "suggestions, PC: as it is")
        rig.pc.current?.receive(["post": [3, "fé "]])
        checkEqual(rig.host.text, "oi vc ", "suggestions, PC: a late change is not taken")
        rig.typeOnPC("se")
        rig.pc.current?.receive(["post": [5, "fé se"]])
        checkEqual(rig.host.text.prefix(6), "oi vc ", "suggestions, PC: nor one that reaches before its new line")
    }
    // keys not answered yet: the option waits for them, the keys after it wait behind it
    do {
        let rig = Rig()
        rig.typeOnPC("fe")
        let answered = rig.pc.keys.count
        let shown = rig.session.suggestions
        rig.typeLetters("z")
        checkEqual(rig.session.suggestions, shown, "suggestions, PC: a key not answered: what showed stays")
        rig.choose(1)
        checkEqual(rig.host.text, "fe", "suggestions, PC: waits for the key before it")
        checkEqual(rig.session.suggestions, [], "suggestions, PC: none meanwhile")
        rig.tap(comma)
        rig.tap(.symbol("%", code: nil, shift: false))
        rig.tap(.delete)
        rig.answerWaiting(from: answered)
        checkEqual(rig.host.text, "vc ,", "suggestions, PC: in the order touched")
        checkEqual(rig.session.pendingCount, 0, "suggestions, PC: no key left waiting")
    }
    // the PC never answers: typed here, the option after the keys, literally or before the iPhone's decoder reads on
    for local in [false, true] {
        let (worker, _, engine) = localEngine(["sem"])
        let rig = Rig(local: local ? engine : nil)
        rig.typeOnPC("fe")
        rig.typeLetters("z")
        rig.choose(1)
        rig.typeLetters("wem")
        rig.scheduler.advance(KeyboardSession.answerWait + 0.01)
        worker.runAll()
        checkEqual(rig.host.text, local ? "vc sem" : "vc wem", "suggestions, PC silent (iPhone after it: \(local))")
    }
    // ABC with an option waiting, or held: it goes in before the normal keyboard's letters
    do {
        let rig = Rig()
        rig.typeOnPC("fe")
        let answered = rig.pc.keys.count
        rig.typeLetters("z")
        rig.choose(1)
        rig.session.enterExact()
        rig.typeExact("x")
        rig.answerWaiting(from: answered)
        checkEqual(rig.host.text, "vc x", "suggestions, PC: then ABC")
        let held = Rig()
        held.typeOnPC("fe")
        held.session.holdSuggestion(1)
        held.session.enterExact()
        held.typeExact("x")
        checkEqual(held.host.text, "vc x", "suggestions, PC: held as ABC is touched")
        checkEqual(held.session.suggestions, [], "suggestions: none on ABC")
    }
    // a slip corrected in the line before it: the correction stays, and is no longer taken back
    do {
        let rig = Rig()
        rig.typeOnPC("obrugado")
        rig.passOnPC(.space)
        checkEqual(rig.host.text, "obrigado ", "suggestions, PC: corrected before")
        rig.typeOnPC("fe")
        rig.choose("vc")
        rig.passOnPC(.delete)
        checkEqual(rig.host.text, "obrigado vc", "suggestions, PC: backspace deletes the space")
    }
}

private func testNoSuggestions() {
    func shown(_ text: String, cursor: Int? = nil, typed: (Rig) -> Void) -> [String] {
        let (worker, _, engine) = localEngine(["fé", "venda"])
        let rig = Rig(text: text, online: false, fullAccess: false, local: engine)
        if let cursor {
            rig.host.placeCursor(cursor)
            rig.scheduler.advance(0.2)
            rig.session.hostChanged()
        }
        typed(rig)
        worker.runAll()
        return rig.session.suggestions
    }
    check(!shown("", typed: { $0.typeLetters("re") }).isEmpty, "suggestions: a word")
    check(!shown("(", typed: { $0.typeLetters("re") }).isEmpty, "suggestions: in parentheses")
    checkEqual(shown("", typed: { $0.typeLetters("re ") }), [], "suggestions: a word closed")
    checkEqual(shown("", typed: { rig in
        rig.typeLetters("re")
        rig.tap(comma)
    }), [], "suggestions: closed by a mark")
    checkEqual(shown("", typed: { rig in
        rig.typeLetters("r")
        rig.tap(.delete)
    }), [], "suggestions: every letter deleted")
    // so that 19h30 keeps the digits
    checkEqual(shown("", typed: { rig in
        for digit in [DigitRow.keys[0], DigitRow.keys[8]] { rig.tap(digit) }
        rig.typeLetters("h")
    }), [], "suggestions: a number")
    checkEqual(shown("www.", typed: { $0.typeLetters("re") }), [], "suggestions: an address")
    checkEqual(shown("@", typed: { $0.typeLetters("re") }), [], "suggestions: a name of an account")
    checkEqual(shown("vend", typed: { $0.typeLetters("re") }), [], "suggestions: a word begun before")
    checkEqual(shown("venda", cursor: 0, typed: { $0.typeLetters("re") }), [], "suggestions: in the middle of a word")
    checkEqual(shown("", typed: { rig in
        rig.typeLetters("r")
        rig.tap(.letter("é", column: 2))
    }), [], "suggestions: a letter typed exactly")
    checkEqual(shown("", typed: { rig in
        rig.session.enterExact()
        rig.typeExact("re")
    }), [], "suggestions: the normal keyboard")
    let literal = Rig(online: false, fullAccess: false)
    literal.typeLetters("re")
    checkEqual(literal.session.suggestions, [], "suggestions: letters typing themselves")
    let bare = Rig(online: false, fullAccess: false, local: localEngine(["fé"]).2, corrects: false)
    bare.typeLetters("re")
    checkEqual(bare.session.suggestions, [], "suggestions: no word index")

    // a word selected: its alternatives, as ever
    let (worker, _, rig) = phone(["fé"])
    rig.typeLetters("re")
    worker.runAll()
    rig.select("fé")
    checkEqual(rig.session.suggestions, [], "suggestions: none over a selection")
    guard case .alternatives = rig.session.strip else { return check(false, "suggestions: the alternatives of a selected word") }
}

private func testATouchIsForWhatItBeganOn() {
    // read otherwise under the finger: what showed as it went down is written, and the options did not move
    do {
        let rig = Rig()
        rig.typeOnPC("fe")
        let shown = rig.session.suggestions
        rig.session.holdSuggestion(0)
        rig.pc.current?.receive(["post": [2, "vc"]])
        checkEqual(rig.host.text, "vc", "held: the PC reads it otherwise")
        checkEqual(rig.session.suggestions, shown, "held: nothing moves under the finger")
        rig.session.takeSuggestion()
        checkEqual(rig.host.text, "fe ", "held: what was touched")
        // slid off: nothing, and what the word reads now shows
        let slid = Rig()
        slid.typeOnPC("fe")
        slid.session.holdSuggestion(0)
        slid.pc.current?.receive(["post": [2, "vc"]])
        slid.session.dropSuggestion()
        checkEqual(slid.host.text, "vc", "slid off: nothing written")
        checkEqual(slid.session.suggestions.first, "vc", "slid off: the options as they are now")
        slid.session.takeSuggestion()
        checkEqual(slid.host.text, "vc", "slid off: the lift after it is nothing")
    }
    // the iPhone's answer to the last key comes under the finger
    do {
        let (worker, _, rig) = phone(["fé", "ver"])
        rig.typeLetters("re")
        worker.runAll()
        rig.typeLetters("r")
        rig.session.holdSuggestion(1)
        worker.runAll()
        checkEqual(rig.host.text, "ver", "held, iPhone: the last key read meanwhile")
        checkEqual(rig.session.suggestions.prefix(2), ["fé", "vc"], "held, iPhone: nothing moves")
        rig.session.takeSuggestion()
        checkEqual(rig.host.text, "vc ", "held, iPhone: what was touched")
    }
    // another key down before the finger lifts: the option first, then the key, once; another option: only the first
    do {
        let rig = Rig()
        rig.typeOnPC("fe")
        rig.session.holdSuggestion(1)
        let answered = rig.pc.keys.count
        rig.typeLetters("z")
        rig.session.takeSuggestion()
        rig.answerWaiting(from: answered)
        checkEqual(rig.host.text, "vc q", "two fingers: the option, then the letter")
        let twice = Rig()
        twice.typeOnPC("fe")
        twice.session.holdSuggestion(1)
        twice.session.holdSuggestion(0)
        twice.session.takeSuggestion()
        twice.session.takeSuggestion()
        checkEqual(twice.host.text, "vc ", "two fingers on two options: the first")
    }
    // a held backspace, the cursor, the field, a selection: the word touched is gone
    do {
        let (worker, _, rig) = phone(["venda"])
        rig.typeLetters("fdhcq")
        worker.runAll()
        rig.session.press(.delete)
        rig.session.holdSuggestion(0)
        rig.scheduler.advance(KeyboardSession.repeatDelay + 0.01)
        rig.session.release(.delete)
        rig.session.takeSuggestion()
        worker.runAll()
        checkEqual(columns(rig.host.text), columns("ven"), "a held backspace took a letter: nothing written (\(rig.host.text))")

        for change in 0..<4 {
            let rig = Rig()
            rig.typeOnPC("fe")
            rig.scheduler.advance(0.2)
            rig.session.holdSuggestion(1)
            switch change {
            case 0:
                // another field with the same text; the host says nothing
                rig.host.document = UUID()
            case 1:
                rig.host.set("outra re")
                rig.session.hostChanged()
            case 2:
                rig.host.placeCursor(0)
            default:
                rig.select("fe")
            }
            let field = rig.host.text
            rig.session.takeSuggestion()
            checkEqual(rig.host.text, field, "the field changed (\(change)): nothing written")
        }
        // waiting for the PC's answer as the field changes
        let waiting = Rig()
        waiting.typeOnPC("fe")
        waiting.typeLetters("z")
        waiting.choose(1)
        waiting.host.document = UUID()
        waiting.host.set("fe")
        waiting.pc.answer(waiting.lastKey, way: "edit", text: "z")
        waiting.scheduler.advance(KeyboardSession.answerWait + 0.01)
        checkEqual(waiting.host.text, "fe", "nor in the next field")
        // and with the iPhone still reading
        let (slow, _, phone) = phone(["fé"])
        phone.typeLetters("re")
        slow.runAll()
        phone.typeLetters("z")
        phone.choose(1)
        phone.host.document = UUID()
        phone.host.set("outro re")
        slow.runAll()
        phone.scheduler.advance(KeyboardSession.answerWait + 0.01)
        checkEqual(phone.host.text, "outro re", "nor in the next field, iPhone")
    }
    // the keyboard goes away under the finger
    do {
        let rig = Rig()
        rig.typeOnPC("fe")
        rig.session.holdSuggestion(1)
        rig.session.disappear()
        rig.session.takeSuggestion()
        checkEqual(rig.host.text, "fe", "the keyboard gone: nothing written")
        checkEqual(rig.session.suggestions, [], "the keyboard gone: no options")
    }
}

/// Words typed at random with slips, spaces or options touched at any moment, whoever reads the keys answering whenever:
/// each word taken from the options is in its place exactly as it showed, no other word is lost, glued or cut.
private func testSuggestionsAtRandom() {
    var hand = Hand(seed: 0x71A5)
    let words = ["obrigado", "pela", "ajuda", "fé", "você", "trabalho"]
    var taken = 0, early = 0
    for round in 0..<120 {
        let online = round % 2 == 0
        let (worker, _, engine) = localEngine(words)
        let rig = Rig(online: online, fullAccess: online, local: online ? nil : engine)
        let core = SlowCore(rig)
        func answer() {
            if online { core.step(&hand) } else { worker.runNext() }
        }
        var wanted: [(typed: [UInt8], chosen: String?)] = []
        for _ in 0..<25 {
            var typed = columns(words[hand.below(words.count)])
            if typed.count > 3, hand.next() < 0.4 { typed = hand.slip(TypoCorrector.Slip.allCases[hand.below(4)], in: typed) ?? typed }
            for key in typed {
                rig.touch([key], hand: &hand)
                while hand.next() < 0.6 { answer() }
            }
            let options = rig.session.suggestions
            guard hand.next() < 0.6, !options.isEmpty else {
                rig.tap(.space)
                wanted.append((typed, nil))
                continue
            }
            let index = hand.below(options.count)
            if !rig.session.localSettled || rig.session.pendingCount > 0 { early += 1 }
            rig.session.holdSuggestion(index)
            while hand.next() < 0.5 { answer() }
            // lifted, or the next key goes down first
            if hand.next() < 0.7 { rig.session.takeSuggestion() }
            wanted.append((typed, options[index]))
            taken += 1
        }
        rig.tap(.symbol("1", code: 18, shift: false))
        if online { while core.step(&hand) {} } else { worker.runAll() }
        let name = "suggestions, \(online ? "PC" : "iPhone"), round \(round)"
        checkEqual(rig.session.pendingCount, 0, "\(name): every key answered")
        check(rig.session.localSettled, "\(name): every key read")
        check(rig.host.text.hasSuffix(" 1"), "\(name): the last key last (\(rig.host.text.suffix(12)))")
        let read = rig.host.text.dropLast(2).split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        checkEqual(read.count, wanted.count, "\(name): no word lost, glued or cut (\(rig.host.text))")
        for (word, wanted) in zip(read, wanted) {
            if let chosen = wanted.chosen {
                checkEqual(word, chosen, "\(name): the option touched")
            } else if columns(word) != wanted.typed {
                checkEqual(rig.corrector?.correction(for: wanted.typed, after: "", context: nil, reread: !online)?.signature,
                           columns(word), "\(name): \(word) as typed or as corrected")
            }
        }
    }
    check(taken > 700 && early > 150, "suggestions: taken \(taken), \(early) of them with keys still being read")
}

/// The real decoder over the public tweets of the typo test, the same thumb and slips (TypoTests.swift): how often the
/// word meant is among the options as its last key is read, how the line ends when a person touches it there, and what
/// the options cost.
func testSuggestionsWithTheModel(engine: (DecodeWorker) -> LocalEngine) {
    let tweets = publicTweets()
    check(tweets.count == 60, "tiny suggestions: the tweets")
    for slips in [false, true] {
        var words = 0, slipped = 0, options = 0, touched = 0, right = 0
        var first = (all: 0, slipped: 0), three = (all: 0, slipped: 0)
        var hand = Hand(seed: 0x7E57)
        let worker = ManualWorker()
        let shared = engine(worker)
        for line in tweets {
            let rig = Rig(online: false, fullAccess: false, local: shared, mode: .local)
            for (index, word) in line.enumerated() {
                let (typed, slip) = hand.typed(word, at: index, slips: slips)
                rig.touch(typed, hand: &hand)
                worker.runAll()
                let shown = rig.session.suggestions
                words += 1
                slipped += slip ? 1 : 0
                options += shown.count
                check(shown.first.map { rig.host.text.hasSuffix($0) } ?? false, "tiny suggestions: the reading first (\(shown), \(rig.host.text))")
                if shown.first == word { first.all += 1; first.slipped += slip ? 1 : 0 }
                if shown.contains(word) { three.all += 1; three.slipped += slip ? 1 : 0 }
                if shown.first != word, rig.choose(word) {
                    touched += 1
                } else {
                    rig.tap(index + 1 == line.count ? .enter : .space)
                }
                worker.runAll()
            }
            let read = rig.host.text.split(whereSeparator: \.isWhitespace).map(String.init)
            checkEqual(read.count, line.count, "tiny suggestions: no word glued or cut (\(rig.host.text))")
            right += zip(read, line).filter { $0 == $1 }.count
        }
        func percent(_ a: Int, _ b: Int) -> Double { 100 * Double(a) / Double(max(1, b)) }
        print("tiny suggestions: " + String(
            format: "%d words, a slip in %d: as the last letter is read, the word meant is first in %.1f%% (%d of the slipped), "
                + "among the options in %.1f%% (%d of the slipped); %.2f options a word; touched there when not first (%d), "
                + "%.1f%% of the words end right",
            words, slipped, percent(first.all, words), first.slipped, percent(three.all, words), three.slipped,
            Double(options) / Double(max(1, words)), touched, percent(right, words)))
        check(three.all > first.all, "tiny suggestions: they add to the reading")
    }

    // what a key costs the main thread for them: every word of the tweets, letter by letter, with the trigram
    guard let corrector = sharedCorrector else { return }
    let worker = ManualWorker()
    let shared = engine(worker)
    shared.prepareContext()
    worker.runAll()
    var ms: [Double] = []
    for line in tweets {
        var before = ""
        for word in line {
            for count in 1...word.count {
                let reading = String(word.prefix(count)), typed = columns(reading)
                let start = DispatchTime.now().uptimeNanoseconds
                let shown = corrector.suggestions(for: reading, typed: typed, after: before, context: shared.context)
                ms.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
                check(!shown.isEmpty, "tiny suggestions: some for \(reading)")
            }
            before += word + " "
        }
    }
    ms.sort()
    print("tiny suggestions: " + String(format: "%.3f ms a key at the median, %.3f p95, %.3f at most (%d keys)", ms[ms.count / 2],
                                        ms[ms.count * 95 / 100], ms.last ?? 0, ms.count))
    check(ms[ms.count * 95 / 100] < 2, "tiny suggestions: they cost a key next to nothing")
}
