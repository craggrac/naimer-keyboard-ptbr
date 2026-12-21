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
    // the keys in use (the ten, all 26 or one hand), and the positions typed by one hand alone within the ten keys
    var map = NKMap.tenKeys
    var hands: [Int: Hand] = [:]

    struct Bad: Error {}
    struct BadHands: Error {}

    init(typed: String, fixed: [Int: String] = [:], caps: Set<Int> = [], exactShift: Bool = true, context: String = "",
         app: String? = nil, fieldBefore: Int = 0, map: NKMap = .tenKeys, hands: [Int: Hand] = [:]) {
        self.typed = Array(typed)
        self.map = map
        self.hands = hands
        self.fixed = Self.parseFixed(fixed, self.typed, mapAt)
        self.caps = caps.filter { $0 >= 0 && $0 < self.typed.count && mapAt($0).plain[self.typed[$0]] != nil }
        self.exactShift = exactShift
        self.context = context
        self.app = app
        self.fieldBefore = fieldBefore
    }

    init(_ m: [String: Any], map: NKMap = .tenKeys) throws {
        guard let typed = m["typed"] as? String else { throw Bad() }
        let context = m["context"] ?? ""
        guard let ctx = context as? String else { throw Bad() }
        var fixed: [Int: String] = [:]
        if let f = m["fixed"] as? [String: Any] {
            for (k, v) in f { if let i = Int(k), let s = v as? String { fixed[i] = s } }
        }
        var caps: Set<Int> = []
        if let c = m["caps"] as? [Any] { for x in c { if let n = x as? NSNumber { caps.insert(n.intValue) } } }
        let hands = try Self.parseHands(m["hands"], count: typed.count, map: map)
        self.init(typed: typed, fixed: fixed, caps: caps, exactShift: (m["exact_shift"] as? Bool) ?? false, context: ctx,
                  app: m["context_app"] as? String, fieldBefore: (m["field_before"] as? NSNumber)?.intValue ?? 0, map: map,
                  hands: hands)
    }

    /// the keys position i was typed with
    func mapAt(_ i: Int) -> NKMap {
        switch hands[i] {
        case .left?: return .left
        case .right?: return .right
        default: return map
        }
    }

    /// what is read other than by the ten keys as they are: all 26 keys, one hand
    var allowedOnly: Bool { !map.ten || !hands.isEmpty }

    /// the place naimer-core gives the iPhone keyboard's keys (linux/core/LinuxEngine.swift phoneApp)
    static let phoneApp = "iphone"
    /// letters only: the ten keys (the PC's and the iPhone's) read only their columns' letters, never a mark; a mark goes
    /// in only as typed (its own key, the iPhone's 123 plane), fixed as it is. The PC's other keys (all 26, one hand for
    /// good) keep their own sets.
    var letters: Bool { map.ten || app == Self.phoneApp }

    /// letters only at position i: a key of the ten read as its column. A key typed by one hand alone within the ten
    /// keys (hands) reads as that hand's map has it, its mirror's marks too, as one hand for good does.
    func lettersAt(_ i: Int) -> Bool { letters && hands[i] == nil }

    // as handrun.py's runs: [[start, end, "left"|"right"]...], within the keys typed, none over another; taken with the ten
    // keys only (the hello says so: "hands": 1)
    static func parseHands(_ v: Any?, count: Int, map: NKMap) throws -> [Int: Hand] {
        guard let v, !(v is NSNull) else { return [:] }
        guard map.ten, let list = v as? [Any] else { throw BadHands() }
        var out: [Int: Hand] = [:]
        for x in list {
            guard let r = x as? [Any], r.count == 3, let s = (r[0] as? NSNumber)?.intValue, let e = (r[1] as? NSNumber)?.intValue,
                  let h = (r[2] as? String).flatMap(Hand.init(rawValue:)), h != .all, 0 <= s, s < e, e <= count
            else { throw BadHands() }
            for i in s..<e {
                guard out.updateValue(h, forKey: i) == nil else { throw BadHands() }
            }
        }
        return out
    }

    // as server.py's parse_fixed: one character stands as it is; of a set, only what the key may read
    static func parseFixed(_ raw: [Int: String], _ typed: [Character], _ mapAt: (Int) -> NKMap = { _ in .tenKeys })
        -> [Int: [Character]] {
        var out: [Int: [Character]] = [:]
        for (i, v) in raw where i >= 0 && i < typed.count && !v.isEmpty {
            let chars = Array(v)
            if chars.count == 1 { out[i] = chars; continue }
            let k = typed[i], m = mapAt(i)
            var seen = Set<Character>()
            let ok = chars.filter { c in
                guard seen.insert(c).inserted else { return false }
                if let reads = m.plain[k] { return m.keyOf[c] == k && (reads.contains(c) || NKKeys.isShifted(c)) }
                return c == k
            }
            if !ok.isEmpty { out[i] = ok }
        }
        return out
    }
}

/// A line as the model reads it: the compact keys, and what each position may read (nil: anything the key reads).
/// A line with other keys than the ten (all 26, one hand) is read by what each position may read alone (allowedOnly).
/// Letters only (the ten keys' columns, not a run of one hand within them): a key reads only its letters, and a
/// character fixed as it is is given to the model as itself (TinyDecoder holds it and reads its column).
struct NKLine {
    var compact: [Character]
    var allowed: [[Character]]
    var allowedOnly = false
    var letters = false

    init(_ r: NKRequest) {
        compact = []
        allowed = []
        allowedOnly = r.allowedOnly
        letters = r.letters
        compact.reserveCapacity(r.typed.count)
        allowed.reserveCapacity(r.typed.count)
        for (i, c) in r.typed.enumerated() {
            let m = r.mapAt(i)
            guard let plain = m.plain[c] else {
                // a space, a Return or a character typed as it is
                compact.append(c)
                allowed.append([r.fixed[i]?.first ?? c])
                continue
            }
            let f = r.fixed[i]
            let shifted: Bool
            var can: [Character]
            if let f, f.count == 1 {
                can = f
                shifted = NKKeys.isShifted(f[0])
            } else if let f {
                can = f
                let upper = f.contains { $0.isLetter && $0.isUppercase }, lower = f.contains { $0.isLetter && $0.isLowercase }
                shifted = f.allSatisfy(NKKeys.isShifted) || (upper && !lower)
            } else if r.caps.contains(i) {
                can = m.caps[c]!
                shifted = true
            } else {
                can = r.exactShift ? plain : plain + m.shifted[c]!
                shifted = false
            }
            if r.lettersAt(i) {
                if let f, f.count == 1 {
                    // fixed as it is (a mark, an accented letter): the model reads it as it stands
                    if NKKeys.keyOf[f[0]] != nil && !NKKeys.homeSet.contains(NKKeys.lower(f[0])) {
                        compact.append(f[0])
                        allowed.append(can)
                        continue
                    }
                } else {
                    let only = can.filter(\.isLetter)
                    if !only.isEmpty { can = only }
                }
            }
            compact.append(shifted ? NKKeys.upper(c) : c)
            allowed.append(can)
        }
    }

    /// the reading of position i when the model's is not one of its own: the key's letter, as Shift has it
    func fallback(_ i: Int) -> Character {
        // naimer-core's sets start with the key's own character
        if allowedOnly { return allowed[i].first ?? compact[i] }
        let k = compact[i]
        if let c = NKKeys.fit(k, allowed[i]) { return c }
        return allowed[i].first ?? k
    }
}

/// The model's reading of whole lines, kept within what each key may read; the last few kept for the same request.
final class NKReader {
    /// TinyDecoder.decode: letters only, or every reading of the keys
    typealias Decode = (_ keys: String, _ context: String, _ personal: [String], _ letters: Bool) -> String
    /// TinyDecoder.decode(allowed:) (linux/tiny/Allowed.swift): what each position may read, not keys
    typealias DecodeAllowed = (_ allowed: [[Character]], _ context: String, _ personal: [String]) -> String
    private let decode: Decode
    private let decodeAllowed: DecodeAllowed?
    private var kept: [String: String] = [:]
    private var keptOrder: [String] = []
    static let keep = 16
    private(set) var modelCalls = 0

    init(decode: @escaping Decode, decodeAllowed: DecodeAllowed? = nil) {
        self.decode = decode
        self.decodeAllowed = decodeAllowed
    }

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
        let only = line.allowedOnly ? (a..<b).map { String(line.allowed[$0]) }.joined(separator: "\u{2}") : ""
        let id = "\(version)\u{1}\(line.letters ? "L" : "")\u{1}\(ctx)\u{1}\(keys)\u{1}\(only)"
        let said: String
        if let k = kept[id] {
            said = k
        } else if line.allowedOnly {
            modelCalls += 1
            said = decodeAllowed?(Array(line.allowed[a..<b]), ctx, personal) ?? String((a..<b).map(line.fallback))
            kept[id] = said
            keptOrder.append(id)
            if keptOrder.count > Self.keep { kept[keptOrder.removeFirst()] = nil }
        } else {
            modelCalls += 1
            said = decode(keys, ctx, personal, line.letters)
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

    // the keys naimer-core reads (HOMEROW_HAND): the ten, all 26 or one hand for good
    let map: NKMap
    let hand: Hand?

    init(decode: @escaping NKReader.Decode, decodeAllowed: NKReader.DecodeAllowed? = nil, personal: NKPersonal,
         lexicon: NKLexicon?, hand: Hand? = nil) {
        reader = NKReader(decode: decode, decodeAllowed: decodeAllowed)
        self.personal = personal
        self.lexicon = lexicon
        self.hand = hand
        map = hand.map { NKMap(KeyMap.linux(hand: $0.rawValue)) } ?? .tenKeys
    }

    static let hello: [String: Any] = [
        "ready": true, "decoder": "tiny", "fixed": true, "alternatives": true, "live": true, "finals": false,
        // what it learns is kept in typed.jsonl at once: naimer-core does not send it again after a restart
        "learn_file": true,
    ]

    /// the hello, as server.py's: the keys it reads when they are not the ten ("hand", which naimer-core checks against
    /// its own), else that it takes one hand typing alone within the ten ("hands")
    var helloLine: [String: Any] {
        var h = Self.hello
        if let hand {
            h["hand"] = ["hand": hand.rawValue, "keys": String(map.plain.keys.sorted())]
        } else {
            h["hands"] = 1
        }
        return h
    }

    func handle(_ m: [String: Any]) -> [String: Any] {
        let id: Any = m["id"] ?? NSNull()
        let t = DispatchTime.now().uptimeNanoseconds
        func ms() -> Double { (Double(DispatchTime.now().uptimeNanoseconds - t) / 1e4).rounded() / 100 }
        switch m["op"] as? String {
        case "ping":
            return ["id": id, "ok": true]
        case "decode":
            let q = request(m)
            guard let r = q.r else { return ["id": id, "error": q.error] }
            let text = read(r)
            return ["id": id, "text": text, "ms": ms(), "by": "tiny"]
        case "alternatives":
            let q = request(m)
            guard let r = q.r else { return ["id": id, "error": q.error] }
            guard let s = (m["start"] as? NSNumber)?.intValue, let e = (m["end"] as? NSNumber)?.intValue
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

    /// the request, else the error to answer
    private func request(_ m: [String: Any]) -> (r: NKRequest?, error: String) {
        do {
            return (try NKRequest(m, map: map), "")
        } catch {
            return (nil, error is NKRequest.BadHands ? "BadHands" : "TypeError")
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
    /// of this app's place), then the commonest. Letters only (the ten keys), the word's marks are only those typed.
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
        for w in candidateWords(r, line, a, e) {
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

    static let codeLimit = 256

    /// the words of the keys a..<e: yours first, then the list's. With the ten keys their code is the keys; else every
    /// code of the columns each position's characters lie in (one hand: a key or its mirror), up to codeLimit of them,
    /// each code's words taken in turn
    private func candidateWords(_ r: NKRequest, _ line: NKLine, _ a: Int, _ e: Int) -> [String] {
        guard line.allowedOnly else {
            let code = String(r.typed[a..<e])
            return personal.words(code: code) + (lexicon?.words(code: code) ?? [])
        }
        var codes = [""]
        for i in a..<e {
            var cols: [Character] = []
            for c in line.allowed[i] {
                let k = NKKeys.keyOf[c] ?? c
                if !cols.contains(k) { cols.append(k) }
            }
            guard codes.count * cols.count <= Self.codeLimit else { return [] }
            codes = codes.flatMap { s in cols.map { s + String($0) } }
        }
        let mine = codes.flatMap(personal.words(code:))
        let lists = codes.map { lexicon?.words(code: $0) ?? [] }
        var theirs: [String] = []
        for rank in 0..<(lists.map(\.count).max() ?? 0) {
            for l in lists where rank < l.count { theirs.append(l[rank]) }
        }
        return mine + theirs
    }
}
