// Tests of the tiny decoder's bridge (linux/tiny: keys, readings kept within the keys, what you fixed, the context, your
// lines, learning, other readings, the batch rules), with a decode function of the test's own: no model needed.
//   linux/tiny/test/run.sh
import Foundation

var failures = 0
var checks = 0
func expect(_ ok: @autoclosure () -> Bool, _ what: String, file: String = #file, line: Int = #line) {
    checks += 1
    if !ok() {
        failures += 1
        print("FAIL \(line): \(what)")
    }
}
func eq<T: Equatable>(_ a: T, _ b: T, _ what: String, line: Int = #line) {
    expect(a == b, "\(what): got \(a), want \(b)", line: line)
}

let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("nk-tiny-test-\(getpid())")
try? FileManager.default.removeItem(at: tmp)
try! FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

func write(_ name: String, _ text: String, in dir: URL = tmp) {
    try! text.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
}
func newSupport(_ name: String) -> URL {
    let s = tmp.appendingPathComponent(name)
    try! FileManager.default.createDirectory(at: s, withIntermediateDirectories: true)
    return s
}

// a decode function that says what it was asked and answers what the test sets
final class Said {
    var calls: [(keys: String, context: String, personal: [String])] = []
    var letters: [Bool] = []
    var answer: (String) -> String = { $0 }
    lazy var decode: NKReader.Decode = { [unowned self] k, c, p, l in
        self.calls.append((k, c, p))
        self.letters.append(l)
        return self.answer(k)
    }
}

// ---- keys

eq(NKKeys.compact("Venda sem?"), "Teyea senH", "compact form as cols.py writes it")
eq(NKKeys.compact("não 2x"), "yao 2s", "accents are their letter's key, digits as they are")
eq(NKKeys.code("você"), "toee", "code of an accented word")

// ---- lines: compact form and what each position may read

do {
    let shiftA = "QAZÁÀÂÃ"
    let r = NKRequest(typed: "ai 3", fixed: [0: shiftA, 3: "3"], exactShift: true)
    let l = NKLine(r)
    eq(String(l.compact), "Ai 3", "shifted key upper case, literal as it is")
    eq(l.allowed[1], Array("ikí"), "the ten keys: a key reads only its letters, never its mark")
    eq(l.allowed[3], ["3"], "a literal stands")
    let caps = NKLine(NKRequest(typed: "oh", caps: [0, 1], exactShift: true))
    eq(String(caps.compact), "OH", "caps lock is shifted for the model")
    eq(caps.allowed[1], ["P"], "caps lock on p: only its capital")
    let bad = NKRequest(typed: "a", fixed: [0: "QW"], exactShift: true)
    eq(bad.fixed[0] ?? [], ["Q"], "a set keeps only what the key reads")

    // the ten keys, the PC's and the iPhone's (naimer-core's place "iphone") alike: letters only; what was fixed as it
    // is (a mark typed with its own key, the 123 plane) goes to the model as it is
    for app in ["iphone", "kitty", nil] {
        let line = NKLine(NKRequest(typed: "aih ie h", fixed: [0: shiftA, 2: "P:?\"", 3: " ", 4: ",", 5: "é", 7: "?"],
                                    caps: [], exactShift: true, app: app))
        let who = app ?? "no app"
        expect(line.letters, "\(who): the ten keys are letters only")
        eq(String(line.compact), "AiH ,é ?", "\(who): Shift as before; a mark or accent fixed as it is given as itself")
        eq(line.allowed[1], Array("ikí"), "\(who): a key reads only its letters")
        eq(line.allowed[2], ["P"], "\(who): Shift on p: only its capital")
        eq(line.allowed[0], Array(shiftA), "\(who): capitals with accents stay")
        eq(line.allowed[4], [","], "\(who): a mark typed as it is stays")
        eq(line.allowed[7], ["?"], "\(who): a shifted mark typed as it is stays")
    }
    let loose = NKLine(NKRequest(typed: "ih", exactShift: false, app: "kitty"))
    eq(loose.allowed[0], Array("ikíIKÍ"), "Shift not told exactly: either case of the letters, no mark")
    eq(loose.allowed[1], ["p", "P"], "and p only p")
    // one hand within the ten keys: its keys read as that hand's map has them, its mirror's marks too (a mark typed with
    // one hand is its mirror's key); only the ten keys' columns around the run are letters only
    let hand = NKLine(try! NKRequest(["typed": "casa gei", "hands": [[0, 4, "left"]], "exact_shift": true]))
    expect(hand.letters && hand.allowed[0].contains(",") && hand.allowed[0].first == "c",
           "one hand within the ten keys: c, or its mirror , (\(hand.allowed[0]))")
    eq(hand.allowed[7], Array("ikí"), "one hand within the ten keys: the ten keys after the run are letters only")
    // the PC's other keys keep their own sets: one hand for good reads its mirror's marks as naimer-core's map has them
    let left = NKLine(NKRequest(typed: "c", exactShift: true, app: "kitty", map: NKMap.forHand("left")))
    expect(!left.letters && left.allowed[0].contains(","), "one hand for good: as before (\(left.allowed[0]))")
}

// ---- reading: the model's characters kept within each key, what you fixed kept

do {
    let s = Said()
    let reader = NKReader(decode: s.decode)
    // the model reads "ola" for "oaa"... and something no key reads in the middle
    s.answer = { _ in "lXá" }
    var out = reader.read(NKLine(NKRequest(typed: "oaa", exactShift: true)), context: "", personal: [], personalVersion: 0)
    eq(out, "laá", "a character the key cannot read becomes its key's own reading")
    // a word fixed by hand stays as fixed, whatever the model says
    s.answer = { _ in "lá oi" }
    out = reader.read(NKLine(NKRequest(typed: "oa oi", fixed: [0: "o", 1: "q"], exactShift: true)), context: "", personal: [],
                      personalVersion: 0)
    eq(out, "oq oi", "fixed by hand is kept")
    // the model's capital where Shift was not pressed is lower case
    s.answer = { _ in "Oi" }
    out = reader.read(NKLine(NKRequest(typed: "oi", exactShift: true)), context: "", personal: [], personalVersion: 0)
    eq(out, "oi", "no capital without Shift")
    // a wrong length falls back to the keys' own letters
    s.answer = { _ in "x" }
    out = reader.read(NKLine(NKRequest(typed: "ai", exactShift: true)), context: "", personal: [], personalVersion: 0)
    eq(out, "ai", "wrong length: the keys' letters")
    // a Return splits the line: each part read with what is before it
    s.calls = []
    s.answer = { k in k == "oi" ? "oi" : "tudo" }
    out = reader.read(NKLine(NKRequest(typed: "oi\ngneo", fixed: [2: "\n"], exactShift: true)), context: "ctx ", personal: ["p"],
                      personalVersion: 1)
    eq(out, "oi\ntudo", "both parts of the line")
    eq(s.calls.map { $0.keys }, ["oi", "gneo"], "each part on its own")
    eq(s.calls.last?.context ?? "", "ctx oi\n", "the second part reads the first as context")
    eq(s.calls.last?.personal ?? [], ["p"], "your lines are passed")
    // nothing to choose: no model
    s.calls = []
    out = reader.read(NKLine(NKRequest(typed: "a 1", fixed: [0: "á"], exactShift: true)), context: "", personal: [],
                      personalVersion: 1)
    eq(out, "á 1", "fixed and literal only")
    eq(s.calls.count, 0, "no model call when nothing is left to choose")
    // the same keys and context again: read once
    _ = reader.read(NKLine(NKRequest(typed: "oi", exactShift: true)), context: "z", personal: [], personalVersion: 2)
    _ = reader.read(NKLine(NKRequest(typed: "oi", exactShift: true)), context: "z", personal: [], personalVersion: 2)
    eq(s.calls.count, 1, "the same request is read once")
    // caps lock on p: its capital, the only letter it has; nothing left to ask
    s.calls = []
    s.answer = { _ in "?" }
    out = reader.read(NKLine(NKRequest(typed: "h", caps: [0], exactShift: true)), context: "", personal: [], personalVersion: 3)
    eq(out, "P", "caps lock on p: P")
    eq(s.calls.count, 0, "one letter: no model")

    // the ten keys: the model is asked for letters only, the PC's and the iPhone's alike; a mark it gives anyway becomes
    // its key's letter
    s.calls = []
    s.letters = []
    s.answer = { k in k == "gneo" ? "tud." : k == "gneo  gneo" ? "tud.  tud." : k == "Gneo genH" ? "Tudo bem?" : "x" }
    out = reader.read(NKLine(NKRequest(typed: "gneo", exactShift: true, app: "kitty")), context: "", personal: [],
                      personalVersion: 4)
    eq(out, "tudo", "the PC's keys: a mark the model gives anyway becomes its key's letter, the word as long")
    out = reader.read(NKLine(NKRequest(typed: "gneo", exactShift: true, app: "iphone")), context: "", personal: [],
                      personalVersion: 4)
    eq(out, "tudo", "the iPhone's: the same")
    eq(s.letters, [true], "asked once, letters only")
    out = reader.read(NKLine(NKRequest(typed: "gneo  gneo\n", fixed: [10: "\n"], exactShift: true, app: "iphone")),
                      context: "", personal: [], personalVersion: 4)
    eq(out, "tudo  tudo\n", "two spaces and a Return as typed, no mark")
    out = reader.read(NKLine(NKRequest(typed: "gneo genh", fixed: [0: "TGB", 8: "P:?\""], exactShift: true, app: "kitty")),
                      context: "", personal: [], personalVersion: 4)
    eq(out, "Tudo bemP", "Shift on p: P, not ?")
    // a mark typed with its own key (fixed as it is) reaches the model as itself and stays
    s.answer = { k in k == "gneo gen?" ? "tud. bem?" : "x" }
    out = reader.read(NKLine(NKRequest(typed: "gneo genh", fixed: [8: "?"], exactShift: true, app: "kitty")),
                      context: "", personal: [], personalVersion: 4)
    eq(s.calls.last?.keys ?? "", "gneo gen?", "the mark typed goes to the model as it is")
    eq(out, "tudo bem?", "the mark typed stays; the model's other mark becomes its key's letter")
}

// ---- other keys than the ten: naimer-core's maps, read by what each position may read

do {
    let all = NKMap.forHand("all")
    expect(!all.ten && NKMap.forHand(nil).ten && NKMap.forHand("both").ten, "26 keys are not the ten; no hand is")
    // with all 26 keys the name of qwerty's n is p, of a is a, of o is l, of c is c, of e is d
    eq(all.plain["p"] ?? [], ["n"], "26 keys: n reads only n")
    eq(all.plain["a"] ?? [], Array("aáàâã"), "26 keys: a reads its accented forms (Portuguese)")
    eq(all.plain["d"] ?? [], Array("eéê"), "26 keys: e")
    eq(all.plain["c"] ?? [], Array("cç"), "26 keys: c reads ç")
    eq(all.shifted["a"] ?? [], Array("AÁÀÂÃ"), "26 keys with Shift: the capitals")
    let left = NKMap.forHand("left")
    eq(left.plain["a"].map { Set($0) } ?? [], Set("a;':\""), "left hand: a, its mirror ; and the apostrophe")
    eq(left.plain["d"] ?? [], Array("ei"), "left hand: e or its mirror i")
    expect(left.plain["y"] == nil, "left hand: no key of the right half")
    eq(NKMap.right.plain["y"] ?? [], Array("hg"), "right hand: h or its mirror g")

    // a line with all 26 keys goes to the reading by allowed characters, never to the ten keys' reading
    let s = Said()
    var asked: [[Character]] = []
    let reader = NKReader(decode: s.decode, decodeAllowed: { a, _, _ in
        asked = a
        return "não"
    })
    var r = NKRequest(typed: "pal", map: all)
    var out = reader.read(NKLine(r), context: "", personal: [], personalVersion: 0)
    eq(out, "não", "26 keys: the reading by allowed characters")
    eq(asked, [["n"], Array("aáàâã"), Array("oóôõ")], "26 keys: each position its letter and accents")
    eq(s.calls.count, 0, "26 keys: the ten keys' reading is not asked")
    // a reading outside what a key reads falls back to the key's own letter
    let wrong = NKReader(decode: s.decode, decodeAllowed: { _, _, _ in "mxz" })
    eq(wrong.read(NKLine(r), context: "", personal: [], personalVersion: 0), "nao", "26 keys: no other letter")
    // Shift: naimer-core's set for the key
    r = NKRequest(typed: "pal", fixed: [0: "N"], map: all)
    out = NKReader(decode: s.decode, decodeAllowed: { _, _, _ in "não" }).read(NKLine(r), context: "", personal: [],
                                                                               personalVersion: 0)
    eq(out, "Não", "26 keys: Shift kept")
    // one letter without accents: nothing to choose, no reading asked
    var n = 0
    out = NKReader(decode: s.decode, decodeAllowed: { a, _, _ in n += 1; return String(a.map { $0[0] }) })
        .read(NKLine(NKRequest(typed: "iii", map: all)), context: "", personal: [], personalVersion: 0)
    eq(out, "kkk", "26 keys: letters without accents as typed")
    eq(n, 0, "26 keys: nothing to choose, nothing asked")

    // one hand alone for a while within the ten keys: its positions read with that hand's map, the rest as ten keys
    let h = try? NKRequest(["typed": "casa gen", "hands": [[0, 4, "left"]], "exact_shift": true])
    expect(h != nil, "hands parsed")
    if let h {
        let l = NKLine(h)
        expect(l.allowedOnly, "a line with one hand in it is read by allowed characters")
        eq(l.allowed[0], Array("c,<"), "left hand c: c or its mirror ,")
        eq(l.allowed[5], NKKeys.plainReads["g"]!, "after the run: the ten keys' column")
    }
    // a mark typed with one hand (its mirror's key) stays a mark; the ten keys after the run still no mark
    // (keys by naimer-core's names: the left hand's "cara," is c a f a c, the right's , h u h ,; then the ten keys'
    // "sei", whose i the model reads as ,)
    for (hand, typed) in [("left", "cafac sei"), ("right", ",huh, sei")] {
        let line = NKLine(try! NKRequest(["typed": typed, "hands": [[0, 5, hand]], "exact_shift": true, "context_app": "kitty"]))
        out = NKReader(decode: s.decode, decodeAllowed: { _, _, _ in "cara, se," })
            .read(line, context: "", personal: [], personalVersion: 0)
        eq(out, "cara, sei", "\(hand) hand: its mark as typed, the ten keys letters only")
    }
    let bad: [Any] = [[[0, 9, "left"]], [[0, 2, "left"], [1, 3, "right"]], [[0, 2, "all"]], [[2, 1, "left"]], "left"]
    for b in bad {
        expect((try? NKRequest(["typed": "casa", "hands": b])) == nil, "bad hands refused: \(b)")
    }
    expect((try? NKRequest(["typed": "pal", "hands": [[0, 1, "left"]]], map: all)) == nil, "no hands with 26 keys")

    // other readings with all 26 keys: the same letters, other accents (qwerty's l is named o)
    write("words-other.tsv", "lá\t900\t1\nlã\t25\t9\nai\t800\t2\naí\t300\t3\n")
    let lex = NKLexicon()
    lex.loadNow(tmp.appendingPathComponent("words-other.tsv"))
    let b = NKBridge(decode: s.decode, decodeAllowed: { a, _, _ in String(a.map { $0[0] }) },
                     personal: NKPersonal(support: nil, records: false), lexicon: lex, hand: .all)
    let alts = b.handle(["op": "alternatives", "id": 1, "typed": "oa", "exact_shift": true, "start": 0, "end": 2,
                         "n": 6])["alternatives"] as? [String] ?? []
    eq(alts, ["la", "lá", "lã"], "26 keys: alternatives keep the letters typed")
    let hello = b.helloLine
    eq((hello["hand"] as? [String: String])?["hand"] ?? "", "all", "hello: the keys it reads")
    expect(hello["hands"] == nil, "hello: no hands with 26 keys")
    let tenHello = NKBridge(decode: s.decode, personal: NKPersonal(support: nil, records: false), lexicon: nil).helloLine
    expect(tenHello["hand"] == nil && tenHello["hands"] as? Int == 1, "hello with the ten keys: hands taken")
    // one hand for good: words of either key, in turn (qwerty's i typed with its mirror e, named d)
    let lb = NKBridge(decode: s.decode, decodeAllowed: { a, _, _ in String(a.map { $0[0] }) },
                      personal: NKPersonal(support: nil, records: false), lexicon: lex, hand: .left)
    let la = lb.handle(["op": "alternatives", "id": 2, "typed": "ad", "exact_shift": true, "start": 0, "end": 2,
                        "n": 6])["alternatives"] as? [String] ?? []
    eq(la.first ?? "", "ae", "left hand: the reading first")
    expect(la.contains("ai") && la.contains("aí") == false, "left hand: the mirror's word, no accent it has not: \(la)")
}

// ---- context

do {
    var r = NKRequest(typed: "oi", context: "e aí ", app: "kitty")
    let above = NKAbove(app: "kitty", text: "Fulano: bom dia", before: "Olá! ")
    eq(NKContext.build(r, above: above), "Fulano: bom dia\nOlá! e aí ", "screen above, field before, then the run")
    eq(NKContext.build(r, above: NKAbove(app: "other", text: "x", before: "y")), "e aí ", "another app's screen is not read")
    r.fieldBefore = 3
    eq(NKContext.build(r, above: above), "e aí ", "the request carries the field already")
    eq(NKContext.join("bom dia, tudo", "tudo bem"), "bom dia, tudo bem", "the part read twice written once")
    eq(NKContext.join("abc", "c d"), "abcc d", "a short overlap is not taken for one")
    let long = String(repeating: "palavra ", count: 60)
    let t = NKContext.tail(long, 50)
    expect(t.count <= 50 && t.hasPrefix("palavra"), "the context is cut at a word's start: \(t)")
}

// ---- your lines: only typed prompts of the place's sources, and lines typed in that app

let support = newSupport("support")
write("apps.json", """
{"accents": true, "apps": {
  "kitty": {"on": true, "sources": ["claude"], "typed": true, "screen": true},
  "mail": {"on": true, "sources": [], "typed": false, "screen": false},
  "off": {"on": false, "sources": ["claude"], "typed": true}
}}
""", in: support)
write("prompts.jsonl", """
{"hash": "h1", "source": "claude", "kind": "typed", "time": 20, "text": "segundo  prompt", "fixed": "segundo prompt"}
{"hash": "h2", "source": "claude", "kind": "voice", "time": 5, "text": "falado"}
{"hash": "h3", "source": "claude", "kind": "other", "time": 6, "text": "colado"}
{"hash": "h4", "source": "codex", "kind": "typed", "time": 7, "text": "de outra fonte"}
{"hash": "h5", "source": "claude", "kind": "typed", "time": "1970-01-01T00:00:10Z", "text": "primeiro", "accented": "primeiro ok"}
{"hash": "h6", "source": "claude", "kind": "typed", "time": 30, "text": "pulado"}
{"hash": "h7", "source": "claude", "kind": "voice", "time": 40, "text": "virou digitado"}

""", in: support)
write("prompts-edits.json", """
{"h6": {"skip": true}, "h7": {"kind": "typed", "text": "editado"}}
""", in: support)
write("typed.jsonl", """
{"time": "x", "text": "linha no kitty", "ended": true, "kind": "app:kitty"}
{"time": "x", "text": "linha sem fim", "ended": false, "kind": "app:kitty"}
{"time": "x", "text": "linha no mail", "ended": true, "kind": "app:mail"}
{"time": "x", "text": "linha qualquer", "ended": true}

""", in: support)

do {
    let p = NKPersonal(support: support, records: true)
    p.use(app: "kitty")
    eq(p.lines, ["primeiro ok", "segundo prompt", "editado", "linha no kitty"],
       "typed prompts of the place's sources, oldest first, then its typed lines")
    expect(p.typedAllowed && p.screenAllowed, "kitty keeps typed lines and reads the screen")
    p.use(app: "mail")
    eq(p.lines, [], "a place that keeps no typed lines and has no sources")
    expect(!p.screenAllowed, "mail's screen is not read")
    p.use(app: "off")
    eq(p.lines, [], "a place switched off gives nothing")
    p.use(app: "unknown")
    eq(p.lines, [], "an app without a place gives nothing")
    expect(p.screenAllowed && !p.typedAllowed, "an app without a place: screen as the front end reads it, nothing kept")

    // learning: only for a place that keeps typed lines
    p.use(app: "kitty")
    let v = p.version
    expect(p.learn(text: "oq vc acha disso", corrected: [[0, "lá"]], ended: true), "a finished line in kitty is learned")
    expect(p.lines.last == "oq vc acha disso" && p.version > v, "and read from now on")
    expect(!p.learn(text: "meio da linha", corrected: [], ended: false), "an unfinished line is not")
    expect(!p.learn(text: "palavra", corrected: [], ended: true), "one word is not kept (record.py)")
    expect(!p.learn(text: "123 456 789", corrected: [], ended: true), "a number is not kept")
    p.use(app: "mail")
    expect(!p.learn(text: "linha no email", corrected: [], ended: true), "mail keeps no typed lines")
    p.use(app: "unknown")
    expect(!p.learn(text: "linha sem lugar", corrected: [], ended: true), "an app without a place learns nothing")
    let typed = try! String(contentsOf: support.appendingPathComponent("typed.jsonl"), encoding: .utf8)
    let last = typed.split(separator: "\n").last.map(String.init) ?? ""
    let rec = (try? JSONSerialization.jsonObject(with: Data(last.utf8))) as? [String: Any] ?? [:]
    eq(rec["text"] as? String ?? "", "oq vc acha disso", "kept in typed.jsonl")
    eq(rec["kind"] as? String ?? "", "app:kitty", "with its place, as record.py writes it")
    expect(rec["ended"] as? Bool == true && rec["corrected"] != nil && (rec["time"] as? String)?.count ?? 0 >= 20,
           "ended, corrected and the time")
    expect(!typed.contains("linha no email") && !typed.contains("linha sem lugar"), "nothing else written")
    // a typed.jsonl it makes itself is private
    let fresh = newSupport("fresh")
    write("apps.json", #"{"apps": {"kitty": {"on": true}}}"#, in: fresh)
    let q = NKPersonal(support: fresh, records: true)
    q.use(app: "kitty")
    expect(q.learn(text: "uma linha nova", corrected: [], ended: true), "learned where typed.jsonl is new")
    let fm = (try? FileManager.default.attributesOfItem(atPath: fresh.appendingPathComponent("typed.jsonl").path))?[
        .posixPermissions] as? NSNumber
    eq(fm?.intValue ?? 0, 0o600, "typed.jsonl is private")
    // learning switched off
    write("learning-off", "", in: fresh)
    q.use(app: "kitty")
    expect(!q.learn(text: "outra linha nova", corrected: [], ended: true), "learning off: nothing learned")
    // evaluations: nothing written, still read
    let r = NKPersonal(support: support, records: false)
    r.use(app: "kitty")
    let before = try! String(contentsOf: support.appendingPathComponent("typed.jsonl"), encoding: .utf8)
    expect(r.learn(text: "só na memória", corrected: [], ended: true), "learned in memory")
    eq(try! String(contentsOf: support.appendingPathComponent("typed.jsonl"), encoding: .utf8), before,
       "HOMEROW_RECORD=0 writes nothing")
    // the words of your lines by their keys
    eq(p.words(code: NKKeys.code("oq")), [], "mail has none")
    let k = NKPersonal(support: support, records: false)
    k.use(app: "kitty")
    eq(k.words(code: NKKeys.code("oq")), ["oq"], "a word of your lines found by its keys")
}

// ---- the bridge: every op

let words = tmp.appendingPathComponent("words.tsv")
write("words.tsv", "# comment\nlá\t900\t1\nlã\t25\t9\naí\t300\t3\nai\t800\t2\nok\t30\t5\nbem\t700\t4\ntem\t600\t6\nlâ\t3\t99\n")

do {
    let s = Said()
    s.answer = { k in k == "oa" ? "lá" : k == "ai" ? "ai" : k == "genH" ? "bem?" : String(repeating: "x", count: k.count) }
    let lex = NKLexicon()
    lex.loadNow(words)
    let p = NKPersonal(support: support, records: false)
    let b = NKBridge(decode: s.decode, personal: p, lexicon: lex)
    eq(b.handle(["op": "ping", "id": 1])["ok"] as? Bool ?? false, true, "ping")
    let d = b.handle(["op": "decode", "id": 2, "typed": "oa", "fixed": [String: Any](), "exact_shift": true, "context": "",
                      "context_app": "kitty"])
    eq(d["text"] as? String ?? "", "lá", "decode")
    eq(d["by"] as? String ?? "", "tiny", "decode says who read it")
    eq(d["id"] as? Int ?? 0, 2, "decode keeps the id")
    expect(s.calls.last?.personal.contains("linha no kitty") ?? false, "the app's own lines go to the model")
    let a = b.handle(["op": "alternatives", "id": 3, "typed": "oa", "fixed": [String: Any](), "exact_shift": true,
                      "context_app": "kitty", "start": 0, "end": 2, "n": 6])["alternatives"] as? [String] ?? []
    eq(a.first ?? "", "lá", "alternatives start with the reading")
    expect(a.contains("oq") && a.contains("lã"), "then your words and the list's: \(a)")
    expect(a.firstIndex(of: "oq")! < a.firstIndex(of: "lã")!, "yours before the list's")
    let capital = b.handle(["op": "alternatives", "id": 4, "typed": "oa", "fixed": ["0": "OL.ÓÔÕ>"], "exact_shift": true,
                            "context_app": "kitty", "start": 0, "end": 2, "n": 6])["alternatives"] as? [String] ?? []
    expect(capital.allSatisfy { $0.first?.isUppercase ?? false }, "alternatives keep the capital: \(capital)")
    let pinned = b.handle(["op": "alternatives", "id": 5, "typed": "ai", "fixed": ["1": "í"], "exact_shift": true,
                           "context_app": "kitty", "start": 0, "end": 2, "n": 6])["alternatives"] as? [String] ?? []
    eq(pinned, ["aí"], "a letter fixed by hand stays in every alternative")
    // the ten keys, the PC's and the iPhone's: no mark the person did not type; the marks they typed stay
    for app in ["kitty", "iphone"] {
        s.answer = { k in k == "genH" ? "bem?" : k == "oa" ? "lá" : String(repeating: "x", count: k.count) }
        let shifted = b.handle(["op": "alternatives", "id": 16, "typed": "genh", "fixed": ["3": "P:?\""], "exact_shift": true,
                                "context_app": app, "start": 0, "end": 4, "n": 6])["alternatives"] as? [String] ?? []
        expect(!shifted.isEmpty && shifted.allSatisfy { $0.count == 4 && $0.allSatisfy(\.isLetter) },
               "\(app): alternatives of letters only, as long as the keys: \(shifted)")
        s.answer = { k in k == "gen?" ? "bem?" : k == "oa" ? "lá" : String(repeating: "x", count: k.count) }
        let typedMark = b.handle(["op": "alternatives", "id": 18, "typed": "genh", "fixed": ["3": "?"], "exact_shift": true,
                                  "context_app": app, "start": 0, "end": 4, "n": 6])["alternatives"] as? [String] ?? []
        eq(typedMark, ["bem?", "tem?"], "\(app): a mark typed as it is stays in every alternative")
        eq(s.letters.last ?? false, true, "\(app): its line is read letters only")
    }
    s.answer = { k in k == "oa" ? "lá" : k == "ai" ? "ai" : String(repeating: "x", count: k.count) }
    eq(b.handle(["op": "decode", "id": 6, "typed": 3])["error"] as? String ?? "", "TypeError", "bad decode")
    eq(b.handle(["op": "case", "id": 7])["error"] as? String ?? "", "UnknownOp", "cases are not kept")
    eq(b.handle(["op": "learn", "id": 8, "text": "a\nb"])["error"] as? String ?? "", "BadLearn", "a learned line has no Return")
    eq(b.handle(["op": "learn", "id": 9, "text": "a b", "corrected": [5]])["error"] as? String ?? "", "BadLearn",
       "a corrected word past the line")
    eq(b.handle(["op": "learn", "id": 10, "text": "a b c", "corrected": [[1, "x"]], "ended": true])["learned"] as? Int ?? -1, 0,
       "learn answers")
    // the screen: read for the app it belongs to, not where the place says no
    s.calls = []
    _ = b.handle(["op": "above", "id": 11, "text": "", "before": "oq houve? ", "app": "kitty"])
    _ = b.handle(["op": "decode", "id": 12, "typed": "ai", "exact_shift": true, "context_app": "kitty"])
    eq(s.calls.last?.context ?? "", "oq houve? ", "the field's text before the cursor is the context")
    _ = b.handle(["op": "above", "id": 13, "text": "segredo", "before": "segredo ", "app": "mail"])
    expect(b.above == nil, "mail's screen is not kept")
    _ = b.handle(["op": "above", "id": 14, "text": "", "before": "", "app": "kitty"])
    expect(b.above == nil, "an empty screen drops what was read")
    eq(b.handle(["op": "decode", "id": 15, "typed": "", "context_app": "kitty"])["text"] as? String ?? "x", "", "no keys: nothing")
}

// ---- the batch: older readings skipped, a line's end never

do {
    let s = Said()
    let b = NKBridge(decode: s.decode, personal: NKPersonal(support: nil, records: false), lexicon: nil)
    let serve = NKServe(bridge: b, out: -1)
    let lines = [#"{"op":"decode","id":1,"typed":"a"}"#, #"{"op":"decode","id":2,"typed":"a\n"}"#, "not json",
                 #"{"op":"ping","id":3}"#, #"{"op":"decode","id":4,"typed":"ai"}"#, "  "].map { Data($0.utf8) }
    let out = serve.answer(lines)
    eq(out.count, 5, "one answer a request, none for a blank line")
    eq(out[0]["skipped"] as? Bool ?? false, true, "an older reading is skipped")
    expect(out[1]["text"] != nil, "a line's end is read")
    eq(out[2]["error"] as? String ?? "", "BadRequest", "not JSON")
    eq(out[4]["text"] as? String ?? "", "ai", "the newest reading")
}

// ---- the word list

do {
    let m = NKLexicon.read(words)
    eq(m[NKKeys.code("la")] ?? [], ["lá", "lã"], "commonest first, the rare left out")
    eq(m[NKKeys.code("ai")] ?? [], ["ai", "aí"], "accents apart")
}

try? FileManager.default.removeItem(at: tmp)
print("\(checks - failures) of \(checks) checks passed")
exit(failures == 0 ? 0 : 1)
