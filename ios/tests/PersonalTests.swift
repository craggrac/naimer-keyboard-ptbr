// Tests of the person's own counts (tiny/TinyCounts.swift, Keyboard/PersonalWords.swift) on the made-up ones that
// ios/tests/personal_test.py writes: someone who writes vc and blz, says "vê se" too and uses a word no list has.
import Foundation

func testPersonalWords(counts url: URL, index: WordIndex) {
    guard let data = try? Data(contentsOf: url), let counts = try? TinyCounts(data: data) else {
        check(false, "personal: the counts of ios/tests/personal_test.py load")
        return
    }
    checkEqual(Array(counts.words.prefix(2)), ["<s>", "</s>"], "personal: a line's start and end first")
    check(counts.words.contains("vc") && counts.words.contains("zorbex"), "personal: the words")
    check(counts.pairs.count > 0 && counts.triples.count > 0, "personal: the runs")

    // a file cut anywhere, or of something else, is refused and nothing more
    for end in 0..<data.count { check((try? TinyCounts(data: data[..<end])) == nil, "personal: cut at \(end), refused") }
    var hand = Hand(seed: 0xBAD)
    for _ in 0..<2_000 {
        var broken = data
        for _ in 0..<3 { broken[hand.below(broken.count)] = UInt8(hand.below(256)) }
        _ = (try? TinyCounts(data: broken)).map(PersonalWords.init)
    }

    let plain = TypoCorrector(index: index)
    let mine = TypoCorrector(index: index, personal: PersonalWords(counts))
    func corrected(_ typed: String, _ corrector: TypoCorrector) -> String? {
        corrector.correction(for: columns(typed), after: "", context: nil, reread: true)?.word
    }
    checkEqual(corrected("zorrbex", plain), nil, "personal: a word no list has is not known without the counts")
    checkEqual(corrected("zorrbex", mine), "zorbex", "personal: with them a slip in it is corrected")
    checkEqual(corrected("zorbex", mine), nil, "personal: and typed right it stays")
    checkEqual(corrected("obirgado", mine), "obrigado", "personal: the public words are corrected as before")
    // offered: the person's words first, the others as they were
    checkEqual(mine.alternatives(for: "fé").prefix(2).sorted(), ["vc", "vê"], "personal: their words offered first")
    checkEqual(mine.alternatives(for: "boa").first, "blz", "personal: blz before the public words of its keys")
    checkEqual(Set(mine.alternatives(for: "fé", limit: 50)).subtracting(plain.alternatives(for: "fé", limit: 50)), [],
               "personal: nothing else changes in what is offered")
    for word in ["viação", "teclado", "obrugado"] {
        checkEqual(Set(mine.alternatives(for: word, limit: 50)), Set(plain.alternatives(for: word, limit: 50)),
                   "personal: \(word): the same words offered")
    }
    testPersonalSuggestions(PersonalWords(counts), plain, mine)
}

/// The options while a word is typed: their words offered and put in order by their use, first of those with the same keys.
private func testPersonalSuggestions(_ words: PersonalWords, _ plain: TypoCorrector, _ mine: TypoCorrector) {
    func options(_ reading: String, _ corrector: TypoCorrector, keys: [UInt8]? = nil, touches: [Double?] = [],
                 chosen: String? = nil) -> [String] {
        corrector.suggestions(for: reading, typed: keys ?? columns(reading), touches: touches, after: "", context: nil, chosen: chosen)
    }
    checkEqual(options("fé", mine), ["fé", "vc", "vê"], "personal, options: their two words with these keys, the most used first")
    checkEqual(options("Fé", mine), ["Fé", "Vc", "Vê"], "personal, options: in the word's case")
    checkEqual(options("boa", mine).dropFirst().first, "blz", "personal, options: blz before the public words of its keys")
    checkEqual(options("fé", mine, chosen: "ré").prefix(3), ["fé", "ré", "vc"], "personal, options: one chosen by hand before theirs")
    // a word no list has: with its own keys, one slip away, two at the edges
    let zorbex = columns("zorbex")
    let letters = zorbex.map { NaimerColumns.columnLetters[Int($0) - 48][0] }.joined()
    checkEqual(options(letters, mine), [letters, "zorbex"], "personal, options: a word only they use")
    checkEqual(options(letters, plain), [letters], "personal, options: unknown without the counts")
    checkEqual(options("zorrbex", mine).dropFirst().first, "zorbex", "personal, options: one slip away")
    check(!options("zorrbex", plain).contains("zorbex"), "personal, options: which nobody else has")
    var beside = zorbex, touches = [Double?](repeating: 0, count: zorbex.count)
    beside[1] -= 1
    beside[3] += 1
    touches[1] = 0.45
    touches[3] = -0.45
    let other = beside.map { NaimerColumns.columnLetters[Int($0) - 48][0] }.joined()
    check(!options(other, mine).contains("zorbex"), "personal, options: two slips, the touches not known")
    checkEqual(options(other, mine, touches: touches).dropFirst().first, "zorbex", "personal, options: two keys touched at the edge")
    checkEqual(mine.correction(for: beside, touches: touches, after: "", context: nil, reread: true)?.word, "zorbex",
               "personal, touches: which the corrector takes for it too")
    checkEqual(mine.correction(for: zorbex, touches: Array(repeating: 0.2, count: zorbex.count), after: "", context: nil,
                               reread: true)?.word, nil, "personal, touches: their word touched right stays")
    check(mine.knows(zorbex) && !plain.knows(zorbex), "personal, options: their word is one people write")

    // any keys, the ones they use and random ones, touched anywhere: the reading first, three at most, none twice, and no
    // public word before one of theirs with the same keys
    var hand = Hand(seed: 0x0B11), theirs = 0, moved = 0
    let used = ["fé", "boa", "zorbex", "nos", "e", "esta", "de", "pra", "voce", "ja", "so", "ta", "mais", "por"].map(columns)
    for n in 0..<3000 {
        let typed = n < 400 ? used[n % used.count] : (0..<(1 + hand.below(8))).map { _ in 48 + UInt8(hand.below(10)) }
        let reading = typed.map { key -> String in
            let column = NaimerColumns.columnLetters[Int(key) - 48]
            return column[hand.below(column.count)]
        }.joined()
        let touches: [Double?] = n % 2 == 0 ? [] : typed.map { _ in hand.next() - 0.5 }
        let shown = options(reading, mine, touches: touches)
        check(shown.first == reading && shown.count <= 3 && Set(shown).count == shown.count, "personal, options: \(reading): \(shown)")
        let own = words.words(typed).map(\.word).filter { $0 != reading }
        let same = shown.dropFirst().filter { columns($0) == typed }
        let before = options(reading, plain, touches: touches).dropFirst().filter { columns($0) == typed }
        if !own.isEmpty, !same.isEmpty {
            theirs += 1
            moved += same.first == before.first ? 0 : 1
        }
        check(same.prefix(own.count).allSatisfy(own.contains), "personal, options: \(reading): theirs first (\(shown))")
        if own.isEmpty {
            checkEqual(Array(before.prefix(same.count)), same, "personal, options: \(reading): the public words with these keys as they were")
        }
    }
    check(theirs > 300 && moved > 50, "personal, options: \(theirs) with a word of theirs, \(moved) of them first only by the counts")
}

/// The same with the weights: the person's words read first, the context still choosing, what is picked by hand above all.
func testPersonalWordsWithTheModel(counts url: URL, model: URL) {
    do {
        let counts = try TinyCounts(url: url)
        let plain = try LocalEngine.decoder(at: model)
        let mine = try LocalEngine.decoder(at: model, counts: counts)
        func read(_ text: String, _ decoder: TinyDecoder, context: String = "", personal: [String] = []) -> String {
            decoder.decode(String(text.map { LocalRun.key(for: $0) ?? $0 }), context: context, personal: personal)
        }
        checkEqual(read("blz vc pode ir", mine), "blz vc pode ir", "personal: read as the person writes")
        checkEqual(read("agora vê se funciona", mine), "agora vê se funciona", "personal: the same keys, another word after them")
        checkEqual(read("roda o zorbex", mine), "roda o zorbex", "personal: a word only they use")
        check(read("roda o zorbex", plain) != "roda o zorbex", "personal: not without the counts")
        checkEqual(read("com fé em deus", mine), "com fé em deus", "personal: a word they never wrote, where it belongs")
        for picked in ["fé", "vê", "boa", "viadão", "qorbex"] {
            checkEqual(read(picked, mine, personal: ["teste", picked]), picked, "personal: \(picked) picked by hand comes first")
        }
        checkEqual(read("roda o zorbex", mine, personal: ["qorbix", "viadão"]), "roda o zorbex",
                   "personal: words of the counts and of the phrases kept apart")
        checkEqual(read("Vc, 12?", mine), "Vc, 12?", "personal: capitals, marks and digits as typed")

        // through the session: a pick stays exactly, and the backspace that takes a correction back
        let worker = ManualWorker()
        let engine = LocalEngine(worker: worker, loadContext: { try TinyWordContext(modelURL: model) },
                                 load: { mine })
        let corrector = realIndex.map { TypoCorrector(index: $0, personal: PersonalWords(counts)) }
        var hand = Hand(seed: 0xFE)
        let rig = Rig(online: false, fullAccess: false, local: engine, mode: .local, corrector: corrector)
        rig.touch("vc", hand: &hand)
        worker.runAll()
        checkEqual(rig.host.text, "vc", "personal: vc read")
        rig.select("vc")
        rig.session.pick("fé")
        rig.host.placeCursor(rig.host.text.count)
        rig.scheduler.advance(0.2)
        rig.session.hostChanged()
        rig.tap(.space)
        rig.touch("vc", hand: &hand)
        worker.runAll()
        checkEqual(rig.host.text, "fé fé", "personal: the word picked, again for the same keys")
        let other = Rig(online: false, fullAccess: false, local: engine, mode: .local, corrector: corrector)
        other.touch("roda o zorrbex", hand: &hand)
        worker.runAll()
        let typed = other.host.text
        other.tap(.space)
        worker.runAll()
        checkEqual(other.host.text, "roda o zorbex ", "personal: a slip in their own word corrected")
        other.tap(.delete)
        worker.runAll()
        checkEqual(other.host.text, typed + " ", "personal: backspace takes it back")
        // the options: a slip in their word, offered and chosen; the word after it does not change it
        let chooser = Rig(online: false, fullAccess: false, local: engine, mode: .local, corrector: corrector)
        chooser.touch("roda o zorrbex", hand: &hand)
        worker.runAll()
        let index = chooser.session.suggestions.firstIndex(of: "zorbex")
        check(index != nil, "personal: their word among the options (\(chooser.session.suggestions))")
        chooser.session.holdSuggestion(index ?? 0)
        chooser.session.takeSuggestion()
        worker.runAll()
        checkEqual(chooser.host.text, "roda o zorbex ", "personal: chosen among the options")
        chooser.touch("agora", hand: &hand)
        worker.runAll()
        checkEqual(chooser.host.text, "roda o zorbex agora", "personal: and it stays")
        // ABC types itself
        other.session.enterExact()
        other.typeExact("fe vc")
        worker.runAll()
        checkEqual(other.host.text, typed + " fe vc", "personal: the normal keyboard types what is touched")
    } catch {
        check(false, "personal: \(error)")
    }
}
