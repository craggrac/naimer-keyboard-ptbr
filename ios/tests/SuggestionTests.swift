// Tests of the options shown while a word is typed (Suggestions.swift) and of the session taking one: with the PC (a fake
// one), on the iPhone (a fake decoder by hand, then the real one when its weights are there). What matters: the touch
// is for what showed as it began, only the word being typed changes, nothing read later changes it while the words before
// it are still read, and the space put after it goes for a mark typed next, never one the person typed.
import Foundation

private let comma = TypedKey.symbol(",", code: 43, shift: false)
/// The marks that take the place of the space a suggestion put, as the 123 plane types them (some the PC has no key for).
private let tightMarks: [(String, TypedKey)] = [".", ",", "?", "!", ":", ";", ")"].map { ($0, symbol($0)) }

private func symbol(_ text: String) -> TypedKey {
    let keys: [SymbolKey] = SymbolPlane.marks + SymbolPage.allCases.flatMap { SymbolPlane.rows($0).joined() }
    return keys.first { $0.text == text }!.typed
}

/// A decoder that reads as it is told.
private final class ToldDecoder: SentenceDecoder {
    var read: (String) -> String = { $0 }
    private(set) var asked: [String] = []

    func decode(_ keys: String, context: String, personal: [String]) -> String {
        asked.append(keys)
        return read(keys)
    }
}

extension Rig {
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

    /// The PC lets the space of a suggestion through, then reads `text` as typeOnPC does.
    func typeOnPCAfterSpace(_ text: String) {
        let first = pc.keys.count
        for (count, character) in text.enumerated() {
            let column = NaimerColumns.column(for: character)!
            tap(.letter(NaimerColumns.columnLetters[column][0], column: column))
            if count == 0 { pc.answer(pc.keys[first], way: "pass") }
            pc.answer(lastKey, way: "edit", d: count, text: String(text.prefix(count + 1)))
        }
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
    testOnlyTheWordChosenIsFixed()
    testTheSpaceOfASuggestion()
    testThePCLineWithAWordChosen()
    testSuggestionsAtRandom()
    testChoicesAndMarksAtRandom()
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
    // the word a slip away the decoder read, sure or not: always there, once, in the word's case
    func with(_ slip: String, _ reading: String, chosen: String? = nil) -> [String] {
        corrector.suggestions(for: reading, typed: columns(reading), after: "", context: nil, chosen: chosen, slip: slip)
    }
    checkEqual(with("obrigado", "obrugado"), suggested("obrugado"), "suggestions: the decoder's, there already")
    checkEqual(with("craggrac", "wdfghwdfgh"), ["wdfghwdfgh", "craggrac"], "suggestions: the decoder's, where there is room")
    checkEqual(with("craggrac", "Venda"), suggested("Venda").prefix(2) + ["Craggrac"], "suggestions: the decoder's, in the last place")
    checkEqual(with("craggrac", "fé", chosen: "vê"), ["fé", "vê", "craggrac"], "suggestions: never in the place of the one chosen by hand")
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
    checkEqual(decoder.calls.last?.context, "oi ", "suggestions, iPhone: the run goes on")
    checkEqual(decoder.calls.last?.keys, "teyea vc sen ", "suggestions, iPhone: the word chosen given exactly, the others by their keys")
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

    // a digit, return or a space after it: exactly as touched, no space taken
    for (key, text) in [(TypedKey.symbol("1", code: 18, shift: false), "1"), (.enter, "\n"), (.space, " ")] {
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
        let told = rig.sent.count
        rig.choose("vc")
        checkEqual(rig.host.text, "oi vc ", "suggestions, PC: written")
        checkEqual(rig.sent.count, told, "suggestions, PC: which goes on with its line, told of the space with the next key")
        rig.pc.current?.receive(["post": [2, "ré"]])
        checkEqual(rig.host.text, "oi vc ", "suggestions, PC: a late reading of it changes nothing")
        let answered = rig.pc.keys.count
        rig.typeLetters("s")
        checkEqual(rig.pc.keys[answered...].map { JSONValue.int($0["code"]) }, [Int(PCKey.space), 1], "suggestions, PC: the space, then the letter")
        rig.pc.answer(rig.pc.keys[answered], way: "edit", d: 2, text: "fé", then: true)
        checkEqual(rig.host.text, "oi vc ", "suggestions, PC: the space let through is the one there")
        rig.pc.answer(rig.lastKey, way: "edit", d: 3, text: "fe s")
        checkEqual(rig.host.text, "oi vc s", "suggestions, PC: the word and the letter after it")
        rig.pc.current?.receive(["post": [4, "fé x"]])
        checkEqual(rig.host.text, "oi vc x", "suggestions, PC: and the letter read otherwise")
        rig.pc.current?.receive(["post": [6, "oi fé x"]])
        checkEqual(rig.host.text, "oi vc x", "suggestions, PC: nothing before its line")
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
        checkEqual(rig.host.text, "vc,", "suggestions, PC: in the order touched")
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
        rig.tap(.delete)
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

/// The words before the one chosen are still read, whoever reads them; those chosen by hand never change.
private func testOnlyTheWordChosenIsFixed() {
    // on the iPhone: what comes after changes the first word until it is chosen too
    do {
        let worker = ManualWorker(), decoder = ToldDecoder()
        let rig = Rig(text: "oi ", online: false, fullAccess: false, local: LocalEngine(worker: worker) { decoder })
        // te: fé alone, vê with a word after it; sen: sem; any key given exactly, itself
        decoder.read = { keys in
            var words = keys.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
            for (i, word) in words.enumerated() {
                if word == "te" { words[i] = i + 1 < words.count && !words[i + 1].isEmpty ? "vê" : "fé" }
                if word == "sen" { words[i] = "sem" }
            }
            return words.joined(separator: " ")
        }
        rig.typeLetters("re ")
        worker.runAll()
        checkEqual(rig.host.text, "oi fé ", "chosen, iPhone: the first word, alone")
        rig.typeLetters("we")
        worker.runAll()
        rig.typeLetters("m")
        rig.choose(0)
        worker.runAll()
        let second = rig.host.text.split(separator: " ").last.map(String.init) ?? ""
        checkEqual(rig.host.text, "oi vê \(second) ", "chosen, iPhone: the word before it read again with it")
        rig.typeLetters("re ")
        worker.runAll()
        checkEqual(rig.host.text, "oi vê \(second) fé ", "chosen, iPhone: and it stays as it is")
        decoder.read = { $0.replacingOccurrences(of: "te", with: "ré") }
        rig.typeLetters("re")
        worker.runAll()
        checkEqual(rig.host.text, "oi ré \(second) ré ré", "chosen, iPhone: all the others are read again, before and after it")
        rig.choose("vc")
        decoder.read = { $0.replacingOccurrences(of: "te", with: "vê") }
        rig.typeLetters("wem ")
        worker.runAll()
        checkEqual(rig.host.text, "oi vê \(second) vê vc sem ", "chosen, iPhone: two of them, neither changes")
        checkEqual(rig.session.localSettled, true, "chosen, iPhone: every key read")
    }
    // its letters stay in upper case, with accents, and when they are the columns' own keys; a slip changes the count
    do {
        let worker = ManualWorker(), decoder = ToldDecoder()
        let rig = Rig(online: false, fullAccess: false, local: LocalEngine(worker: worker) { decoder })
        decoder.read = { $0.lowercased().replacingOccurrences(of: "tieae", with: "viaca").replacingOccurrences(of: "nos", with: "nós") }
        rig.session.shiftDown(PCKey.leftShift)
        rig.session.shiftUp(PCKey.leftShift)
        rig.typeLetters("obrugado")
        worker.runAll()
        check(rig.choose("Obrigado"), "chosen, iPhone: with its capital (\(rig.session.suggestions))")
        rig.typeLetters("obrigad")
        worker.runAll()
        check(rig.choose("obrigado"), "chosen, iPhone: with a key missed (\(rig.session.suggestions))")
        rig.typeLetters("fdhcq")
        worker.runAll()
        checkEqual(rig.host.text.prefix(18), "Obrigado obrigado ", "chosen, iPhone: longer than what was typed, both stay")
        checkEqual(rig.host.text.count, 23, "chosen, iPhone: each key after them there once (\(rig.host.text))")
    }
    // each letter given to the decoder as itself or as its own column's key: t, h and n name other columns' keys there
    for letter in "abcdefghijklmnopqrstuvwxyzáàâãéêíóôõúüç" {
        let column = NaimerColumns.column(for: letter)!
        for shown in [letter, Character(letter.uppercased())] {
            var run = LocalRun(epoch: 0, serial: 0)
            run.append(LocalRun.columnKeys[column], shown: letter, pinned: false)
            check(run.choose([shown], over: 1), "chosen: \(shown)")
            checkEqual(String(run.shown), "\(shown) ", "chosen: \(shown) in the field")
            let key = run.keys[0]
            checkEqual(LocalRun.column(of: key) ?? NaimerColumns.column(for: Character(key.lowercased())), column, "chosen: \(shown) is of its column")
            checkEqual(key.isUppercase, shown.isUppercase, "chosen: \(shown) in its case")
            check(key == shown || LocalRun.column(of: shown) != nil, "chosen: \(shown) given exactly")
        }
    }
    // a slip before it, not read yet when the wait is over: corrected later, the word chosen as it is
    do {
        let (worker, _, rig) = phone(["obrigado", "fé"])
        rig.typeLetters("re")
        worker.runAll()
        rig.choose("vc")
        worker.runAll()
        rig.typeLetters("obrugado")
        rig.tap(.space)
        rig.typeLetters("r")
        rig.scheduler.advance(0.1)
        worker.runAll()
        checkEqual(rig.host.text.prefix(12), "vc obrigado ", "chosen, iPhone: a slip after one corrected")
        rig.typeLetters("e")
        rig.choose(0)
        rig.tap(.enter)
        rig.typeLetters("re")
        rig.scheduler.advance(KeyboardSession.answerWait + 0.01)
        rig.scheduler.advance(KeyboardSession.answerWait + 0.01)
        worker.runAll()
        let lines = rig.host.text.split(separator: "\n", omittingEmptySubsequences: false)
        checkEqual(lines.count, 2, "chosen, iPhone: return after one waiting, once (\(rig.host.text))")
        check(lines[0].hasPrefix("vc obrigado ") && lines[0].hasSuffix(" "), "chosen, iPhone: the line sent (\(rig.host.text))")
        checkEqual(columns(String(lines.last ?? "")), columns("fé"), "chosen, iPhone: the next line")
    }
    // the PC comes on, or ABC, while one waits with a return behind it: none of them is lost
    for abc in [false, true] {
        let (worker, _, engine) = localEngine(["fé"])
        let rig = Rig(online: false, local: engine)
        rig.typeLetters("re")
        worker.runAll()
        rig.typeLetters("z")
        rig.choose(1)
        rig.tap(.enter)
        rig.typeLetters("r")
        rig.tap(.enter)
        if abc {
            rig.session.enterExact()
            rig.typeExact("x")
            rig.scheduler.advance(KeyboardSession.answerWait + 0.01)
        } else {
            rig.pc.connect()
        }
        worker.runAll()
        checkEqual(rig.host.text, "vc \nr\n" + (abc ? "x" : ""), "chosen: all waiting typed as \(abc ? "ABC comes" : "the PC takes over")")
    }
    // the PC: its later changes to the words before go in, whatever it says of the ones chosen
    do {
        let rig = Rig(text: "oi ")
        rig.typeOnPC("nos")
        rig.passOnPC(.space)
        rig.typeOnPC("fe")
        rig.choose("vc")
        rig.pc.current?.receive(["post": [6, "nós ré"]])
        checkEqual(rig.host.text, "oi nós vc ", "chosen, PC: the word before read otherwise, before the PC has the space")
        rig.typeOnPCAfterSpace("fe")
        rig.pc.current?.receive(["post": [9, "nos fé vê"]])
        checkEqual(rig.host.text, "oi nos vc vê", "chosen, PC: and after")
        rig.choose("vc")
        rig.pc.current?.receive(["post": [9, "nós vê fé"]])
        checkEqual(rig.host.text, "oi nós vc vc ", "chosen, PC: two of them, neither changes")
        rig.pc.current?.receive(["post": [9, "n os fe fe"]])
        checkEqual(rig.host.text, "oi n os vc vc ", "chosen, PC: a word before cut in two")
        checkEqual(rig.sent("break").count, 1, "chosen, PC: its line never ended")
        // other keys for a word chosen: refused, and the PC reads the field
        rig.pc.current?.receive(["post": [2, "si"]])
        checkEqual(rig.host.text, "oi n os vc vc ", "chosen, PC: other keys for it are refused")
        checkEqual(rig.sent("above").last?["before"] as? String, "oi n os vc vc ", "chosen, PC: which reads the field again")
        rig.typeOnPC("se")
        checkEqual(rig.host.text, "oi n os vc vc se", "chosen, PC: with no second space")
    }
    // a slip chosen: the PC knows the keys typed
    do {
        let rig = Rig()
        rig.typeOnPC("obrugado")
        check(rig.choose("obrigado"), "chosen, PC: a slip's word")
        rig.typeOnPCAfterSpace("fe")
        rig.pc.current?.receive(["post": [11, "obrugado fé"]])
        checkEqual(rig.host.text, "obrigado fé", "chosen, PC: a slip chosen stays, and the word after it is read")
        rig.tap(.delete)
        rig.pc.answer(rig.lastKey, way: "edit", d: 2, text: "f")
        checkEqual(rig.host.text, "obrigado f", "chosen, PC: backspace after it")
    }
}

/// The space a suggestion put goes for a mark typed next, wherever that is typed; one the person typed never does.
private func testTheSpaceOfASuggestion() {
    /// The person's side of it, on the iPhone's decoder and on the PC: `settle` lets whoever reads catch up.
    func each(_ what: String, _ want: String, text: String = "", _ steps: (Rig, () -> Void) -> Void) {
        for online in [false, true] {
            let (worker, _, engine) = localEngine(["fé", "sem"])
            let rig = Rig(text: text, online: online, fullAccess: online, local: online ? nil : engine)
            var answered = 0
            func settle() {
                worker.runAll()
                rig.answerWaiting(from: answered)
                answered = rig.pc.keys.count
            }
            if online { rig.typeOnPC("fe") } else { rig.typeLetters("re") }
            answered = rig.pc.keys.count
            worker.runAll()
            check(rig.choose("vc"), "space, \(what): vc offered (\(rig.session.suggestions))")
            steps(rig, settle)
            settle()
            checkEqual(rig.host.text, want, "space, \(what) (\(online ? "PC" : "iPhone"))")
            checkEqual(rig.session.pendingCount, 0, "space, \(what): no key left waiting")
        }
    }
    for (mark, key) in tightMarks {
        // a mark the PC has no key for is typed here at once; any other when the PC answers
        var onPC = false
        if case .symbol(_, .some, _) = key { onPC = true }
        each("\(mark) next", "vc" + mark) { rig, _ in rig.tap(key) }
        each("\(mark) next, all read", "vc" + mark) { rig, settle in
            settle()
            rig.tap(key)
        }
        each("\(mark) twice", "vc" + mark + mark) { rig, _ in
            rig.tap(key)
            rig.tap(key)
        }
        each("the person's space, then \(mark)", "vc  " + mark) { rig, _ in
            rig.tap(.space)
            rig.tap(key)
        }
        each("deleted, the person's, then \(mark)", "vc " + mark) { rig, _ in
            rig.tap(.delete)
            rig.tap(.space)
            rig.tap(key)
        }
        each("deleted, then \(mark)", "vc" + mark) { rig, _ in
            rig.tap(.delete)
            rig.tap(key)
        }
        each("\(mark), a space and a word", "vc" + mark + " sem") { rig, settle in
            rig.tap(key)
            rig.tap(.space)
            settle()
            rig.typeLetters("wem")
            settle()
            if rig.link.isReady { rig.host.set(rig.host.text.replacingOccurrences(of: "qdm", with: "sem")) }
            let read = rig.host.text.dropFirst(4)
            checkEqual(columns(String(read)), columns("sem"), "space, \(mark): the word after it (\(rig.host.text))")
            rig.host.set("vc" + mark + " sem")
        }
        // Shift is no key of its own: the mark is still the next one, whether the PC has answered the space or not
        for late in [false, true] {
            each("Shift, then \(mark)", "vc" + mark) { rig, settle in
                rig.session.shiftDown(PCKey.leftShift)
                rig.session.shiftUp(PCKey.leftShift)
                if !late { settle() }
                rig.tap(key)
            }
        }
        // a letter in between, even deleted: the space is the person's by then
        each("a letter deleted, then \(mark)", "vc " + mark) { rig, settle in
            rig.typeLetters("w")
            settle()
            rig.tap(.delete)
            settle()
            rig.tap(key)
        }
        // ABC, 123 over it, or the columns again
        each("ABC, then \(mark)", "vc" + mark + "x") { rig, settle in
            rig.session.enterExact()
            rig.tap(key)
            settle()
            rig.typeExact("x")
        }
        each("ABC and back, then \(mark)", "vc" + mark) { rig, settle in
            rig.session.enterExact()
            settle()
            rig.session.leaveExact()
            rig.tap(key)
        }
        // the cursor or the field moved: told by the host or not, no space goes
        for told in [true, false] {
            each("the cursor moved, then \(mark)", mark + "vc ") { rig, settle in
                settle()
                rig.scheduler.advance(0.2)
                rig.host.placeCursor(0)
                if told { rig.session.hostChanged() }
                rig.tap(key)
                if !told, onPC, rig.link.isReady {
                    // the PC's answer finds the field moved: nothing is typed over it
                    settle()
                    checkEqual(rig.host.text, "vc ", "space, \(mark): the cursor moved untold")
                    rig.host.set(mark + "vc ")
                }
            }
            each("another field, then \(mark)", "oi " + mark) { rig, settle in
                settle()
                rig.scheduler.advance(0.2)
                rig.host.document = UUID()
                rig.host.set("oi ")
                if told { rig.session.hostChanged() }
                rig.tap(key)
                if !told, onPC, rig.link.isReady {
                    settle()
                    checkEqual(rig.host.text, "oi ", "space, \(mark): the field changed untold")
                    rig.host.set("oi " + mark)
                }
            }
        }
        each("there and back, then \(mark)", "vc " + mark) { rig, settle in
            settle()
            rig.scheduler.advance(0.2)
            rig.host.placeCursor(1)
            rig.session.hostChanged()
            rig.host.placeCursor(3)
            rig.session.hostChanged()
            rig.tap(key)
        }
        each("selected and not, then \(mark)", "vc " + mark) { rig, settle in
            settle()
            rig.select("vc")
            rig.host.placeCursor(3)
            rig.session.hostChanged()
            rig.tap(key)
        }
        each("the keyboard shown again, then \(mark)", "vc " + mark) { rig, settle in
            settle()
            rig.session.disappear()
            rig.session.appear()
            if !rig.session.isLocal { rig.pc.connect() }
            rig.pc.current?.clearSent()
            rig.tap(key)
            for key in rig.pc.keys { rig.pc.answer(key, way: "pass") }
        }
    }
    // characters that close nothing keep it
    for text in ["(", "@", "-", "\"", "5", "€"] {
        each("\(text) next", "vc " + text) { rig, _ in rig.tap(symbol(text)) }
    }
    // the mark behind an option that still waits for its last key, on the iPhone
    do {
        let (worker, _, rig) = phone(["fé"])
        rig.typeLetters("re")
        worker.runAll()
        rig.typeLetters("z")
        rig.choose(1)
        rig.tap(comma)
        rig.tap(.space)
        rig.tap(comma)
        worker.runAll()
        checkEqual(rig.host.text, "vc, ,", "space: the mark behind the option waiting; the person's stays")
    }
    // the PC knows the mark, and nothing of the space; the words before are still its own
    do {
        let rig = Rig()
        rig.typeOnPC("nos")
        rig.passOnPC(.space)
        rig.typeOnPC("fe")
        let told = rig.pc.keys.count
        rig.choose("vc")
        rig.tap(comma)
        checkEqual(rig.pc.keys[told...].map { JSONValue.int($0["code"]) }, [43], "space, PC: told of the mark alone")
        checkEqual(rig.host.text, "nos vc", "space, PC: the space gone at once")
        rig.pc.answer(rig.lastKey, way: "edit", d: 2, text: "fé", then: true)
        checkEqual(rig.host.text, "nos vc,", "space, PC: the word retyped before the mark stays as chosen")
        rig.pc.current?.receive(["post": [7, "nós fe,"]])
        checkEqual(rig.host.text, "nós vc,", "space, PC: the word before it still read")
        checkEqual(rig.sent("break").count, 1, "space, PC: its line never ended")
    }
    // the PC reads the line otherwise as the space is gone and the mark not answered yet, or deleted by hand
    for deleted in [false, true] {
        let rig = Rig()
        rig.typeOnPC("nos")
        rig.passOnPC(.space)
        rig.typeOnPC("fe")
        rig.choose("vc")
        rig.tap(deleted ? .delete : comma)
        rig.pc.current?.receive(["post": [6, "nós ré"]])
        checkEqual(rig.host.text, "nós vc", "space, PC: read again meanwhile")
        if deleted { rig.tap(comma) }
        rig.pc.answer(rig.lastKey, way: "pass")
        checkEqual(rig.host.text, "nós vc,", "space, PC: then the mark")
        checkEqual(rig.sent("break").count, 1, "space, PC: all in its line")
    }
    // the PC stalls, comes on, or drops the space between the option and the mark
    do {
        let (worker, _, engine) = localEngine(["fé"])
        let rig = Rig(online: false, local: engine)
        rig.typeLetters("re")
        worker.runAll()
        rig.choose("vc")
        rig.pc.connect()
        rig.tap(comma)
        rig.answerWaiting(from: 0)
        worker.runAll()
        checkEqual(rig.host.text, "vc,", "space: the PC comes on before the mark")
        checkEqual(rig.sent("above").last?["before"] as? String, "vc,", "space: and reads it")

        let lost = Rig(local: localEngine(["fé"]).2)
        lost.typeOnPC("fe")
        lost.choose("vc")
        lost.pc.current?.drop()
        lost.tap(comma)
        checkEqual(lost.host.text, "vc,", "space: the PC goes before the mark")
        let literal = Rig()
        literal.typeOnPC("fe")
        literal.choose("vc")
        literal.pc.current?.drop()
        literal.tap(comma)
        literal.tap(.space)
        literal.tap(comma)
        checkEqual(literal.host.text, "vc, ,", "space: and with no decoder; the person's stays")

        let silent = Rig()
        silent.typeOnPC("fe")
        silent.choose("vc")
        silent.typeLetters("w")
        silent.scheduler.advance(KeyboardSession.answerWait + 0.01)
        checkEqual(silent.host.text, "vc w", "space: told and never answered, it is there once")

        let swallowed = Rig()
        swallowed.typeOnPC("fe")
        swallowed.choose("vc")
        let first = swallowed.pc.keys.count
        swallowed.typeLetters("w")
        swallowed.pc.answer(swallowed.pc.keys[first], way: "swallow")
        checkEqual(swallowed.host.text, "vc w", "space: the PC does not take it: there, and the letter as touched")
        checkEqual(swallowed.sent("above").last?["before"] as? String, "vc w", "space: and the PC reads the field again")
    }
    // backspace after an option: the space, without a word to the PC; then the word, read from the field as it is
    do {
        let rig = Rig()
        rig.typeOnPC("fe")
        let told = rig.pc.keys.count
        rig.choose("vc")
        rig.tap(.delete)
        checkEqual(rig.host.text, "vc", "space, PC: backspace deletes it")
        checkEqual(rig.pc.keys.count, told, "space, PC: which the PC never knew of")
        rig.tap(.delete)
        checkEqual(rig.sent("above").last?["before"] as? String, "vc", "space, PC: then the PC reads the word chosen")
        rig.pc.answer(rig.lastKey, way: "pass")
        checkEqual(rig.host.text, "v", "space, PC: and backspace deletes its last letter")
        // the cursor moved, the host saying nothing: nothing goes there
        let moved = Rig()
        moved.typeOnPC("fe")
        moved.choose("vc")
        moved.host.placeCursor(1)
        moved.tap(.delete)
        moved.answerWaiting(from: 2)
        checkEqual(moved.host.text, "vc ", "space, PC: backspace with the cursor moved")
        // held: the space, then on
        let held = Rig()
        held.typeOnPC("fe")
        held.choose("vc")
        held.session.press(.delete)
        held.scheduler.advance(KeyboardSession.repeatDelay + 0.01)
        held.session.release(.delete)
        held.pc.answer(held.lastKey, way: "pass")
        checkEqual(held.host.text, "v", "space, PC: a held backspace goes on into the word")
        // a letter typed on it: the word goes on
        let on = Rig()
        on.typeOnPC("fe")
        on.choose("vc")
        on.tap(.delete)
        on.typeLetters("s")
        on.pc.answer(on.lastKey, way: "edit", text: "s")
        checkEqual(on.host.text, "vcs", "space, PC: a letter typed on the word chosen")
        // and the space typed again closes the word for the PC too
        let closed = Rig()
        closed.typeOnPC("nos")
        closed.passOnPC(.space)
        closed.typeOnPC("fe")
        closed.choose("vc")
        closed.tap(.delete)
        closed.tap(.space)
        closed.pc.answer(closed.lastKey, way: "edit", d: 6, text: "nós fé", then: true)
        checkEqual(closed.host.text, "nós vc ", "space, PC: the person's own space after it")
        checkEqual(closed.sent("break").count, 1, "space, PC: in the same line")
    }
    // both Shift keys held: the PC has the space before the gesture, none of ours in the middle of it
    do {
        let rig = Rig()
        rig.typeOnPC("fe")
        rig.choose("vc")
        rig.session.shiftDown(PCKey.leftShift)
        rig.session.shiftDown(PCKey.rightShift)
        checkEqual(Array(rig.kinds.suffix(4)), ["key", "up", "shift", "shift"], "space, PC: told before Shift")
        rig.answerWaiting(from: 2)
        rig.session.shiftUp(PCKey.leftShift)
        rig.session.shiftUp(PCKey.rightShift)
        rig.pc.current?.receive(["post": [3, "vê "]])
        checkEqual(rig.host.text, "vc ", "space, PC: a gesture does not change the word chosen")
    }
}

private func testThePCLineWithAWordChosen() {
    var line = PCLine()
    line.append("nos fe")
    check(!line.choose(Array("vc"), over: 3) && !line.choose(Array("vc"), over: 1), "line, chosen: only the whole last word")
    check(line.choose(Array("vc"), over: 2), "line, chosen")
    checkEqual(String(line.shown), "nos vc ", "line, chosen: with its space")
    check(!line.choose(Array("vc"), over: 2), "line, chosen: once")
    checkEqual(line.replace(2, "ré"), .init(delete: 0, insert: ""), "line, chosen: read otherwise")
    var other = line
    checkEqual(other.replace(2, "se"), nil, "line, chosen: other keys")
    checkEqual(String(other.shown), "nos vc ", "line, chosen: nothing changed")
    checkEqual(line.replace(6, "nós fé", closed: true), .init(delete: 6, insert: "ós vc "), "line, chosen: the word before")
    line.takeSpace()
    checkEqual(String(line.typed), "nós fé ", "line, chosen: the PC has the space")
    checkEqual(String(line.shown), "nós vc ", "line, chosen: and shows one")
    line.takeSpace()
    line.append("x")
    checkEqual(String(line.shown), "nós vc x", "line, chosen: taken once")
    checkEqual(line.replace(2, ""), nil, "line, chosen: never left open to more letters")
    var typed = PCLine()
    typed.append("fe")
    check(typed.choose(Array("vc"), over: 2), "line, chosen: again")
    var whole = typed
    checkEqual(whole.replace(2, "fé ", space: true), .init(delete: 0, insert: ""), "line, chosen: retyped with the space")
    checkEqual(String(whole.typed), "fé ", "line, chosen: which the PC has then")
    checkEqual(whole.spaced, false, "line, chosen: no other")
    checkEqual(typed.replace(2, "fé", space: true), nil, "line, chosen: the space answered with none")
    typed.dropSpace()
    checkEqual(typed.replace(2, "fé"), nil, "line, chosen: open, its space gone")
    checkEqual(typed.replace(2, "fé", closed: true), .init(delete: 0, insert: ""), "line, chosen: closed by what comes next")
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

/// Words chosen or not, then marks, spaces, backspaces and Shift at any moment, whoever reads the keys answering and
/// reading them all again whenever: every word chosen as it showed, every mark and space exactly where it was typed.
private func testChoicesAndMarksAtRandom() {
    var hand = Hand(seed: 0x3A5CE)
    let words = ["obrigado", "pela", "ajuda", "fé", "você", "trabalho", "nos"]
    var taken = 0, tight = 0
    for round in 0..<160 {
        let online = round % 2 == 0
        let (worker, _, engine) = localEngine(words)
        let rig = Rig(online: online, fullAccess: online, local: online ? nil : engine)
        let core = SlowCore(rig)
        func answer() {
            guard online else {
                worker.runNext()
                return
            }
            if hand.next() < 0.15 { core.readAgain(&hand) }
            core.step(&hand)
        }
        func tap(_ key: TypedKey) {
            rig.tap(key)
            while hand.next() < 0.5 { answer() }
        }
        // what the field must hold: words by their columns, or as chosen, and everything between them as it is
        var wanted: [(typed: [UInt8], chosen: String?, after: String)] = []
        // what ends the PC's line: a mark it has no key for, or one in place of a space it was told of
        var ends = 0
        for _ in 0..<20 {
            var typed = columns(words[hand.below(words.count)])
            if typed.count > 3, hand.next() < 0.3 { typed = hand.slip(TypoCorrector.Slip.allCases[hand.below(4)], in: typed) ?? typed }
            for key in typed {
                rig.touch([key], at: hand.next() < 0.5 ? [hand.next() - 0.5] : [], hand: &hand)
                while hand.next() < 0.6 { answer() }
            }
            let (mark, markKey) = tightMarks[hand.below(tightMarks.count)]
            let foreign = mark == ":" || mark == ";"
            let options = rig.session.suggestions
            guard hand.next() < 0.7, !options.isEmpty else {
                tap(.space)
                let marked = hand.next() < 0.3
                if marked {
                    // the person's own space stays before the mark
                    tap(markKey)
                    tap(.space)
                    ends += foreign ? 1 : 0
                }
                wanted.append((typed, nil, marked ? " \(mark) " : " "))
                continue
            }
            let index = hand.below(options.count)
            rig.choose(index)
            taken += 1
            while hand.next() < 0.5 { answer() }
            var after = " "
            let shifts = hand.next() < 0.2
            if shifts {
                rig.session.shiftDown(PCKey.leftShift)
                rig.session.shiftUp(PCKey.leftShift)
                rig.session.shiftDown(PCKey.leftShift)
                rig.session.shiftUp(PCKey.leftShift)
            }
            switch hand.below(5) {
            case 0, 1:
                tap(markKey)
                tap(.space)
                after = mark + " "
                tight += 1
                ends += foreign || shifts ? 1 : 0
            case 2:
                tap(.space)
                tap(markKey)
                tap(.space)
                after = "  \(mark) "
                ends += foreign ? 1 : 0
            default:
                break
            }
            wanted.append((typed, options[index], after))
        }
        rig.tap(.symbol("1", code: 18, shift: false))
        if online { while core.step(&hand) {} } else { worker.runAll() }
        let name = "choices, \(online ? "PC" : "iPhone"), round \(round)"
        checkEqual(rig.session.pendingCount, 0, "\(name): every key answered")
        check(rig.session.localSettled, "\(name): every key read")
        var text = Substring(rig.host.text)
        for (n, want) in wanted.enumerated() {
            let word = String(text.prefix(while: \.isLetter))
            text = text.dropFirst(word.count)
            if let chosen = want.chosen {
                checkEqual(word, chosen, "\(name), word \(n): as chosen (\(rig.host.text))")
            } else if columns(word) != want.typed {
                checkEqual(columns(word).isEmpty, false, "\(name), word \(n): there (\(rig.host.text))")
                check(abs(word.count - want.typed.count) <= 1, "\(name), word \(n): \(word) as typed or as corrected")
            }
            checkEqual(String(text.prefix(want.after.count)), want.after, "\(name), word \(n): what follows it (\(rig.host.text))")
            text = text.dropFirst(want.after.count)
        }
        checkEqual(String(text), "1", "\(name): the last key last")
        if online { checkEqual(core.breaks, 1 + ends, "\(name): nothing else ends the PC's line") }
    }
    check(taken > 800 && tight > 300, "choices: \(taken) taken, \(tight) with a mark next")
}

/// How the words of the measure are typed: right, with the typo test's slips (the same hand), or by a simulated thumb whose
/// touches fall `spread` columns around the middle of the one aimed at. `told`: the keyboard knows where across the column
/// each fell; for the first two that is simulated too, 0.2 columns.
struct Typing {
    enum Keys {
        case right, slips, thumb(Double)
    }
    let name: String
    let keys: Keys
    let told: Bool
    private var hand = Hand(seed: 0x7E57)
    private var thumb: Thumb

    init(_ name: String, _ keys: Keys, told: Bool) {
        self.name = name + (told ? ", with the place" : "")
        self.keys = keys
        self.told = told
        if case let .thumb(spread) = keys {
            thumb = Thumb(spread: spread, seed: 0x7078)
        } else {
            thumb = Thumb(spread: 0.2, seed: 0x7E57)
        }
    }

    /// Types the word `index` of its line; true if its keys are not those meant.
    mutating func type(_ word: String, at index: Int, on rig: Rig) -> Bool {
        let meant = columns(word)
        var typed = meant
        var touches: [Double?] = []
        switch keys {
        case .thumb:
            (typed, touches) = thumb.type(meant)
        case .right, .slips:
            var slips = false
            if case .slips = keys { slips = true }
            typed = hand.typed(word, at: index, slips: slips).keys
            touches = thumb.touches(for: typed, meant: meant)
        }
        rig.touch(typed, at: told ? touches : [], hand: &hand)
        return typed != meant
    }
}

/// What a line typed with the options on show came to.
struct Suggested {
    /// `slipped`: words typed with other keys than theirs; `first` and `three`: words that were the reading, or among the
    /// options, as their last key was read; `right`: words the line ends with as meant, `fixed` those of them typed with
    /// other keys.
    var words = 0, slipped = 0, first = 0, three = 0, threeSlipped = 0, touched = 0, right = 0, fixed = 0
    /// Words before one chosen that this made right, or wrong.
    var healed = 0, harmed = 0

    static func + (a: Suggested, b: Suggested) -> Suggested {
        Suggested(words: a.words + b.words, slipped: a.slipped + b.slipped, first: a.first + b.first, three: a.three + b.three,
                  threeSlipped: a.threeSlipped + b.threeSlipped, touched: a.touched + b.touched, right: a.right + b.right,
                  fixed: a.fixed + b.fixed, healed: a.healed + b.healed, harmed: a.harmed + b.harmed)
    }
}

/// Types `lines` with the same thumb, each on the keyboard `rig` makes for it, whose decoders all run on `worker`;
/// `chooses`: the word meant is touched whenever it is an option and not the reading.
func measureSuggestions(_ lines: [[String]], _ how: Typing, chooses: Bool, worker: ManualWorker, rig make: (Int) -> Rig) -> [Suggested] {
    func split(_ text: String) -> [String] { text.split(whereSeparator: \.isWhitespace).map(String.init) }
    var typing = how
    return lines.indices.map { number in
        let line = lines[number], rig = make(number)
        var result = Suggested(), chosen: [Int] = [], slips: [Int] = []
        for (index, word) in line.enumerated() {
            let slip = typing.type(word, at: index, on: rig)
            worker.runAll()
            let shown = rig.session.suggestions
            result.words += 1
            result.slipped += slip ? 1 : 0
            if slip { slips.append(index) }
            // too many keys are no word: no options
            check(word.count >= TypoCorrector.lengths.upperBound || shown.first.map { rig.host.text.hasSuffix($0) } ?? false,
                  "tiny suggestions: the reading first (\(shown), \(rig.host.text))")
            if shown.first == word { result.first += 1 }
            if shown.contains(word) {
                result.three += 1
                result.threeSlipped += slip ? 1 : 0
            }
            let before = split(rig.host.text)
            if chooses, shown.first != word, rig.choose(word) {
                result.touched += 1
                chosen.append(index)
                worker.runAll()
                let after = split(rig.host.text)
                for at in 0..<min(index, before.count, after.count) where before[at] != after[at] {
                    if after[at] == line[at] { result.healed += 1 }
                    if before[at] == line[at] { result.harmed += 1 }
                }
            } else {
                rig.tap(index + 1 == line.count ? .enter : .space)
                worker.runAll()
            }
        }
        let read = split(rig.host.text)
        checkEqual(read.count, line.count, "tiny suggestions: no word glued or cut (\(rig.host.text))")
        guard read.count == line.count else { return result }
        result.right = zip(read, line).filter { $0 == $1 }.count
        result.fixed = slips.filter { read[$0] == line[$0] }.count
        for index in chosen { checkEqual(read[index], line[index], "tiny suggestions: a word chosen stays to the end") }
        return result
    }
}

/// The real decoder over the public tweets of the typo test, the same thumb and slips (TypoTests.swift) and a simulated one
/// (TouchTests.swift), with and without the place of the touches: the words right when no option is touched, how often the
/// word meant is among the options as its last key is read, how the line ends when a person touches it there, what that
/// does to the words before it, and what the options cost.
func testSuggestionsWithTheModel(engine: (DecodeWorker) -> LocalEngine) {
    let tweets = publicTweets()
    check(tweets.count == 60, "tiny suggestions: the tweets")
    func measure(_ how: Typing, chooses: Bool) -> Suggested {
        let worker = ManualWorker()
        let shared = engine(worker)
        return measureSuggestions(tweets, how, chooses: chooses, worker: worker) { _ in
            Rig(online: false, fullAccess: false, local: shared, mode: .local)
        }.reduce(Suggested(), +)
    }
    func percent(_ a: Int, _ b: Int) -> Double { 100 * Double(a) / Double(max(1, b)) }
    let environment = ProcessInfo.processInfo.environment
    let spreads = (environment["NAIMER_TOUCH_SPREADS"] ?? "0.25").split(separator: ",").compactMap { Double($0) }
    var kinds: [(String, Typing.Keys)] = [("typed right", .right), ("a slip in some", .slips)]
    for spread in spreads { kinds.append(("SIMULATED thumb, error of \(spread) columns", .thumb(spread))) }
    for (name, keys) in kinds {
        var three: [Int] = []
        for told in [false, true] {
            let typing = Typing(name, keys, told: told)
            let left = measure(typing, chooses: false), chose = measure(typing, chooses: true)
            let words = chose.words
            print("tiny suggestions, \(typing.name): " + String(
                format: "%d words, %d with other keys; no option touched: %.1f%% end right; the word meant first in %.1f%%, among "
                    + "the options in %.1f%% (%d of those with other keys)", words, chose.slipped, percent(left.right, words),
                percent(chose.first, words), percent(chose.three, words), chose.threeSlipped)
                + String(format: "; touched there when not first (%d): %.1f%% end right, words before made right %d, wrong %d",
                         chose.touched, percent(chose.right, words), chose.healed, chose.harmed))
            check(chose.three > chose.first, "tiny suggestions, \(typing.name): they add to the reading")
            check(chose.right > left.right, "tiny suggestions, \(typing.name): touching them helps")
            three.append(chose.three)
        }
        if case let .thumb(spread) = keys, spread >= 0.2 {
            check(three[1] > three[0], "tiny suggestions, \(name): the place of the touches offers more")
        }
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
