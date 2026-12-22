// Tests of the typo corrector (TypoCorrector.swift, TypedText.swift) and of the session correcting as a word is closed:
// with the PC (a fake one), on the iPhone (a fake decoder by hand, then the real one when its weights are there). Slips
// are made by a seeded hand on words taken from the index or from public tweets, not from a list of known mistakes.
import Foundation

func columns(_ word: String) -> [UInt8] { Array((NaimerColumns.signature(for: word) ?? "").utf8) }

private func text(_ signature: [UInt8]) -> String { String(decoding: signature, as: UTF8.self) }

extension Hand {
    mutating func below(_ count: Int) -> Int { min(count - 1, Int(next() * Double(count))) }

    /// `typed` with one slip of the thumb of this kind somewhere, nil if it has no place for it there.
    mutating func slip(_ slip: TypoCorrector.Slip, in typed: [UInt8]) -> [UInt8]? {
        var out = typed
        let at = below(typed.count)
        switch slip {
        case .beside:
            let key = next() < 0.5 ? typed[at] - 1 : typed[at] + 1
            guard (48...57).contains(key) else { return nil }
            out[at] = key
        case .missed:
            out.remove(at: at)
        case .repeated:
            out.insert(typed[at], at: at)
        case .swapped:
            guard at + 1 < typed.count, typed[at] != typed[at + 1] else { return nil }
            out.swapAt(at, at + 1)
        }
        return out
    }

    /// The keys of `word`, the line's word `index`: with a slip in a third of the words of five letters or more. The same
    /// hand whatever is measured: the slip is made even when it is not typed.
    mutating func typed(_ word: String, at index: Int, slips: Bool) -> (keys: [UInt8], slipped: Bool) {
        let typed = columns(word)
        let kind = TypoCorrector.Slip.allCases[below(4)]
        let slip = slip(kind, in: typed)
        guard slips, index % 3 == 1, word.count >= 5, let slip else { return (typed, false) }
        return (slip, true)
    }
}

/// Public tweets kept out of the model's text (tools/ptbr/tweets-test.txt), 60 of them, as the words the columns type.
/// NAIMER_TYPO_LINES: another file of lines (its first line a comment), for a validation set apart from these tweets.
func publicTweets() -> [[String]] {
    let path = ProcessInfo.processInfo.environment["NAIMER_TYPO_LINES"].map { URL(fileURLWithPath: $0) }
        ?? repoRoot.appendingPathComponent("tools/ptbr/tweets-test.txt")
    let file: String = (try? String(contentsOf: path, encoding: .utf8)) ?? ""
    let sentences: [[String]] = file.split(separator: "\n").dropFirst().map { (line: Substring) -> [String] in
        let words: [String] = line.split(separator: " ").map { (token: Substring) -> String in
            token.lowercased().filter(\.isLetter)
        }
        return words.filter { NaimerColumns.signature(for: $0)?.count == $0.count }
    }
    return Array(sentences.filter { $0.count >= 4 }.prefix(60))
}

extension Rig {
    /// Touches the columns of a signature, any letter of each, `touches` across them (empty: not known).
    func touch(_ signature: [UInt8], at touches: [Double?] = [], hand: inout Hand) {
        for (i, key) in signature.enumerated() {
            let letters = NaimerColumns.columnLetters[Int(key) - 48]
            tap(.letter(letters[hand.below(letters.count)], column: Int(key) - 48, touch: touches.isEmpty ? nil : touches[i]))
        }
    }

    /// The PC reads the keys of a word one by one as the letters of `text`, as naimer-core does: each answer retypes
    /// the word so far.
    func typeOnPC(_ text: String) {
        for (count, character) in text.enumerated() {
            let column = NaimerColumns.column(for: character)!
            tap(.letter(NaimerColumns.columnLetters[column][0], column: column))
            pc.answer(lastKey, way: "edit", d: count, text: String(text.prefix(count + 1)))
        }
    }

    func passOnPC(_ key: TypedKey) {
        tap(key)
        pc.answer(lastKey, way: "pass")
    }
}

/// naimer-core as the phone hears it: it reads the keys in order and answers them some time later, letting them through,
/// retyping the word or the whole line, with any letters of their columns.
final class SlowCore {
    private let rig: Rig
    private var read = 0
    private var line: [Character] = []
    private var answers: [[String: Any]] = []
    private(set) var breaks = 0
    /// The marks and digits its other keys type, alone and with Shift.
    private static let marks: [UInt16: (Character, Character)] = [
        18: ("1", "!"), 29: ("0", ")"), 43: (",", "<"), 44: ("/", "?"), 47: (".", ">"),
    ]

    init(_ rig: Rig) { self.rig = rig }

    /// Reads the next message or gives the next answer; false when there is neither.
    @discardableResult
    func step(_ hand: inout Hand) -> Bool {
        if !answers.isEmpty, read == rig.sent.count || hand.next() < 0.5 {
            rig.pc.current?.receive(answers.removeFirst())
            return true
        }
        guard read < rig.sent.count else { return false }
        let message = rig.sent[read]
        read += 1
        switch message["t"] as? String {
        case "break":
            breaks += 1
            line = []
        case "key": answers.append(answer(message, &hand))
        default: break
        }
        return true
    }

    /// Reads its whole line otherwise, a later change behind the answers already on their way.
    func readAgain(_ hand: inout Hand) {
        guard !line.isEmpty else { return }
        for i in line.indices {
            guard let column = NaimerColumns.column(for: line[i]) else { continue }
            line[i] = NaimerColumns.columnLetters[column][hand.below(NaimerColumns.columnLetters[column].count)].first!
        }
        answers.append(["post": [line.count, String(line)]])
    }

    private func answer(_ key: [String: Any], _ hand: inout Hand) -> [String: Any] {
        let code = UInt16(JSONValue.int(key["code"]) ?? 0)
        let id = JSONValue.int(key["id"]) ?? 0
        func edit(from start: Int, then: Bool = false) -> [String: Any] {
            // its letters may change as it reads on, their columns never do
            let old = line.count
            for i in start..<line.count {
                guard let column = NaimerColumns.column(for: line[i]) else { continue }
                line[i] = NaimerColumns.columnLetters[column][hand.below(NaimerColumns.columnLetters[column].count)].first!
            }
            return ["id": id, "way": "edit", "d": old - start, "text": String(line[start...]), "then": then]
        }
        let word = (line.lastIndex { !$0.isLetter } ?? -1) + 1
        switch code {
        case PCKey.delete:
            if !line.isEmpty { line.removeLast() }
            return ["id": id, "way": "pass"]
        case PCKey.space, PCKey.enter:
            let closer: Character = code == PCKey.space ? " " : "\n"
            let out: [String: Any] = hand.next() < 0.5 ? ["id": id, "way": "pass"]
                : edit(from: hand.next() < 0.5 ? word : 0, then: true)
            line.append(closer)
            return out
        default:
            guard let column = NaimerColumns.pcCodes.firstIndex(of: code) else {
                let shifted = (JSONValue.int(key["mods"]) ?? 0) & 1 == 1
                line.append(Self.marks[code].map { shifted ? $0.1 : $0.0 } ?? "#")
                return ["id": id, "way": "pass"]
            }
            let start = hand.next() < 0.8 ? word : 0
            var out = edit(from: start)
            let letter = NaimerColumns.homeLetters[column]
            line += letter
            out["text"] = (out["text"] as? String ?? "") + letter
            return out
        }
    }
}

private let comma = TypedKey.symbol(",", code: 43, shift: false)
private let period = TypedKey.symbol(".", code: 47, shift: false)

/// A word trigram that has seen only these words, each this often after anything.
private final class FakeContext: WordContext {
    private let words: [String: Double]
    init(_ words: [String: Double]) { self.words = words }
    func following(_ line: String) -> (String) -> Double? { { self.words[$0] } }
}

/// A queue whose jobs run in order but whose answers reach the main thread late and in any order.
private final class LateWorker: DecodeWorker {
    private var answers: [() -> Void] = []

    func perform<T>(_ work: @escaping () -> T, done: @escaping (T) -> Void) {
        let result = work()
        answers.append { done(result) }
    }

    @discardableResult
    func giveOne(_ hand: inout Hand) -> Bool {
        guard !answers.isEmpty else { return false }
        answers.remove(at: hand.below(answers.count))()
        return true
    }
}

func testTypos(corrector: TypoCorrector) {
    testTypoSearch(corrector)
    testTypoDecisions(corrector)
    testClosedWords()
    testPCLine()
    testTyposWithThePC()
    testTyposOnTheIPhone()
    testSlipsTheDecoderReads(corrector)
    testCorrectionsLate()
    testBackspaceBeforeTheAnswer()
    testWhatIsOfferedForACorrection()
    testChatSpellingsOffered(corrector)
    testChosenWordsStay()
}

/// The words one slip away are exactly those a reading of the whole list finds, and finding them is quick.
private func testTypoSearch(_ corrector: TypoCorrector) {
    let path = repoRoot.appendingPathComponent("decoder/lang/pt/words-casual.tsv")
    guard let list = try? String(contentsOf: path, encoding: .utf8) else { return check(false, "typos: no word list") }
    let words = list.split(separator: "\n").filter { !$0.hasPrefix("#") }.compactMap { $0.split(separator: "\t").first.map(String.init) }
    let common = words.prefix(20_000).filter { $0.count >= 4 && NaimerColumns.signature(for: $0)?.count == $0.count && !$0.contains("-") }
    var bySignature: [[UInt8]: Set<String>] = [:]
    for word in Set(words) {
        guard let signature = NaimerColumns.signature(for: word) else { continue }
        for entry in corrector.index.entries(Array(signature.utf8)) where entry.count >= TypoCorrector.commonEnough {
            bySignature[Array(signature.utf8), default: []].insert(entry.word)
        }
    }
    /// One slip away, by the definition: what each slip makes of `meant` read against `typed`.
    func isSlip(_ typed: [UInt8], of meant: [UInt8]) -> Bool {
        if typed.count == meant.count {
            let wrong = typed.indices.filter { typed[$0] != meant[$0] }
            if wrong.count == 1 { return abs(Int(typed[wrong[0]]) - Int(meant[wrong[0]])) == 1 }
            return wrong.count == 2 && wrong[1] == wrong[0] + 1 && typed[wrong[0]] == meant[wrong[1]]
                && typed[wrong[1]] == meant[wrong[0]]
        }
        let (long, short) = typed.count > meant.count ? (typed, meant) : (meant, typed)
        guard long.count == short.count + 1 else { return false }
        return long.indices.contains { at in
            var less = long
            less.remove(at: at)
            return less == short && (long.count == meant.count || at > 0 && long[at - 1] == long[at])
        }
    }
    var hand = Hand(seed: 0x51105)
    var tried = 0, longest = 0.0, total = 0.0
    while tried < 24 {
        let slip = TypoCorrector.Slip.allCases[tried % 4]
        let meant = columns(common[hand.below(common.count)])
        guard let typed = hand.slip(slip, in: meant) else { continue }
        tried += 1
        let start = DispatchTime.now().uptimeNanoseconds
        let found = corrector.neighbours(typed, atLeast: TypoCorrector.commonEnough)
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        longest = max(longest, ms)
        total += ms
        checkEqual(found.count, Set(found.map(\.word)).count, "typos: each word once for \(text(typed))")
        var wanted: Set<String> = []
        for (signature, words) in bySignature where abs(signature.count - typed.count) <= 1 && isSlip(typed, of: signature) {
            wanted.formUnion(words)
        }
        checkEqual(Set(found.map(\.word)), wanted, "typos: the words one slip away from \(text(typed)) (\(slip) in \(text(meant)))")
    }
    print("typos: " + String(format: "%.3f ms to find the words one slip away, %.3f at most", total / Double(tried), longest))
}

private func testTypoDecisions(_ corrector: TypoCorrector) {
    func corrected(_ typed: String, after line: String = "") -> String? {
        corrector.correction(for: columns(typed), after: line, context: nil, reread: false)?.word
    }
    checkEqual(corrected("obrugado"), "obrigado", "typos: the column beside")
    checkEqual(corrected("obrigdo"), "obrigado", "typos: a key missed")
    checkEqual(corrected("obrrigado"), "obrigado", "typos: a key twice")
    checkEqual(corrected("obirgado"), "obrigado", "typos: two keys swapped")
    // a key beside its own looks like elias drawn out, but coisas is far likelier; a word people do draw out stays
    checkEqual(corrected("coiaas"), "coisas", "typos: not taken for a rarer word drawn out")
    checkEqual(corrected("testee"), nil, "typos: testee may be drawn out on purpose")
    // the counts tell a slip of the list itself from its word even where the trigram, which has seen it too, is less sure
    let floor = FakeContext(["obrigado": 1e-5, "obirgado": 1.6e-10])
    checkEqual(corrector.correction(for: columns("obirgado"), after: "oi ", context: floor, reread: true)?.word, "obrigado",
               "typos: a slip the list has, after words that say little")
    // o tecldo: the word that keeps every key typed (teclado) is not buried by one that changes a key (tecido) because
    // the trigram has seen only that one there; neither is sure, and the one that keeps the keys is offered first
    let after = FakeContext(["tecido": 1e-3, "teclado": 1e-7])
    for reread in [true, false] {
        checkEqual(corrector.correction(for: columns("tecldo"), after: "o ", context: after, reread: reread)?.word, nil,
                   "typos: a key missed inside against the column beside")
    }
    checkEqual(Array(corrector.alternatives(for: "tecldo").prefix(2)), ["teclado", "tecido"], "typos: offered in that order")
    // the same for any word: one missing a key inside is never written as a word with a key changed that is not far
    // commoner, whatever the words before say
    var hand = Hand(seed: 0x7EC1D0), rivals = 0, written = 0
    let words = ((try? String(contentsOf: repoRoot.appendingPathComponent("decoder/lang/pt/words-casual.tsv"), encoding: .utf8)) ?? "")
        .split(separator: "\n").dropFirst(3).prefix(20_000).map { String($0.split(separator: "\t")[0]) }
        .filter { $0.count >= 6 && NaimerColumns.signature(for: $0)?.count == $0.count && !$0.contains("-") }
    for _ in 0..<3000 {
        let meant = columns(words[hand.below(words.count)])
        var typed = meant
        typed.remove(at: 1 + hand.below(meant.count - 2))
        let near = corrector.neighbours(typed, atLeast: TypoCorrector.commonEnough)
        guard typed.first == meant.first, typed.last == meant.last, let beside = near.filter({ $0.slip == .beside }).max(by: { $0.count < $1.count }),
              let kept = near.first(where: { $0.signature == meant }) else { continue }
        rivals += 1
        // the words before are all for the changed key
        let context = FakeContext([beside.word: 1e-2, kept.word: 1e-9])
        guard corrector.correction(for: typed, after: "", context: context, reread: true)?.word == beside.word else { continue }
        written += 1
        check(beside.count > 12 * kept.count, "typos: \(text(typed)): \(beside.word) written over \(kept.word), which keeps every key")
    }
    check(rivals > 100 && written > 0 && written < rivals, "typos: such pairs met (\(rivals), \(written) far commoner)")
    // what is written like that on purpose
    for word in ["obrigado", "você", "vamo", "bagulho", "daora", "rolê", "kkkkk", "kkkkkkkkk", "hahaha", "hahahaha", "rsrsrs",
                 "nãoo", "siim", "simm", "amooo", "muuuito", "queroo", "blz", "tmj", "pprt", "wesley", "uber", "slc", "obgd", "pfvr", "tlgd", "vamo", "vish"] {
        checkEqual(corrected(word), nil, "typos: \(word) stays")
    }
    // each of the 1,500 commonest words stays as it is typed
    var changed: [String] = []
    let list = (try? String(contentsOf: repoRoot.appendingPathComponent("decoder/lang/pt/words-casual.tsv"), encoding: .utf8)) ?? ""
    for line in list.split(separator: "\n").dropFirst(3).prefix(1500) {
        let word = String(line.split(separator: "\t")[0])
        if let other = corrected(word) { changed.append("\(word) → \(other)") }
    }
    checkEqual(changed, [], "typos: no common word is changed")

    // a selected word is offered what it may have been meant to be: first if nobody writes it, after its own keys' words
    // if people do
    let offered = corrector.alternatives(for: "obirgado")
    checkEqual(offered.first, "obrigado", "typos: offered first for a word nobody writes")
    checkEqual(corrector.alternatives(for: "viação").first, corrector.index.alternatives(for: "viação").first,
               "typos: the same keys first for a word people write")
    check(corrector.alternatives(for: "viação").count <= 8, "typos: no more than fit")
}

private func testClosedWords() {
    func word(_ text: String, from floor: Int = 0) -> String? {
        let text = Array(text)
        return ClosedWord(endOf: text, from: floor).map { String(text[$0.range]) }
    }
    for (line, want) in [("vou para csaa", "csaa"), ("oi,csaa", "csaa"), ("(csaa", "csaa"), ("csaa.", "csaa"), ("csaa...", "csaa"),
                         ("Csaa", "Csaa"), ("Oi. Csaa", "Csaa"), ("oi\nCsaa", "Csaa"), ("é? \"Csaa\"", "Csaa")] {
        checkEqual(word(line), want, "typos: the word \(line) ends with")
    }
    for line in ["", "oi ", "www.csaa", "http://csaa", "eu@csaa", "@csaa", "#csaa", "a/csaa", "19csaa", "csaa2", "x.com/?q=csaa",
                 "guarda-csaa", "d'csaa", "CSAA", "CSaa", "csAa", "fui com Csaa", "csaa.com", "a_csaa", "csaañ", "csaa😀"] {
        checkEqual(word(line), nil, "typos: no word to correct in \(line)")
    }
    checkEqual(word("vou csaa", from: 4), "csaa", "typos: a word typed since the line began")
    checkEqual(word("vou csaa", from: 5), nil, "typos: a word begun before it")
}

private func testPCLine() {
    func corrected() -> PCLine {
        var line = PCLine()
        line.append("oi esaa ")
        line.correct(count: 4, after: 1, to: Array("casa"))
        return line
    }
    var line = corrected()
    checkEqual(String(line.shown), "oi casa ", "typos: the field's line")
    checkEqual(String(line.typed), "oi esaa ", "typos: the PC's")
    checkEqual(line.replace(0, "n"), PCLine.Change(delete: 0, insert: "n"), "typos: a letter after it")
    checkEqual(line.replace(9, "oi dsaa no"), PCLine.Change(delete: 0, insert: "o"),
               "typos: the PC retypes its whole line, the word's letters otherwise: the correction stays")
    checkEqual(line.replace(10, "olá dsaa no"), PCLine.Change(delete: 9, insert: "lá casa no"),
               "typos: a longer word before it moves it")
    checkEqual(line.replace(7, "casas no"), PCLine.Change(delete: 3, insert: "s no"), "typos: other keys: as the PC says")
    check(!line.uncorrect(Array("casa")), "typos: no longer corrected")
    line = corrected()
    checkEqual(line.replace(1, ""), nil, "typos: not opened to more letters")
    checkEqual(line.replace(9, ""), nil, "typos: nor past the line")
    checkEqual(String(line.shown), "oi casa ", "typos: and nothing changed")
    check(line.uncorrect(Array("casa")) && line.shown == line.typed, "typos: as typed again")
}

private func testTyposWithThePC() {
    // closed by a space the PC lets through: corrected in the field, the PC told nothing; the keys on their way land
    // after it; backspace right after it takes it back, once and for all
    do {
        let rig = Rig()
        rig.typeOnPC("obirgado")
        checkEqual(rig.host.text, "obirgado", "typos, PC: nothing before the word is closed")
        let kinds = rig.kinds.filter { $0 != "key" && $0 != "up" }
        rig.passOnPC(.space)
        checkEqual(rig.host.text, "obrigado ", "typos, PC: corrected by the space")
        let keys = rig.pc.keys.count
        rig.tap(.delete)
        checkEqual(rig.host.text, "obirgado ", "typos, PC: backspace puts the word back, its space too")
        checkEqual(rig.pc.keys.count, keys, "typos, PC: with no key to the PC, whose line it is again")
        checkEqual(rig.kinds.filter { $0 != "key" && $0 != "up" }, kinds, "typos, PC: its line goes on")
        rig.tap(.delete)
        checkEqual(rig.pc.keys.count, keys + 1, "typos, PC: the next backspace is the PC's")
        rig.pc.answer(rig.lastKey, way: "pass")
        checkEqual(rig.host.text, "obirgado", "typos, PC: and deletes")
        rig.passOnPC(.space)
        rig.typeOnPC("obirgado")
        rig.passOnPC(.space)
        checkEqual(rig.host.text, "obirgado obirgado ", "typos, PC: never corrected again")
    }
    // the answer to the space retypes the word; keys typed before it came are answered against the PC's own line
    do {
        let rig = Rig()
        rig.typeOnPC("obrigdo")
        rig.tap(.space)
        rig.typeLetters("pel")
        let keys = Array(rig.pc.keys.suffix(4))
        rig.pc.answer(keys[0], way: "edit", d: 7, text: "obrigdo", then: true)
        checkEqual(rig.host.text, "obrigado ", "typos, PC in flight: corrected, one letter longer")
        rig.pc.answer(keys[1], way: "edit", d: 0, text: "p")
        rig.pc.answer(keys[2], way: "edit", d: 9, text: "obrigdo pe")
        rig.pc.answer(keys[3], way: "edit", d: 2, text: "pel")
        checkEqual(rig.host.text, "obrigado pel", "typos, PC in flight: every key in its place")
        rig.pc.current?.receive(["post": [11, "obrigdo pel"]])
        checkEqual(rig.host.text, "obrigado pel", "typos, PC: its later reading of the same keys does not undo it")
        rig.tap(.delete)
        rig.pc.answer(rig.lastKey, way: "pass")
        checkEqual(rig.host.text, "obrigado pe", "typos, PC: backspace after a letter only deletes it")
        for _ in 0..<2 {
            rig.tap(.delete)
            rig.pc.answer(rig.lastKey, way: "pass")
        }
        rig.passOnPC(comma)
        rig.tap(.delete)
        rig.pc.answer(rig.lastKey, way: "pass")
        checkEqual(rig.host.text, "obrigado ", "typos, PC: no correction to take back any more")
        let above = rig.sent("above").count
        rig.tap(.delete)
        rig.typeLetters("s")
        let last = Array(rig.pc.keys.suffix(2))
        rig.pc.answer(last[0], way: "pass")
        checkEqual(rig.host.text, "obrigados", "typos, PC: the word opened again: no key lost")
        checkEqual(rig.sent("above").count, above + 1, "typos, PC: and the PC reads the field")
        checkEqual(rig.sent("above").last?["before"] as? String, "obrigados", "typos, PC: as it is")
        rig.pc.answer(last[1], way: "edit", d: 1, text: "zz")
        checkEqual(rig.host.text, "obrigados", "typos, PC: the late answer is dropped")
    }
    // marks and return, and what the PC types whole
    do {
        let rig = Rig()
        rig.typeOnPC("obrugado")
        rig.passOnPC(comma)
        checkEqual(rig.host.text, "obrigado,", "typos, PC: closed by a comma")
        rig.passOnPC(.space)
        rig.typeOnPC("obrugado")
        rig.passOnPC(period)
        checkEqual(rig.host.text, "obrigado, obrugado.", "typos, PC: a period may go on into an address")
        rig.passOnPC(.enter)
        checkEqual(rig.host.text, "obrigado, obrigado.\n", "typos, PC: until the return")
        check(rig.host.inserts.last == "\n", "typos, PC: corrected before the return is typed")
        rig.tap(.delete)
        checkEqual(rig.host.text, "obrigado, obrugado.\n", "typos, PC: taken back after a return")
        rig.typeOnPC("obrrigado")
        rig.tap(.space)
        rig.pc.answer(rig.lastKey, way: "edit", d: 9, text: "obrrigado ")
        checkEqual(rig.host.text, "obrigado, obrugado.\nobrigado ", "typos, PC: a space the PC types itself")
        rig.typeOnPC("obirgado")
        rig.tap(.symbol(";", code: nil, shift: false))
        checkEqual(rig.host.text, "obrigado, obrugado.\nobrigado obrigado;", "typos, PC: closed by a mark typed here")
        checkEqual(rig.sent("above").last?["before"] as? String, rig.host.text, "typos, PC: which reads the corrected field")
        rig.tap(.delete)
        checkEqual(rig.host.text, "obrigado, obrugado.\nobrigado obirgado;", "typos, PC: taken back there too")
        checkEqual(rig.sent("above").last?["before"] as? String, rig.host.text, "typos, PC: which reads it again")
    }
    // left alone: names, initials, addresses, numbers, a word begun by hand, one corrected by hand
    do {
        let profile = LocalProfile()
        let rig = Rig(text: "site.", profile: profile)
        rig.typeOnPC("obirgado")
        rig.passOnPC(.space)
        checkEqual(rig.host.text, "site.obirgado ", "typos, PC: an address stays")
        for (index, character) in "Obirgado".enumerated() {
            if index == 0 { rig.session.shiftDown(PCKey.leftShift) }
            let column = NaimerColumns.column(for: Character(character.lowercased()))!
            rig.tap(.letter(NaimerColumns.columnLetters[column][0], column: column))
            if index == 0 { rig.session.shiftUp(PCKey.leftShift) }
            rig.pc.answer(rig.lastKey, way: "edit", d: 0, text: String(character))
        }
        rig.passOnPC(.space)
        checkEqual(rig.host.text, "site.obirgado Obirgado ", "typos, PC: a name stays")
        rig.host.set("ob")
        rig.scheduler.advance(0.2)
        rig.session.hostChanged()
        rig.typeOnPC("irgado")
        rig.passOnPC(.space)
        checkEqual(rig.host.text, "obirgado ", "typos, PC: a word begun in another line stays")
        rig.select("obirgado")
        if case let .alternatives(_, candidates) = rig.session.strip {
            checkEqual(candidates.first, "obrigado", "typos: and is offered its correction when selected")
        } else {
            check(false, "typos: alternatives")
        }
        rig.session.pick("obirgado")
        rig.host.placeCursor(rig.host.text.count)
        rig.scheduler.advance(0.2)
        rig.session.hostChanged()
        rig.typeOnPC("obirgado")
        rig.passOnPC(.space)
        checkEqual(rig.host.text, "obirgado obirgado ", "typos, PC: a word chosen by hand stays")
    }
    // another field, or the cursor moved, right after a correction: backspace is only a backspace
    do {
        let rig = Rig()
        rig.typeOnPC("obirgado")
        rig.passOnPC(.space)
        rig.host.document = UUID()
        rig.host.set("obrigado ")
        rig.scheduler.advance(0.2)
        rig.session.hostChanged()
        rig.tap(.delete)
        rig.pc.answer(rig.lastKey, way: "pass")
        checkEqual(rig.host.text, "obrigado", "typos, PC: nothing taken back in another field")
        rig.host.set("")
        rig.scheduler.advance(0.2)
        rig.session.hostChanged()
        rig.typeOnPC("obirgado")
        rig.tap(.space)
        rig.host.set("outra coisa")
        rig.pc.answer(rig.lastKey, way: "pass")
        checkEqual(rig.host.text, "outra coisa", "typos, PC: nor corrected in a field that changed")
        // the normal keyboard: every letter as typed
        rig.session.enterExact()
        rig.typeExact(" obirgado ")
        rig.tap(.delete)
        checkEqual(rig.host.text, "outra coisa obirgado", "typos: never on ABC")
    }
    // naimer-core's side played by hand, behind the thumb by a few keys, answering in any of its ways: every key typed is
    // in the field, in order, each word as typed or as corrected
    var hand = Hand(seed: 0x0C07E)
    var corrected = 0
    for round in 0..<80 {
        let rig = Rig()
        let core = SlowCore(rig)
        let deletes = round % 2 == 1
        var typed: [[UInt8]] = []
        for _ in 0..<25 {
            var word = columns(["obrigado", "pela", "ajuda", "preciso", "trabalho", "você"][hand.below(6)])
            if hand.next() < 0.6 { word = hand.slip(TypoCorrector.Slip.allCases[hand.below(4)], in: word) ?? word }
            typed.append(word)
            for key in word {
                rig.touch([key], hand: &hand)
                if hand.next() < 0.7 { core.step(&hand) }
            }
            if deletes, hand.next() < 0.4 {
                for _ in 0...hand.below(12) {
                    rig.tap(.delete)
                    if hand.next() < 0.7 { core.step(&hand) }
                }
            }
            rig.tap(hand.next() < 0.2 ? .enter : .space)
            if hand.next() < 0.7 { core.step(&hand) }
        }
        rig.tap(.symbol("1", code: 18, shift: false))
        while core.step(&hand) {}
        checkEqual(rig.session.pendingCount, 0, "typos, PC, round \(round): every key answered")
        check(rig.host.text.hasSuffix("1") && rig.host.text.filter { $0 == "1" }.count == 1,
              "typos, PC, round \(round): the last key last, once")
        if deletes { continue }
        let words = rig.host.text.dropLast().split(whereSeparator: \.isWhitespace).map { columns(String($0)) }
        checkEqual(words.count, typed.count, "typos, PC, round \(round): no word lost, glued or cut")
        for (word, typed) in zip(words, typed) where word != typed {
            corrected += 1
            checkEqual(rig.corrector?.correction(for: typed, after: "", context: nil, reread: false)?.signature, word,
                       "typos, PC, round \(round): \(text(typed)) as typed or as corrected")
        }
        checkEqual(core.breaks, 1, "typos, PC, round \(round): correcting never ends the PC's line")
    }
    check(corrected > 100, "typos, PC: slips corrected with keys on their way (\(corrected))")
    // a held backspace takes the correction back, then deletes
    do {
        let rig = Rig()
        rig.typeOnPC("obirgado")
        rig.passOnPC(.space)
        rig.session.press(.delete)
        rig.scheduler.advance(KeyboardSession.repeatDelay + 0.01)
        rig.pc.answer(rig.lastKey, way: "pass")
        rig.session.release(.delete)
        checkEqual(rig.host.text, "obirgado", "typos, PC: held")
    }
}

private func testTyposOnTheIPhone() {
    let words = ["obrigado", "pela", "ajuda"]
    do {
        let (worker, decoder, engine) = localEngine(words)
        let rig = Rig(online: false, fullAccess: false, local: engine)
        rig.typeLetters("obirgado")
        worker.runAll()
        let typed = rig.host.text
        checkEqual(typed.count, 8, "typos, iPhone: nothing before the word is closed")
        rig.typeLetters(" ")
        worker.runNext()
        checkEqual(rig.host.text, "obrigado ", "typos, iPhone: corrected with the decoder's answer")
        check(!rig.session.localSettled, "typos, iPhone: the run is read again")
        // a key while that reading runs
        rig.typeLetters("p")
        worker.runAll()
        checkEqual(decoder.calls.last?.keys, FakeDecoder.keys(of: "obrigado")! + " h", "typos, iPhone: with the keys meant")
        checkEqual(rig.host.text, "obrigado p", "typos, iPhone: no key lost")
        rig.tap(.delete)
        checkEqual(rig.host.text, "obrigado ", "typos, iPhone: backspace deletes the letter")
        rig.tap(.delete)
        checkEqual(rig.host.text, typed + " ", "typos, iPhone: then takes the correction back")
        worker.runAll()
        checkEqual(rig.host.text, typed + " ", "typos, iPhone: and the reading asked before it changes nothing")
        rig.tap(.delete)
        checkEqual(rig.host.text, typed, "typos, iPhone: the next one deletes")
        rig.typeLetters(" ")
        worker.runAll()
        checkEqual(rig.host.text, typed + " ", "typos, iPhone: never corrected again")
        checkEqual(rig.session.personal, [], "typos, iPhone: and nothing learned from it")
    }
    // a burst, the decoder slower than the thumb: words closed long before, each corrected in its place
    do {
        let (worker, _, engine) = localEngine(words)
        let rig = Rig(online: false, fullAccess: false, local: engine)
        rig.typeLetters("obrugado pela ajjuda obrigdo ")
        let count = rig.host.text.count
        worker.runAll()
        checkEqual(rig.host.text, "obrigado pela ajuda obrigado ", "typos, iPhone: a burst (\(count) keys)")
        check(rig.session.localSettled, "typos, iPhone: settled")
        rig.typeLetters("obrugado")
        rig.tap(.symbol("2", code: 19, shift: false))
        rig.tap(.space)
        worker.runAll()
        check(!rig.host.text.hasSuffix("obrigado2 "), "typos, iPhone: a word with a number stays (\(rig.host.text))")
    }
    // return: the last word is corrected and read before the line may be sent; the keys behind it wait
    for settled in [true, false] {
        let (worker, _, engine) = localEngine(words)
        let rig = Rig(online: false, fullAccess: false, local: engine)
        rig.typeLetters("obirgado")
        if settled { worker.runAll() }
        rig.tap(.enter)
        rig.typeLetters("pela")
        check(!rig.host.text.contains("\n"), "typos, iPhone: return waits")
        worker.runAll()
        checkEqual(rig.host.text, "obrigado\npela", "typos, iPhone: corrected before return (settled: \(settled))")
        for _ in 0..<4 { rig.tap(.delete) }
        rig.tap(.delete)
        check(rig.host.text.hasSuffix("\n") && !rig.host.text.hasPrefix("obrigado"), "typos, iPhone: taken back after return")
    }
    // too slow for return: it goes after the word as corrected, never later than the wait
    do {
        let (worker, _, engine) = localEngine(words)
        let rig = Rig(online: false, fullAccess: false, local: engine)
        rig.typeLetters("obirgado")
        worker.runAll()
        rig.tap(.enter)
        rig.scheduler.advance(KeyboardSession.answerWait + 0.01)
        checkEqual(rig.host.text, "obrigado\n", "typos, iPhone: return after the wait")
        worker.runAll()
        checkEqual(rig.host.text, "obrigado\n", "typos, iPhone: a late reading changes nothing")
    }
    // the field changed while the decoder read: nothing is corrected in it
    do {
        let (worker, _, engine) = localEngine(words)
        let rig = Rig(online: false, fullAccess: false, local: engine)
        rig.typeLetters("obirgado ")
        rig.host.document = UUID()
        rig.host.set("outro campo")
        worker.runAll()
        checkEqual(rig.host.text, "outro campo", "typos, iPhone: another field")
    }
    // an accented letter of the 123 plane is typed exactly: its word stays
    do {
        let (worker, _, engine) = localEngine(words)
        let rig = Rig(online: false, fullAccess: false, local: engine)
        rig.typeLetters("obirgad")
        rig.tap(.letter("ó", column: 8))
        rig.typeLetters(" ")
        worker.runAll()
        checkEqual(rig.host.text.suffix(2), "ó ", "typos, iPhone: a word with a letter typed exactly stays")
        checkEqual(rig.host.text.count, 9, "typos, iPhone: with its keys")
    }
    // a random hand typing, correcting, deleting and sending, the decoder answering whenever: the field is always the
    // run's, and no key is lost
    var hand = Hand(seed: 0xF1E1D)
    for round in 0..<60 {
        let (worker, _, engine) = localEngine(words)
        let rig = Rig(online: false, fullAccess: false, local: engine)
        var lines = 0
        for _ in 0..<60 {
            switch hand.below(12) {
            case 0...6:
                var typed = columns(words[hand.below(3)])
                if hand.next() < 0.5 {
                    typed = hand.slip(TypoCorrector.Slip.allCases[hand.below(4)], in: typed) ?? typed
                }
                rig.touch(typed, hand: &hand)
                rig.tap(.space)
            case 7: rig.tap(.delete)
            case 8:
                rig.tap(.enter)
                lines += 1
            default: worker.runNext()
            }
        }
        // the marker is typed last, exactly: it ends the field whatever was on its way
        rig.tap(.symbol("1", code: 18, shift: false))
        worker.runAll()
        check(rig.session.localSettled, "typos, iPhone, round \(round): settled")
        check(rig.host.text.hasSuffix("1"), "typos, iPhone, round \(round): the last key last (\(rig.host.text.suffix(20)))")
        checkEqual(rig.host.text.filter { $0 == "1" }.count, 1, "typos, iPhone, round \(round): once")
        check(rig.host.text.filter { $0 == "\n" }.count <= lines, "typos, iPhone, round \(round): no return twice")
    }
}

/// A decoder that reads slips itself: a word it is sure of is changed, any other stays as typed and what it may have been
/// is offered while it is open.
private func testSlipsTheDecoderReads(_ corrector: TypoCorrector) {
    func trusts(_ typed: String, _ word: String, _ margin: Double, touch: Double = 0) -> Bool {
        let edit = TinyDecoder.Edit(range: 0..<typed.count, keys: FakeDecoder.keys(of: word)!, text: word, margin: margin, touch: touch)
        return corrector.trusts(edit, for: columns(word), over: columns(typed))
    }
    // a key missed, a key beside: 7 as they are; one hit twice, two swapped: 3 less
    check(trusts("resident", "residente", 7) && !trusts("resident", "residente", 6.9), "slips: a key missed")
    check(trusts("calar", "falar", 7) && !trusts("calar", "falar", 6.9), "slips: a key beside")
    check(trusts("obrrigado", "obrigado", 4) && !trusts("obrrigado", "obrigado", 3.9), "slips: a key hit twice")
    check(trusts("obirgado", "obrigado", 4) && !trusts("obirgado", "obrigado", 3.9), "slips: two swapped")
    // where the key was touched: at the edge it says more, in the middle it says no
    check(trusts("calar", "falar", 6, touch: 0.5) && !trusts("calar", "falar", 10, touch: -2.3), "slips: the touch")
    // laughs and letters drawn out on purpose, however sure
    for (typed, word) in [("hahahahahha", "hahahahaha"), ("kkkkjkk", "kkkkkkk"), ("nãoo", "não"), ("caralhoo", "caralho"), ("siim", "sim")] {
        check(!trusts(typed, word, 50), "slips: \(typed) stays")
    }

    // typed on the iPhone, closed by a space or return: `margin` is how sure the decoder is of `meant`
    func type(_ typed: String, _ meant: String = "obrigado", margin: Double, closer: TypedKey,
              corrects: Bool = true) -> (Rig, FakeDecoder, ManualWorker) {
        let (worker, decoder, engine) = localEngine(["obrigado", "pela", "obirgado", "calar", "falar"])
        decoder.slips = [FakeDecoder.keys(of: typed)!: (meant, margin, 0)]
        let rig = Rig(online: false, fullAccess: false, local: engine, corrects: corrects)
        rig.typeLetters(typed)
        worker.runAll()
        checkEqual(rig.session.suggestions.contains(meant), corrects, "slips: \(typed), \(margin): offered while it is open")
        checkEqual(rig.session.suggestions.count <= TypoCorrector.suggested, true, "slips: no more than three")
        rig.tap(closer)
        worker.runAll()
        return (rig, decoder, worker)
    }
    let closers: [(key: TypedKey, text: String)] = [(.space, " "), (.enter, "\n")]
    for closer in closers {
        let (sure, _, worker) = type("obrigdo", margin: 9, closer: closer.key)
        checkEqual(sure.host.text, "obrigado" + closer.text, "slips: sure: written")
        sure.tap(.delete)
        worker.runAll()
        check(!sure.host.text.contains("obrigado"), "slips: backspace takes it back (\(sure.host.text))")
        checkEqual(columns(String(sure.host.text.filter(\.isLetter))), columns("obrigdo"), "slips: the keys as typed")
        // in doubt: written only if the typo corrector on its own reads the same
        let (both, _, _) = type("obirgado", margin: 0.1, closer: closer.key)
        checkEqual(both.host.text, "obrigado" + closer.text, "slips: in doubt, the corrector sure of the same")
        let (other, _, _) = type("obirgado", "obrigada", margin: 3.9, closer: closer.key)
        checkEqual(other.host.text, "obirgado" + closer.text, "slips: in doubt, the corrector sure of another: as typed")
        let (doubt, _, _) = type("calar", "falar", margin: 6.9, closer: closer.key)
        checkEqual(doubt.host.text, "calar" + closer.text, "slips: in doubt, the corrector sure of none: as typed")
        let (off, decoder, _) = type("obrigdo", margin: 9, closer: closer.key, corrects: false)
        checkEqual(columns(String(off.host.text.filter(\.isLetter))), columns("obrigdo"), "slips: correction off")
        check(decoder.asked.isEmpty, "slips: correction off: not asked for")
    }
    // the one in doubt, touched among the options; the person's keys kept after a backspace: not changed again
    do {
        let (worker, decoder, engine) = localEngine(["obrigado", "pela"])
        decoder.slips = [FakeDecoder.keys(of: "obrigdo")!: ("obrigado", 1, 0)]
        let rig = Rig(online: false, fullAccess: false, local: engine)
        rig.typeLetters("obrigdo")
        worker.runAll()
        check(rig.choose("obrigado"), "slips: in doubt, chosen by hand")
        rig.typeLetters("pela ")
        worker.runAll()
        checkEqual(rig.host.text, "obrigado pela ", "slips: and it stays")
        decoder.slips = [FakeDecoder.keys(of: "obrigdo")!: ("obrigado", 20, 0)]
        rig.typeLetters("obrigdo ")
        worker.runAll()
        rig.tap(.delete)
        worker.runAll()
        rig.typeLetters("pela obrigdo ")
        worker.runAll()
        checkEqual(rig.host.text.split(separator: " ").map { columns(String($0)) }.suffix(3), ["obrigdo", "pela", "obrigdo"].map(columns),
                   "slips: taken back once, never again (\(rig.host.text))")
    }
    // a word the decoder saw no slip in: the typo corrector still looks at it
    do {
        let (worker, decoder, engine) = localEngine(["obrigado"])
        decoder.slips = ["aaaa": ("casa", 0, 0)]
        let rig = Rig(online: false, fullAccess: false, local: engine)
        rig.typeLetters("obirgad")
        rig.tap(.letter("o", column: 8, touch: 0.25))
        worker.runAll()
        checkEqual(decoder.asked.last?.touches ?? [], Array(repeating: nil, count: 7) + [0.25], "slips: the decoder is told where each key was touched")
        rig.tap(.space)
        worker.runAll()
        checkEqual(rig.host.text, "obrigado ", "slips: none read by the decoder: the corrector's")
    }
}

/// A correction that changes the word's length, with keys, deletes and answers of before still on their way.
private func testCorrectionsLate() {
    for typed in ["obrigdo", "obrrigado", "obirgado"] {
        // the PC: keys behind the space, a delete, a later change of its line, an answer twice
        let rig = Rig()
        rig.typeOnPC(typed)
        rig.tap(.space)
        let space = rig.lastKey
        rig.typeLetters("pe")
        rig.tap(.delete)
        let behind = Array(rig.pc.keys.suffix(3))
        rig.pc.answer(space, way: "pass")
        checkEqual(rig.host.text, "obrigado ", "typos, late, \(typed): corrected")
        rig.pc.answer(behind[0], way: "edit", d: 0, text: "p")
        rig.pc.current?.receive(["post": [typed.count + 2, typed + " p"]])
        rig.pc.answer(behind[1], way: "edit", d: 1, text: "pe")
        rig.pc.answer(space, way: "edit", d: 3, text: "XX")
        checkEqual(rig.host.text, "obrigado pe", "typos, late, \(typed): each key after it, an answer given twice taken once")
        rig.pc.answer(behind[2], way: "pass")
        checkEqual(rig.host.text, "obrigado p", "typos, late, \(typed): delete takes one letter")
        rig.tap(.delete)
        rig.pc.answer(rig.lastKey, way: "pass")
        rig.tap(.delete)
        checkEqual(rig.host.text, typed + " ", "typos, late, \(typed): then the word is back as typed")
        rig.pc.current?.receive(["post": [typed.count + 1, typed + " "]])
        checkEqual(rig.host.text, typed + " ", "typos, late, \(typed): the PC's line is the field's again")

        // the PC too late for the space: typed here, and its answer after that changes nothing
        let late = Rig()
        late.typeOnPC(typed)
        late.tap(.space)
        late.scheduler.advance(KeyboardSession.answerWait + 0.01)
        let field = late.host.text
        late.pc.answer(late.lastKey, way: "edit", d: typed.count, text: "XX", then: true)
        checkEqual(late.host.text, field, "typos, late, \(typed): an answer after the wait")
        checkEqual(field, typed + " ", "typos, late, \(typed): the space went as touched")

        // the iPhone: the reading asked before the correction, then a letter and a delete under the next one
        let (worker, _, engine) = localEngine(["obrigado", "pela"])
        let local = Rig(online: false, fullAccess: false, local: engine)
        local.typeLetters(typed + " ")
        while !local.host.text.hasPrefix("obrigado "), worker.runNext() {}
        local.typeLetters("px")
        local.tap(.delete)
        checkEqual(local.host.text, "obrigado p", "typos, late, \(typed), iPhone: delete takes one letter")
        worker.runNext()
        local.typeLetters("ela ")
        worker.runAll()
        checkEqual(local.host.text, "obrigado pela ", "typos, late, \(typed), iPhone: the word as corrected, no key lost")
        check(local.session.localSettled, "typos, late, \(typed), iPhone: settled")
    }
    // the iPhone's answers late and in any order, letters typed and deleted under them
    var hand = Hand(seed: 0x1A7E)
    var corrected = 0
    for round in 0..<60 {
        let worker = LateWorker()
        let decoder = FakeDecoder(words: ["obrigado", "pela", "ajuda", "preciso"])
        let rig = Rig(online: false, fullAccess: false, local: LocalEngine(worker: worker) { decoder })
        var typed: [[UInt8]] = []
        for _ in 0..<20 {
            var word = columns(["obrigado", "pela", "ajuda", "preciso"][hand.below(4)])
            if hand.next() < 0.6 { word = hand.slip(TypoCorrector.Slip.allCases[hand.below(4)], in: word) ?? word }
            typed.append(word)
            for key in word {
                rig.touch([key], hand: &hand)
                if hand.next() < 0.3 { worker.giveOne(&hand) }
                if hand.next() < 0.1 {
                    rig.touch([53], hand: &hand)
                    if hand.next() < 0.5 { worker.giveOne(&hand) }
                    rig.tap(.delete)
                }
            }
            rig.tap(hand.next() < 0.2 ? .enter : .space)
            if hand.next() < 0.5 { worker.giveOne(&hand) }
        }
        while worker.giveOne(&hand) {}
        check(rig.session.localSettled, "typos, late, round \(round): settled")
        let words = rig.host.text.split(whereSeparator: \.isWhitespace).map { columns(String($0)) }
        checkEqual(words.count, typed.count, "typos, late, round \(round): no word lost, glued or cut")
        for (word, typed) in zip(words, typed) where word != typed {
            corrected += 1
            checkEqual(rig.corrector?.correction(for: typed, after: "", context: nil, reread: true)?.signature, word,
                       "typos, late, round \(round): \(text(typed)) as typed or as corrected")
        }
    }
    check(corrected > 100, "typos, late: slips corrected (\(corrected))")
}

/// Backspace typed before what closed the word was answered: whatever is typed and whenever it is answered, the field ends
/// as someone looking at it meant. A backspace over a correction on show takes it back; any other only deletes the last
/// key typed, and a word whose closer went before it was read is open again, its keys as typed.
private func testBackspaceBeforeTheAnswer() {
    let slip = columns("obirgado"), meant = columns("obrigado")
    enum Tap: CaseIterable { case space, letter, delete }
    /// What is meant to be in the field, a letter's column for each letter.
    struct Wanted {
        var word: [UInt8]
        var rest: [UInt8] = []
        /// The correction was taken back; or a second space, once read, ended the time to do it.
        var kept = false, final = false
        /// A backspace, the word `corrected` in the field or not; false once it reaches the word's own letters.
        mutating func delete(showing corrected: Bool) -> Bool {
            if corrected, rest.count == 1, !kept, !final {
                kept = true
                return true
            }
            guard !rest.isEmpty else { return false }
            rest.removeLast()
            return true
        }
        func field(meant: [UInt8]) -> [UInt8] {
            final || (rest.first.map { !(48...57).contains($0) } ?? false) && !kept ? meant + rest : word + rest
        }
    }
    func read(_ field: String) -> [UInt8] {
        field.map { NaimerColumns.column(for: Character($0.lowercased())).map { 48 + UInt8($0) } ?? $0.asciiValue! }
    }
    let closers: [(TypedKey, Character)] = [(.space, " "), (.enter, "\n"), (comma, ","), (.symbol(";", code: nil, shift: false), ";")]
    var tried = 0, tookBack = 0, reopened = 0
    for online in [true, false] {
        for (closer, mark) in closers {
            for script in 0..<27 {
                for pace in 0..<81 {
                    let (worker, _, engine) = localEngine(["obrigado"])
                    let rig = Rig(online: online, fullAccess: online, local: online ? nil : engine)
                    if online { rig.typeOnPC("obirgado") } else { rig.typeLetters("obirgado") }
                    worker.runAll()
                    var answered = rig.pc.keys.count
                    func answer(_ count: Int) {
                        for _ in 0..<count {
                            if !online { worker.runNext() }
                            guard online, answered < rig.pc.keys.count else { continue }
                            rig.pc.answer(rig.pc.keys[answered], way: "pass")
                            answered += 1
                        }
                    }
                    var wanted = Wanted(word: slip, rest: [mark.asciiValue!])
                    rig.tap(closer)
                    var name = "\(online ? "PC" : "iPhone"), \(mark == "\n" ? "⏎" : String(mark))"
                    var pace = pace, script = script, reaches = false, unsure = false
                    for step in 0..<4 {
                        let count = [0, 1, 40][pace % 3]
                        pace /= 3
                        answer(count)
                        name += "·\(count)"
                        let shows = wanted.rest.first.map { read(rig.host.text).starts(with: meant + [$0]) } ?? false
                        if shows, !wanted.kept, wanted.rest.dropFirst().contains(32),
                           read(rig.host.text).dropFirst(meant.count + 1).contains(32) {
                            // on the iPhone a space shows before it is read: whether it was is not seen from here
                            if rig.session.localSettled { wanted.final = true } else if count > 0 { unsure = true }
                        }
                        guard step < 3 else { break }
                        switch Tap.allCases[script % 3] {
                        case .space:
                            rig.tap(.space)
                            wanted.rest.append(32)
                            name += " space"
                        case .letter:
                            rig.tap(.letter("p", column: 9))
                            wanted.rest.append(57)
                            name += " p"
                        case .delete:
                            let was = wanted
                            rig.tap(.delete)
                            guard wanted.delete(showing: shows) else {
                                reaches = true
                                break
                            }
                            tookBack += wanted.kept && !was.kept ? 1 : 0
                            reopened += wanted.rest.isEmpty && !wanted.kept ? 1 : 0
                            name += " delete"
                        }
                        script /= 3
                        if reaches { break }
                    }
                    answer(200)
                    if reaches || unsure { continue }
                    tried += 1
                    checkEqual(String(decoding: read(rig.host.text), as: UTF8.self),
                               String(decoding: wanted.field(meant: meant), as: UTF8.self), "typos, backspace first: \(name)")
                    checkEqual(rig.session.pendingCount, 0, "typos, backspace first: \(name): answered")
                }
            }
        }
    }
    check(tried > 5000 && tookBack > 500 && reopened > 200,
          "typos, backspace first: tried \(tried), taken back \(tookBack), open again \(reopened)")

    // the word open again is corrected if it is closed again, and the PC's line never broke
    do {
        let rig = Rig()
        rig.typeOnPC("obirgado")
        rig.tap(.space)
        rig.tap(.delete)
        rig.tap(.space)
        let breaks = rig.sent("break").count
        for key in rig.pc.keys.suffix(3) { rig.pc.answer(key, way: "pass") }
        checkEqual(rig.host.text, "obrigado ", "typos, backspace first: closed again, corrected")
        checkEqual(rig.sent("break").count, breaks, "typos, backspace first: with the PC's line going on")
        rig.tap(.delete)
        checkEqual(rig.host.text, "obirgado ", "typos, backspace first: and taken back as ever")
    }
    // held: the closer, then the word's letters; the space retyped by the PC with the word
    do {
        let rig = Rig()
        rig.typeOnPC("obirgado")
        rig.tap(.space)
        rig.session.press(.delete)
        rig.scheduler.advance(KeyboardSession.repeatDelay + 0.01)
        rig.session.release(.delete)
        let keys = Array(rig.pc.keys.suffix(3))
        rig.pc.answer(keys[0], way: "edit", d: 8, text: "obirgado ")
        checkEqual(rig.host.text, "obirgado ", "typos, backspace first: the PC's own space corrects nothing either")
        for key in keys.dropFirst() { rig.pc.answer(key, way: "pass") }
        checkEqual(rig.host.text, "obirgad", "typos, backspace first: held")
    }
    // no answer at all; the normal keyboard's backspace; another field
    for local in [false, true] {
        let (worker, _, engine) = localEngine(["obrigado"])
        let rig = Rig(local: local ? engine : nil)
        rig.typeOnPC("obirgado")
        rig.tap(.space)
        rig.tap(.delete)
        rig.scheduler.advance(KeyboardSession.answerWait + 0.01)
        worker.runAll()
        checkEqual(rig.host.text, "obirgado", "typos, backspace first: the PC never answers (iPhone after it: \(local))")
    }
    for closer in [TypedKey.space, .enter] {
        let rig = Rig()
        rig.typeOnPC("obirgado")
        rig.tap(closer)
        rig.session.enterExact()
        rig.tap(.delete)
        rig.typeExact("s")
        rig.pc.answer(rig.lastKey, way: "pass")
        checkEqual(rig.host.text, "obirgados", "typos, backspace first: on ABC, in order")
        let (worker, _, engine) = localEngine(["obrigado"])
        let phone = Rig(online: false, fullAccess: false, local: engine)
        phone.typeLetters("obirgado")
        phone.tap(closer)
        phone.session.enterExact()
        phone.tap(.delete)
        phone.typeExact("s")
        worker.runAll()
        checkEqual(columns(phone.host.text), slip + columns("s"), "typos, backspace first: on ABC, on the iPhone (\(phone.host.text))")
    }
    do {
        let rig = Rig()
        rig.typeOnPC("obirgado")
        rig.tap(.space)
        rig.tap(.delete)
        let keys = Array(rig.pc.keys.suffix(2))
        rig.host.document = UUID()
        rig.host.set("obirgado")
        for key in keys { rig.pc.answer(key, way: "pass") }
        rig.scheduler.advance(0.2)
        rig.session.hostChanged()
        checkEqual(rig.host.text, "obirgado", "typos, backspace first: another field, even with the same text, is left alone")
        // a letter and its backspace on their way over a correction on show, then the field changes
        rig.host.set("")
        rig.scheduler.advance(0.2)
        rig.session.hostChanged()
        rig.typeOnPC("obirgado")
        rig.passOnPC(.space)
        rig.typeLetters("p")
        rig.tap(.delete)
        rig.tap(.delete)
        rig.host.document = UUID()
        rig.host.set("obrigado ")
        for key in rig.pc.keys.suffix(2) { rig.pc.answer(key, way: "pass") }
        checkEqual(rig.host.text, "obrigado ", "typos, backspace first: nor taken back in it")
    }
}

/// A word the corrector wrote, selected: what the keys typed may have meant comes first, though its own keys are others.
private func testWhatIsOfferedForACorrection() {
    let worker = ManualWorker()
    let engine = LocalEngine(worker: worker, loadContext: { FakeContext(["cordas": 1e-3, "perdas": 1e-7]) },
                             load: { FakeDecoder(words: ["cordas", "perdas"]) })
    let rig = Rig(online: false, fullAccess: false, local: engine)
    for _ in 0..<2 {
        rig.typeLetters("eprdas ")
        worker.runAll()
    }
    checkEqual(rig.host.text, "cordas cordas ", "typos, offered: the word likelier there")
    check(!(rig.corrector?.alternatives(for: "cordas") ?? []).contains("perdas"), "typos, offered: two slips from perdas")
    rig.select("cordas")
    if case let .alternatives(_, candidates) = rig.session.strip {
        check(candidates.prefix(2).contains("perdas"), "typos, offered: the other word the keys typed may be (\(candidates))")
        checkEqual(candidates.count, Set(candidates).count, "typos, offered: each once")
        check(!candidates.contains("cordas") && candidates.count <= KeyboardSession.offered, "typos, offered: no more than fit")
    } else {
        check(false, "typos, offered: alternatives")
    }
    rig.session.pick("perdas")
    checkEqual(rig.host.text, "perdas cordas ", "typos, offered: the word picked")
    rig.host.placeCursor(rig.host.text.count)
    rig.scheduler.advance(0.2)
    rig.session.hostChanged()
    rig.typeLetters("eprdas ")
    worker.runAll()
    check(!rig.host.text.hasSuffix(" cordas "), "typos, offered: the keys it was wrong for are left alone (\(rig.host.text))")
}

/// vc and vê are the same keys: nothing tells them apart as they are typed. What is promised is that selecting whatever was
/// read offers the others people write: a chat spelling, a word whose accent makes it another (nós, país).
private func testChatSpellingsOffered(_ corrector: TypoCorrector) {
    let list = (try? String(contentsOf: repoRoot.appendingPathComponent("decoder/lang/pt/words-casual.tsv"), encoding: .utf8)) ?? ""
    let rows: [[Substring]] = list.split(separator: "\n").dropFirst(3).map { (line: Substring) in line.split(separator: "\t") }
    let often: [String] = rows.prefix { (row: [Substring]) -> Bool in Double(row[1])! >= 5000 }.map { String($0[0]) }
    let common: [String] = often.filter { NaimerColumns.signature(for: $0) != nil }
    check(common.contains("vc") && common.contains("nós") && common.count > 2000, "chat: the words people write often")
    // a slip of a word of the dictionary far commoner is left out, as voçê is: of these, only más, for mas
    checkEqual(common.filter { word in corrector.index.entries(columns(word)).allSatisfy { $0.word != word } }, ["más"],
               "chat: every word is in the index")
    var missing: Set<String> = []
    for word in common where word != "más" {
        for other in corrector.index.entries(columns(word)) where other.word != word {
            if !corrector.alternatives(for: other.word, limit: KeyboardSession.offered).contains(word) { missing.insert("\(other.word): \(word)") }
        }
    }
    checkEqual(missing.sorted(), [], "chat: each offered for the words with its keys")
    checkEqual(corrector.alternatives(for: "fé").first, "vc", "chat: the commonest first")
}

/// A word chosen or retyped by hand is that text, letter by letter, whatever is typed and read after it.
private func testChosenWordsStay() {
    for (read, chosen) in [("vê", "vc"), ("boa", "blz"), ("kiki", "kkkk"), ("nos", "nós")] {
        for online in [true, false] {
            for retyped in [true, false] {
                let (worker, _, engine) = localEngine([read, "obrigado"])
                let rig = Rig(online: online, fullAccess: online, local: online ? nil : engine)
                func type(_ word: String) {
                    if online { rig.typeOnPC(word) } else { rig.typeLetters(word.folding(options: .diacriticInsensitive, locale: nil)) }
                }
                type(read)
                worker.runAll()
                checkEqual(rig.host.text, read, "chosen: as read")
                rig.select(read)
                if retyped {
                    rig.session.retype()
                    rig.typeExact(chosen)
                    rig.session.leaveExact()
                } else {
                    guard case let .alternatives(_, candidates) = rig.session.strip else { fatalError("no alternatives for \(read)") }
                    check(candidates.contains(chosen), "chosen: \(chosen) offered for \(read) (\(candidates))")
                    rig.session.pick(chosen)
                }
                worker.runAll()
                checkEqual(rig.host.text, chosen, "chosen: exactly")
                for closer in [TypedKey.space, .enter, comma, period] {
                    let start = rig.host.text
                    online ? rig.passOnPC(closer) : rig.tap(closer)
                    worker.runAll()
                    type("obirgado")
                    online ? rig.passOnPC(.space) : rig.tap(.space)
                    worker.runAll()
                    if online {
                        // the PC reads its line again, and reaches for more than its line
                        rig.pc.current?.receive(["post": [9, "obirgado "]])
                        rig.pc.current?.receive(["post": [200, "outra coisa"]])
                    }
                    check(rig.host.text.hasPrefix(start) && rig.host.text.hasPrefix(chosen),
                          "chosen: \(chosen) for \(read), \(online ? "PC" : "iPhone"), \(retyped ? "retyped" : "picked"): \(rig.host.text)")
                }
            }
        }
    }
}

/// Slips people reported, their columns touched with the real decoder: whether each is corrected as the word is closed
/// (a space, a return, a comma, a period and a space), and what is offered when it is selected.
func testReportedSlips(engine: (DecodeWorker) -> LocalEngine) {
    let slips = [("escrebi", "escrevi", ["eu "]), ("coiaas", "coisas", ["essas "]), ("tecldo", "teclado", ["meu ", "o "]),
                 ("obrigdo", "obrigado", ["muito ", "oi "]), ("obirgado", "obrigado", ["muito ", "oi "]),
                 ("obrrigado", "obrigado", ["muito ", "oi "]), ("obrugado", "obrigado", ["muito ", "oi "]),
                 ("tecldao", "teclado", ["meu "]), ("testee", "teste", ["um "])]
    let closers: [(name: String, keys: [TypedKey], text: String)] = [
        ("space", [.space], " "), ("return", [.enter], "\n"), ("comma", [comma], ","), ("period", [period, .space], ". ")]
    let worker = ManualWorker()
    let shared = engine(worker)
    var hand = Hand(seed: 0x9E9)

    func type(_ line: String, _ keys: [UInt8], _ closing: [TypedKey], online: Bool, corrects: Bool = true) -> (Rig, String) {
        let rig = Rig(online: online, fullAccess: online, local: shared, mode: online ? .auto : .local, corrects: corrects)
        for word in line.split(separator: " ") {
            if online { rig.typeOnPC(String(word)) } else { rig.touch(columns(String(word)), hand: &hand) }
            online ? rig.passOnPC(.space) : rig.tap(.space)
        }
        if online {
            // the PC reads keys that spell nothing as any letters of theirs
            rig.typeOnPC(keys.map { NaimerColumns.homeLetters[Int($0) - 48] }.joined())
        } else {
            rig.touch(keys, hand: &hand)
        }
        worker.runAll()
        let read = String(rig.host.text.suffix(keys.count))
        for key in closing { online ? rig.passOnPC(key) : rig.tap(key) }
        worker.runAll()
        return (rig, read)
    }

    for (typed, meant, contexts) in slips {
        for online in [false, true] {
            var corrected: [String] = [], left: [String] = []
            for line in [""] + contexts {
                for closer in closers {
                    let (rig, read) = type(line, columns(typed), closer.keys, online: online)
                    let name = "\(typed) after \"\(line)\", \(online ? "PC" : "iPhone"), \(closer.name)"
                    check(rig.host.text.hasSuffix(closer.text), "reported: \(name): closed as typed (\(rig.host.text))")
                    let word = String(rig.host.text.dropLast(closer.text.count).split(separator: " ").last ?? "")
                    if columns(word) == columns(meant) {
                        corrected.append("\(line)+\(closer.name)")
                        continue
                    }
                    rig.select(word)
                    guard case let .alternatives(_, candidates) = rig.session.strip else {
                        check(false, "reported: \(name): alternatives of \(word)")
                        continue
                    }
                    left.append("\(line)+\(closer.name): \(read) → \(word), offered \(candidates.prefix(3).joined(separator: "/"))")
                    check(candidates.prefix(3).contains(meant), "reported: \(name): \(meant) offered for \(word) (\(candidates))")
                    checkEqual(columns(word), columns(typed), "reported: \(name): not taken for another word (\(word))")
                    if typed == "tecldo" { checkEqual(candidates.first, meant, "reported: \(name): the word that keeps its keys first") }
                }
            }
            print("reported: \(typed) \(online ? "PC" : "iPhone"): corrected \(corrected.count) of \(corrected.count + left.count)"
                + (left.isEmpty ? "" : "; " + left.joined(separator: "; ")))
            if !["tecldo", "tecldao", "testee"].contains(typed) {
                checkEqual(left, [], "reported: \(typed) corrected wherever its word is closed")
            }
        }
    }
    // slang, laughs and common words. The keys of vc are those of vê, fé and others: which one the decoder reads is its
    // choice, not known from the keys, so on the iPhone nothing is promised but that the corrector changes no letter of
    // it, and that the word is offered when what was read is selected. The PC's own reading stays letter by letter.
    for word in ["vc", "blz", "kkk", "kkkk", "muito", "pq", "tmj", "vlw", "mds"] {
        var readings: Set<String> = []
        for closer in closers {
            let (with, _) = type("oi ", columns(word), closer.keys, online: false)
            let (without, _) = type("oi ", columns(word), closer.keys, online: false, corrects: false)
            checkEqual(with.host.text, without.host.text, "reported: \(word), \(closer.name): nothing of the corrector's")
            let last = String(with.host.text.dropLast(closer.text.count).split(separator: " ").last ?? "")
            checkEqual(columns(last), columns(word), "reported: \(word) keeps its keys (\(with.host.text))")
            readings.insert(last)
            if last != word {
                with.select(last)
                if case let .alternatives(_, candidates) = with.session.strip {
                    check(candidates.contains(word), "reported: \(word) offered for \(last) (\(candidates))")
                } else {
                    check(false, "reported: alternatives of \(last)")
                }
            }
            let pc = Rig(local: shared)
            pc.typeOnPC("oi")
            pc.passOnPC(.space)
            pc.typeOnPC(word)
            closer.keys.forEach(pc.passOnPC)
            worker.runAll()
            checkEqual(pc.host.text, "oi " + word + closer.text, "reported: \(word) exactly as the PC read it")
        }
        print("reported: the keys of \(word) after \"oi\", read on the iPhone as \(readings.sorted().joined(separator: ", "))")
    }
    // the same words chosen by hand, picked or retyped: exactly that text, whatever closes them and is read after them
    for word in ["vc", "blz", "kkk", "kkkk", "pq", "tmj", "vlw", "mds"] {
        var again: [String] = []
        for retyped in [false, true] {
            for closer in closers {
                let (rig, read) = type("oi ", columns(word), [], online: false)
                let chosen: String
                rig.select(read)
                if retyped {
                    rig.session.retype()
                    rig.typeExact(word)
                    rig.session.leaveExact()
                } else if read != word {
                    rig.session.pick(word)
                }
                worker.runAll()
                rig.host.placeCursor(rig.host.text.count)
                rig.scheduler.advance(0.2)
                rig.session.hostChanged()
                chosen = rig.host.text
                check(chosen.hasSuffix(" " + word), "chosen: \(word) for \(read) (\(chosen))")
                closer.keys.forEach { rig.tap($0) }
                worker.runAll()
                checkEqual(rig.host.text, chosen + closer.text, "chosen: \(word) exactly, \(closer.name)")
                for next in ["obirgado", "tudo", word] {
                    rig.touch(columns(next), hand: &hand)
                    if hand.next() < 0.5 { worker.runAll() }
                    rig.tap(.space)
                    worker.runAll()
                    check(rig.host.text.hasPrefix(chosen + closer.text), "chosen: \(word) exactly, read on (\(rig.host.text))")
                }
                again.append(String(rig.host.text.split(separator: " ").last ?? ""))
            }
        }
        print("chosen: the keys of \(word) typed again after it was chosen, read as \(Set(again).sorted().joined(separator: ", ")) (\(again.filter { $0 == word }.count) of \(again.count) exactly)")
    }
    // a word the person chose, one slip away from a common one: never changed, with the PC or without
    for online in [false, true] {
        let profile = LocalProfile()
        profile.learn("obrugado")
        let rig = Rig(online: online, fullAccess: online, local: shared, mode: online ? .auto : .local, profile: profile)
        if online { rig.typeOnPC("obrugado") } else { rig.touch(columns("obrugado"), hand: &hand) }
        online ? rig.passOnPC(.space) : rig.tap(.space)
        worker.runAll()
        checkEqual(rig.host.text, "obrugado ", "reported: a word learned stays (\(online ? "PC" : "iPhone"))")
    }
}

/// The real decoder: public tweets kept out of the model's text (tools/ptbr/tweets-test.txt), touched with a slip in
/// some words, with and without the corrector, and touched right (publicTweets).
func testTyposWithTheModel(engine: (DecodeWorker) -> LocalEngine) {
    let tweets = publicTweets()
    check(tweets.count == 60, "tiny typos: the tweets")

    struct Result {
        var right = 0, slipped = 0, fixed = 0, words = 0
        var keyMs: [Double] = []
    }
    // `spread`: the touches are given too, simulated (Thumb): those of a slip to the column beside fell past its edge
    func type(slips: Bool, corrects: Bool, spread: Double? = nil) -> (Result, [String]) {
        var result = Result(), fields: [String] = []
        var hand = Hand(seed: 0x7E57)
        var thumb = spread.map { Thumb(spread: $0, seed: 0x7E57) }
        let worker = ManualWorker()
        let shared = engine(worker)
        for words in tweets {
            let rig = Rig(online: false, fullAccess: false, local: shared, mode: .local, corrects: corrects)
            var slipped: Set<Int> = []
            for (index, word) in words.enumerated() {
                let (typed, slip) = hand.typed(word, at: index, slips: slips)
                if slip { slipped.insert(index) }
                let touches = thumb?.touches(for: typed, meant: columns(word)) ?? []
                rig.touch(typed, at: touches, hand: &hand)
                let start = DispatchTime.now().uptimeNanoseconds
                rig.tap(index + 1 == words.count ? .enter : .space)
                worker.runAll()
                result.keyMs.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            }
            let read = rig.host.text.split(whereSeparator: \.isWhitespace).map(String.init)
            fields.append(rig.host.text)
            checkEqual(read.count, words.count, "tiny typos: no word glued or cut (\(rig.host.text))")
            guard read.count == words.count else { continue }
            for (index, word) in words.enumerated() {
                result.words += 1
                if read[index] == word { result.right += 1 }
                if slipped.contains(index) {
                    result.slipped += 1
                    if read[index] == word { result.fixed += 1 }
                }
            }
        }
        result.keyMs.sort()
        return (result, fields)
    }
    let memory = residentMB()
    let (clean, cleanFields) = type(slips: false, corrects: true)
    let (plain, plainFields) = type(slips: false, corrects: false)
    let (before, _) = type(slips: true, corrects: false)
    let (after, _) = type(slips: true, corrects: true)
    let grown = residentMB()
    let changed = zip(cleanFields, plainFields).filter { $0 != $1 }.map { "\($1) → \($0)" }
    func percent(_ a: Int, _ b: Int) -> Double { 100 * Double(a) / Double(max(1, b)) }
    print("tiny typos: " + String(
        format: "%d words of %d tweets, a slip in %d: read right %.1f%% without the corrector, %.1f%% with it; the slipped "
            + "words %.1f%% → %.1f%%; typed right: %.1f%% → %.1f%%, %d lines changed; closing a word %.1f ms → %.1f ms at the "
            + "median, %.1f → %.1f p95; +%.1f MB anonymous", after.words, tweets.count, after.slipped,
        percent(before.right, before.words), percent(after.right, after.words), percent(before.fixed, before.slipped),
        percent(after.fixed, after.slipped), percent(plain.right, plain.words), percent(clean.right, clean.words),
        changed.count, before.keyMs[before.keyMs.count / 2], after.keyMs[after.keyMs.count / 2],
        before.keyMs[before.keyMs.count * 95 / 100], after.keyMs[after.keyMs.count * 95 / 100], grown.anon - memory.anon))
    for line in changed { print("tiny typos: typed right, changed: \(line)") }
    check(after.fixed >= before.fixed + after.slipped / 5, "tiny typos: a fifth of the slips more are read right")
    check(clean.right >= plain.right - 1, "tiny typos: words typed right stay")
    // the same keys, with where a simulated thumb touched them: no real touch was recorded for this
    let (cleanTouched, _) = type(slips: false, corrects: true, spread: 0.2)
    let (touched, _) = type(slips: true, corrects: true, spread: 0.2)
    print("tiny typos, simulated touches (0.2 columns): " + String(
        format: "read right %.1f%% → %.1f%%; the slipped words %d → %d of %d; typed right: %.1f%% → %.1f%%",
        percent(after.right, after.words), percent(touched.right, touched.words), after.fixed, touched.fixed, after.slipped,
        percent(clean.right, clean.words), percent(cleanTouched.right, cleanTouched.words)))
    check(touched.fixed >= after.fixed, "tiny typos: touches lose no slip corrected without them")
    check(cleanTouched.right >= clean.right - 1, "tiny typos: words touched right stay")
}
