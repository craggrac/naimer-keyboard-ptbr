// Behaviour checks of TinyDecoder on public text, runnable on Linux (tests/main.swift) and from an XCTest on iOS:
//     XCTAssertEqual(tinyChecks(modelURL: url), [])
// Each failed check is one message; [] means all passed.

import Foundation

/// the compact keys of clear text (research/tiny cols.compact), from the decoder's own column table
func tinyCompact(_ text: String, keyOf: [Character: (Int, Bool)]) -> String {
    let home = Array("asetgynioh")
    return String(text.map { c -> Character in
        if c == " " { return c }
        guard let (k, s) = keyOf[c] else { return c }
        return s ? Character(String(home[k]).uppercased()) : home[k]
    })
}

func tinyChecks(modelURL: URL) -> [String] {
    var fails: [String] = []
    func check(_ ok: Bool, _ what: @autoclosure () -> String) {
        if !ok { fails.append(what()) }
    }
    let d: TinyDecoder
    do {
        d = try TinyDecoder(modelURL: modelURL)
    } catch {
        return ["load: \(error)"]
    }
    let keyOf = tinyKeyOf(d)
    let compact = { (s: String) in tinyCompact(s, keyOf: keyOf) }
    // what each compact key may be read as
    var readsOf: [Character: Set<Character>] = [:]
    for c in keyOf.keys {
        readsOf[Character(compact(String(c))), default: []].insert(c)
    }

    // 1. one Character out per Character in; spaces and literals where they were; each key read as one of its letters
    let inputs = [
        "", " ", "   ", "a", "A", "Teyea senH", "  tey  ea  ", "18h30", "é 😀 a", "a\u{301}s", "🇧🇷 sei", "e\u{200D}a",
        "nao@sei.com 123-456 (ok)!", "A\tS\nE", "#42 #43", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        String(repeating: "aeo yaoh ", count: 40), "ńŝ ç Ç", "x y z k",
    ]
    for keys in inputs {
        let out = d.decode(keys, context: "", personal: [])
        let a = Array(keys), b = Array(out)
        check(a.count == b.count, "count: \(a.count) keys -> \(b.count) characters for \(keys.debugDescription)")
        guard a.count == b.count else { continue }
        for (k, o) in zip(a, b) {
            if let rs = readsOf[k] {
                check(rs.contains(o), "\(k) read as \(o) in \(keys.debugDescription)")
            } else {
                check(k == o, "literal \(k.debugDescription) became \(o.debugDescription)")
            }
        }
    }

    // 2. lines it knows; capitals and shifted punctuation from shift
    for want in ["Tudo bem?", "eu vou pra casa amanhã", "Você viu o jogo ontem?", "O Brasil ganhou de 3 a 1"] {
        check(d.decode(compact(want), context: "", personal: []) == want, "decode \(want)")
    }

    // 3. personal phrases: an informal spelling and a word no lexicon has
    let pers = ["oq vc acha disso", "vc viu oq ele falou", "rodei o wasm no QA de novo", "o wasm ficou rapido"]
    let k1 = compact("oq vc acha do wasm")
    let plain = d.decode(k1, context: "", personal: [])
    let mine = d.decode(k1, context: "", personal: pers)
    check(mine == "oq vc acha do wasm", "personal: \(mine) (without: \(plain))")
    // the list is cached and replaced: back to the public reading without it
    check(d.decode(k1, context: "", personal: []) == plain, "personal cache not cleared")
    // phrases appended to the list (read incrementally) count as in a list read whole
    let more = pers + ["o pr do wasm ta no ar", "manda o link do pr"]
    let k2 = compact("vi o pr do wasm")
    _ = d.decode(k1, context: "", personal: pers)
    let appended = d.decode(k2, context: "", personal: more)
    let whole = (try? TinyDecoder(modelURL: modelURL))?.decode(k2, context: "", personal: more)
    check(appended == whole && appended == "vi o pr do wasm", "appended phrases: \(appended) vs \(whole ?? "nil")")

    // 4. the same answer whatever was typed before (caches)
    let line = "amanhã eu passo aí pra gente ver o filme novo que saiu no cinema perto da sua casa depois do almoço"
    let keys = compact(line)
    var prefix = ""
    var typed = ""
    for c in keys {
        prefix.append(c)
        typed = d.decode(prefix, context: "", personal: pers)
    }
    let fresh = (try? TinyDecoder(modelURL: modelURL))?.decode(keys, context: "", personal: pers)
    check(typed == fresh, "typed key by key \(typed) != fresh \(fresh ?? "nil")")

    // 5. context: clear text before the keys feeds both the encoder and the n-gram history
    let c1 = d.decode(compact("de novo"), context: "Vou tentar", personal: [])
    check(c1 == "de novo", "context: \(c1)")
    let multi = d.decode(compact("mas"), context: "primeira linha\nsegunda linha ", personal: [])
    check(multi.count == 3, "context with lines: \(multi)")

    // 6. long lines: every window of the encoder, past its 256 positions
    let long = String(repeating: line + " ", count: 4)
    let lo = d.decode(compact(long), context: String(repeating: "texto anterior ", count: 30), personal: [])
    check(lo.count == long.count, "long line: \(lo.count) != \(long.count)")
    let words = zip(lo.split(separator: " "), long.split(separator: " ")).filter { $0 == $1 }.count
    check(words * 10 >= long.split(separator: " ").count * 9, "long line: \(words) words right")

    // 7. letters only (the iPhone keyboard): every key one of its letters, Shift a capital, never a mark; a character
    // of a column typed as itself stays; the same keys still read marks without it, whichever was read first
    guard let ld = try? TinyDecoder(modelURL: modelURL, lettersOnly: true) else { return fails + ["load letters only"] }
    for keys in inputs + ["Gneo genH", "gneo", "gneo  genH", "Oi tudo bem", "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaao"] {
        let out = ld.decode(keys, context: "", personal: [])
        let a = Array(keys), b = Array(out)
        check(a.count == b.count, "letters: \(a.count) keys -> \(b.count) characters for \(keys.debugDescription)")
        guard a.count == b.count else { continue }
        for (k, o) in zip(a, b) {
            if let rs = readsOf[k] {
                check(rs.contains(o) && o.isLetter && (o.isUppercase == k.isUppercase),
                      "letters: \(k) read as \(o) in \(keys.debugDescription)")
            } else {
                check(k == o, "letters: \(k.debugDescription) typed exactly became \(o.debugDescription)")
            }
        }
    }
    let marked = d.decode("Gneo genH", context: "", personal: [])
    let lettered = d.decode("Gneo genH", context: "", personal: [], letters: true)
    check(marked == "Tudo bem?", "marks without letters only: \(marked)")
    check(lettered.hasPrefix("Tudo bem") && lettered.last == "P", "letters only, the same keys: \(lettered)")
    check(d.decode("Gneo genH", context: "", personal: []) == marked, "letters only left its readings behind")
    check(ld.decode("Gneo genH", context: "", personal: []) == lettered, "per reading or per decoder: the same")
    check(ld.decode("Gneo genH", context: "", personal: [], letters: false) == marked, "a reading with marks: \(marked)")
    // marks typed exactly stay where they were, and the words around them are read with them ("Oi" or "Ok": the model's)
    let typed8 = compact("Oi") + ", " + compact("tudo bem") + "?"
    let read8 = ld.decode(typed8, context: "", personal: [])
    check(read8.count == 13 && read8.first?.isUppercase == true && read8.hasSuffix(", tudo bem?"),
          "marks typed exactly stay: \(read8)")
    check(read8 == d.decode(compact("Oi, tudo bem?"), context: "", personal: []),
          "the marks typed where the model would read them: as without letters only (\(read8))")
    let cafe = compact("caf") + "é " + compact("com leite")
    check(ld.decode(cafe, context: "", personal: []) == "café com leite", "an accent typed exactly: \(ld.decode(cafe, context: "", personal: []))")
    let capital = "É " + compact("bom")
    check(ld.decode(capital, context: "", personal: []) == "É bom", "a capital accent typed exactly: \(ld.decode(capital, context: "", personal: []))")
    check(ld.decode(compact("de novo"), context: "Vou tentar.", personal: []) == "de novo", "letters only, with context")
    // key by key, both policies interleaved on one decoder: the answers of a fresh decoder of each
    var both = ""
    var plain8 = "", letters8 = ""
    for c in keys {
        both.append(c)
        letters8 = d.decode(both, context: "", personal: pers, letters: true)
        plain8 = d.decode(both, context: "", personal: pers)
    }
    check(plain8 == fresh, "interleaved, marks: \(plain8) != \(fresh ?? "nil")")
    let freshLetters = (try? TinyDecoder(modelURL: modelURL, lettersOnly: true))?.decode(keys, context: "", personal: pers)
    check(letters8 == freshLetters && letters8.allSatisfy { $0.isLetter || $0 == " " },
          "interleaved, letters: \(letters8) != \(freshLetters ?? "nil")")

    // 8. slips of the thumb (a model with the edits heads): the text is decode's; a word typed with a key missed is
    // read as the word meant once a space closes it, not while it is open; a line typed right has none
    let typo = compact("muito obrigado pela ajuda")
    let slipped = typo.replacingOccurrences(of: compact("obrigado"), with: compact("obrigdo"))
    for k in [slipped, slipped + " ", String(slipped.prefix(11)), String(slipped.prefix(14))] {
        let read = ld.decodeEdits(k, context: "", personal: [], closed: false)
        let text = read.text, edits = read.edits
        check(text == ld.decode(k, context: "", personal: []), "edits: the text is decode's for \(k.debugDescription)")
        check(edits.allSatisfy { $0.range.upperBound <= k.count && $0.keys.count == $0.text.count },
              "edits: inside the keys, as many keys as characters: \(edits)")
        if !ld.readsSlips { check(edits.isEmpty, "edits from a model without the edits heads") }
    }
    if ld.readsSlips {
        let start = 6, typed = String(slipped.prefix(13))
        let open = ld.decodeEdits(typed, context: "", personal: [], closed: false)
        check(!open.edits.contains { $0.range.lowerBound == start }, "edits: a word still open is left alone: \(open.edits)")
        check(open.open == "obrigado", "edits: what it would be is told: \(open.open ?? "nothing")")
        for (k, closed) in [(typed + " ", false), (typed, true)] {
            let read = ld.decodeEdits(k, context: "", personal: [], closed: closed)
            let edit = read.edits.first { $0.range == start..<13 }
            check(edit?.keys == compact("obrigado") && edit?.text == "obrigado",
                  "edits: obrigdo closed\(closed ? " by return" : "") read as obrigado: \(read.edits)")
            check(edit.map { $0.margin > 0 && $0.touch == 0 } ?? false, "edits: likelier than as typed, no touch known")
            check(read.open == nil, "edits: closed: nothing open")
        }
        // a key beside: the place of its touch is in the margin, once; the others' say nothing of it
        let beside = typo.replacingOccurrences(of: compact("ajuda"), with: compact("akuda"))
        func margin(_ touches: [TinyDecoder.Touch?]) -> TinyDecoder.Edit? {
            ld.decodeEdits(beside, context: "", personal: [], closed: true, touches: touches).edits.first { $0.text == "ajuda" }
        }
        var touches = [TinyDecoder.Touch?](repeating: nil, count: beside.count)
        let unknown = margin([]), nowhere = margin(touches)
        check(unknown != nil && unknown == nowhere, "edits: ajuda with a key beside: \(String(describing: unknown))")
        touches[beside.count - 4] = TinyDecoder.Touch(left: 2, right: -3)
        let edge = margin(touches)
        check(edge?.touch == 2 && abs((edge?.margin ?? 0) - (unknown?.margin ?? 0) - 2) < 1e-6,
              "edits: touched near its left edge: \(String(describing: edge))")
        let right = ld.decodeEdits(typo, context: "", personal: [], closed: true).edits
        check(right.isEmpty, "edits: a line typed right: \(right)")
    }

    // 9. a file that is not a model
    let bad = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("tiny-bad-\(getpid()).bin")
    try? Data("NAIMRTNY\u{1}\0\0\0\u{9}\0\0\0".utf8).write(to: bad)
    check((try? TinyDecoder(modelURL: bad)) == nil, "a broken file loaded")
    try? FileManager.default.removeItem(at: bad)
    check((try? TinyDecoder(modelURL: bad)) == nil, "a missing file loaded")
    return fails
}

/// clear character -> (column, shift), as the decoder reads context
func tinyKeyOf(_ d: TinyDecoder) -> [Character: (Int, Bool)] {
    var m: [Character: (Int, Bool)] = [:]
    for (c, v) in d.file.meta["key_of"] as? [String: [NSNumber]] ?? [:] where c.count == 1 && v.count == 2 {
        m[Character(c)] = (v[0].intValue, v[1].intValue != 0)
    }
    return m
}
