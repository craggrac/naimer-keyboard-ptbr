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
    var answer: (String) -> String = { $0 }
    lazy var decode: NKReader.Decode = { [unowned self] k, c, p in
        self.calls.append((k, c, p))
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
    eq(l.allowed[1], Array("ik,í"), "unshifted key reads only its own characters")
    eq(l.allowed[3], ["3"], "a literal stands")
    let caps = NKLine(NKRequest(typed: "oh", caps: [0, 1], exactShift: true))
    eq(String(caps.compact), "OH", "caps lock is shifted for the model")
    eq(caps.allowed[1], Array("p;/'".map { $0.isLetter ? NKKeys.upper($0) : $0 }), "caps lock keeps punctuation unshifted")
    let bad = NKRequest(typed: "a", fixed: [0: "QW"], exactShift: true)
    eq(bad.fixed[0] ?? [], ["Q"], "a set keeps only what the key reads")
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
    // caps lock: a shifted symbol from the model is its key's own character
    s.answer = { _ in "?" }
    out = reader.read(NKLine(NKRequest(typed: "h", caps: [0], exactShift: true)), context: "", personal: [], personalVersion: 3)
    eq(out, "/", "caps lock does not shift punctuation")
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
    let marked = b.handle(["op": "alternatives", "id": 16, "typed": "genh", "fixed": ["3": "P:?\""], "exact_shift": true,
                           "context_app": "kitty", "start": 0, "end": 4, "n": 6])["alternatives"] as? [String] ?? []
    eq(marked, ["bem?", "tem?"], "a word read with its punctuation: the other words, the same punctuation")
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
