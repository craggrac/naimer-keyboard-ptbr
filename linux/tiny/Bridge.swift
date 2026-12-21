// What naimer-core asks the decoder (app/Sources/Core/Decoder.swift, the protocol of decoder/homerow/server.py), answered
// with the tiny model: each request's keys turned into its compact form (research/tiny/cols.py: a key as its home-key
// letter, upper case when shifted, spaces and the characters no column holds as they are), the model's reading put back
// within what each key may read, and what you fixed by hand kept as you fixed it.
import Foundation

/// The part of a request the tiny model needs.
struct NKRequest {
    var typed: [Character]
    // what a position may read: one character (picked or fixed by hand, or a character typed as it is) or a set (Shift)
    var fixed: [Int: [Character]] = [:]
    var caps: Set<Int> = []
    var exactShift = true
    var context = ""
    var app: String?
    var fieldBefore = 0

    struct Bad: Error {}

    init(typed: String, fixed: [Int: String] = [:], caps: Set<Int> = [], exactShift: Bool = true, context: String = "",
         app: String? = nil, fieldBefore: Int = 0) {
        self.typed = Array(typed)
        self.fixed = Self.parseFixed(fixed, self.typed)
        self.caps = caps.filter { $0 >= 0 && $0 < self.typed.count && NKKeys.homeSet.contains(self.typed[$0]) }
        self.exactShift = exactShift
        self.context = context
        self.app = app
        self.fieldBefore = fieldBefore
    }

    init(_ m: [String: Any]) throws {
        guard let typed = m["typed"] as? String else { throw Bad() }
        let context = m["context"] ?? ""
        guard let ctx = context as? String else { throw Bad() }
        var fixed: [Int: String] = [:]
        if let f = m["fixed"] as? [String: Any] {
            for (k, v) in f { if let i = Int(k), let s = v as? String { fixed[i] = s } }
        }
        var caps: Set<Int> = []
        if let c = m["caps"] as? [Any] { for x in c { if let n = x as? NSNumber { caps.insert(n.intValue) } } }
        self.init(typed: typed, fixed: fixed, caps: caps, exactShift: (m["exact_shift"] as? Bool) ?? false, context: ctx,
                  app: m["context_app"] as? String, fieldBefore: (m["field_before"] as? NSNumber)?.intValue ?? 0)
    }

    // as server.py's parse_fixed: one character stands as it is; of a set, only what the key may read
    static func parseFixed(_ raw: [Int: String], _ typed: [Character]) -> [Int: [Character]] {
        var out: [Int: [Character]] = [:]
        for (i, v) in raw where i >= 0 && i < typed.count && !v.isEmpty {
            let chars = Array(v)
            if chars.count == 1 { out[i] = chars; continue }
            let k = typed[i]
            var seen = Set<Character>()
            let ok = chars.filter { c in
                guard seen.insert(c).inserted else { return false }
                if let reads = NKKeys.columns[k] { return NKKeys.keyOf[c] == k && (reads.contains(c) || NKKeys.isShifted(c)) }
                return c == k
            }
            if !ok.isEmpty { out[i] = ok }
        }
        return out
    }
}

/// A line as the model reads it: the compact keys, and what each position may read (nil: anything the key reads).
struct NKLine {
    var compact: [Character]
    var allowed: [[Character]]

    init(_ r: NKRequest) {
        compact = []
        allowed = []
        compact.reserveCapacity(r.typed.count)
        allowed.reserveCapacity(r.typed.count)
        for (i, c) in r.typed.enumerated() {
            guard NKKeys.homeSet.contains(c) else {
                // a space, a Return or a character typed as it is
                compact.append(c)
                allowed.append([r.fixed[i]?.first ?? c])
                continue
            }
            let f = r.fixed[i]
            let shifted: Bool
            let can: [Character]
            if let f, f.count == 1 {
                can = f
                shifted = NKKeys.isShifted(f[0])
            } else if let f {
                can = f
                let upper = f.contains { $0.isLetter && $0.isUppercase }, lower = f.contains { $0.isLetter && $0.isLowercase }
                shifted = f.allSatisfy(NKKeys.isShifted) || (upper && !lower)
            } else if r.caps.contains(i) {
                can = NKKeys.capsReads[c]!
                shifted = true
            } else {
                can = r.exactShift ? NKKeys.plainReads[c]! : NKKeys.plainReads[c]! + NKKeys.shiftReads[c]!
                shifted = false
            }
            compact.append(shifted ? NKKeys.upper(c) : c)
            allowed.append(can)
        }
    }

    /// the reading of position i when the model's is not one of its own: the key's letter, as Shift has it
    func fallback(_ i: Int) -> Character {
        let k = compact[i]
        if let c = NKKeys.fit(k, allowed[i]) { return c }
        return allowed[i].first ?? k
    }
}

/// The model's reading of whole lines, kept within what each key may read; the last few kept for the same request.
final class NKReader {
    typealias Decode = (_ keys: String, _ context: String, _ personal: [String]) -> String
    private let decode: Decode
    private var kept: [String: String] = [:]
    private var keptOrder: [String] = []
    static let keep = 16
    private(set) var modelCalls = 0

    init(decode: @escaping Decode) { self.decode = decode }

    func read(_ line: NKLine, context: String, personal: [String], personalVersion: Int) -> String {
        var out: [Character] = []
        out.reserveCapacity(line.compact.count)
        var ctx = context
        var a = 0
        let n = line.compact.count
        while a <= n {
            var b = a
            while b < n && line.compact[b] != "\n" { b += 1 }
            if b > a {
                let piece = readPiece(line, a, b, ctx, personal, personalVersion)
                out += piece
                ctx += String(piece)
            }
            if b < n {
                out.append("\n")
                ctx += "\n"
            }
            a = b + 1
        }
        return String(out)
    }

    private func readPiece(_ line: NKLine, _ a: Int, _ b: Int, _ ctx: String, _ personal: [String], _ version: Int) -> [Character] {
        // nothing left to choose (spaces, characters typed as they are, readings fixed by hand): no model
        guard (a..<b).contains(where: { line.allowed[$0].count > 1 }) else { return (a..<b).map { line.allowed[$0][0] } }
        let keys = String(line.compact[a..<b])
        let id = "\(version)\u{1}\(ctx)\u{1}\(keys)"
        let said: String
        if let k = kept[id] {
            said = k
        } else {
            modelCalls += 1
            said = decode(keys, ctx, personal)
            kept[id] = said
            keptOrder.append(id)
            if keptOrder.count > Self.keep { kept[keptOrder.removeFirst()] = nil }
        }
        var x = Array(said)
        if x.count != b - a { x = (a..<b).map(line.fallback) }
        for j in 0..<x.count {
            let i = a + j
            x[j] = NKKeys.fit(x[j], line.allowed[i]) ?? line.fallback(i)
        }
        return x
    }
}

/// The text on screen before the line, as read last (screen.py through naimer-core's "above"): the field's text before
/// the cursor and the text shown above the field.
struct NKAbove {
    var app: String?
    var text: String
    var before: String
}

enum NKContext {
    static let limit = 256
    static let aboveLimit = 160

    /// the plain text right before the keys: the run's own text, after the field's text and the text above it (read
    /// for the same app, when the request does not carry the field's text already)
    static func build(_ r: NKRequest, above: NKAbove?, limit: Int = limit) -> String {
        var ctx = r.context
        if let above, above.app == r.app, r.fieldBefore == 0 {
            ctx = join(above.before, ctx)
            let shown = above.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !shown.isEmpty && ctx.count < limit {
                ctx = String(shown.suffix(aboveLimit)) + "\n" + ctx
            }
        }
        return tail(ctx, limit)
    }

    /// a then b, the part b starts with that a already ends with written once (the field read after the run began)
    static func join(_ a: String, _ b: String) -> String {
        if a.isEmpty { return b }
        if b.isEmpty || a.hasSuffix(b) { return a }
        let x = Array(a), y = Array(b)
        var k = min(x.count, y.count)
        while k >= min(4, y.count) && k > 0 {
            if x[(x.count - k)...] == y[..<k] { return String(x) + String(y[k...]) }
            k -= 1
        }
        return a + b
    }

    /// the last `limit` characters, from a word's start when cut
    static func tail(_ s: String, _ limit: Int) -> String {
        guard s.count > limit else { return s }
        let t = s.suffix(limit)
        if let sp = t.firstIndex(where: { $0 == " " || $0 == "\n" }), t.index(after: sp) < t.endIndex {
            return String(t[t.index(after: sp)...])
        }
        return String(t)
    }
}

/// Every request naimer-core sends, answered as server.py answers it.
final class NKBridge {
    let reader: NKReader
    let personal: NKPersonal
    let lexicon: NKLexicon?
    private(set) var above: NKAbove?
    private(set) var app: String?

    init(decode: @escaping NKReader.Decode, personal: NKPersonal, lexicon: NKLexicon?) {
        reader = NKReader(decode: decode)
        self.personal = personal
        self.lexicon = lexicon
    }

    static let hello: [String: Any] = [
        "ready": true, "decoder": "tiny", "fixed": true, "alternatives": true, "live": true, "finals": false,
        // what it learns is kept in typed.jsonl at once: naimer-core does not send it again after a restart
        "learn_file": true,
    ]

    func handle(_ m: [String: Any]) -> [String: Any] {
        let id: Any = m["id"] ?? NSNull()
        let t = DispatchTime.now().uptimeNanoseconds
        func ms() -> Double { (Double(DispatchTime.now().uptimeNanoseconds - t) / 1e4).rounded() / 100 }
        switch m["op"] as? String {
        case "ping":
            return ["id": id, "ok": true]
        case "decode":
            guard let r = try? NKRequest(m) else { return ["id": id, "error": "TypeError"] }
            let text = read(r)
            return ["id": id, "text": text, "ms": ms(), "by": "tiny"]
        case "alternatives":
            guard let r = try? NKRequest(m), let s = (m["start"] as? NSNumber)?.intValue, let e = (m["end"] as? NSNumber)?.intValue
            else { return ["id": id, "error": "TypeError"] }
            let n = (m["n"] as? NSNumber)?.intValue ?? 6
            return ["id": id, "alternatives": alternatives(r, start: s, end: e, n: n), "ms": ms()]
        case "learn":
            guard let text = m["text"] as? String, !text.contains("\n"), let corrected = (m["corrected"] ?? []) as? [Any]
            else { return ["id": id, "error": "BadLearn"] }
            let n = text.split(whereSeparator: { $0 == " " }).count
            for c in corrected {
                let i = ((c as? [Any])?.first as? NSNumber)?.intValue ?? (c as? NSNumber)?.intValue
                guard let i, i >= 0, i < n else { return ["id": id, "error": "BadLearn"] }
            }
            personal.use(app: app)
            personal.learn(text: text, corrected: corrected, ended: (m["ended"] as? Bool) ?? true)
            return ["id": id, "learned": 0]
        case "above":
            guard let text = (m["text"] ?? "") as? String, let before = (m["before"] ?? "") as? String,
                  (m["after"] ?? "") is String else { return ["id": id, "error": "BadAbove"] }
            let app = m["app"] as? String
            personal.use(app: app)
            // nothing read where the app's place says not to read the screen
            above = (text.isEmpty && before.isEmpty) || !personal.screenAllowed ? nil : NKAbove(app: app, text: text, before: before)
            return ["id": id, "ok": true]
        default:
            return ["id": id, "error": "UnknownOp"]
        }
    }

    func read(_ r: NKRequest) -> String {
        if r.typed.isEmpty { return "" }
        app = r.app
        personal.use(app: r.app)
        return reader.read(NKLine(r), context: NKContext.build(r, above: above), personal: personal.lines,
                           personalVersion: personal.version)
    }

    /// the word typed at start..<end as read now, then the other words its keys may read: yours first (from the lines
    /// of this app's place), then the commonest
    func alternatives(_ r: NKRequest, start: Int, end: Int, n: Int) -> [String] {
        let a = max(0, start), b = min(r.typed.count, end)
        guard b > a, n > 0 else { return [] }
        let line = NKLine(r)
        let text = Array(read(r))
        var out = [String(text[a..<b])]
        guard !r.typed[a..<b].contains(where: { $0 == " " || $0 == "\n" }) else { return out }
        // the punctuation the word ends with as read ("bem?"): the words for the keys before it, then the same marks
        var e = b
        while e > a + 1 && !text[e - 1].isLetter && !text[e - 1].isNumber { e -= 1 }
        let marks = String(text[e..<b])
        let code = String(r.typed[a..<e])
        for w in personal.words(code: code) + (lexicon?.words(code: code) ?? []) {
            guard out.count < n else { break }
            let x = Array(w)
            guard x.count == e - a else { continue }
            var y: [Character] = []
            for (j, c) in x.enumerated() {
                guard let f = NKKeys.fit(c, line.allowed[a + j]) else { break }
                y.append(f)
            }
            guard y.count == x.count else { continue }
            let s = String(y) + marks
            if !out.contains(s) { out.append(s) }
        }
        return Array(out.prefix(n))
    }
}
