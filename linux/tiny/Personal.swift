// Your own lines, for the tiny model to read before the keys, only where you allowed them: the app's place in
// apps.json (naimer-keyboard config) switched on, the prompts you typed yourself from the sources you picked for it
// (never those spoken or of another kind, nor those you skipped), and the lines you typed in it with the keyboard (when
// the place keeps them). Held in memory only; what it learns goes to typed.jsonl as decoder/homerow/record.py writes it,
// and only for such a place. As decoder/homerow/profiles.py and linux/config_ui.py read the same files.
import Foundation

final class NKPersonal {
    let support: URL?
    // the lines are written to typed.jsonl (off for evaluations: HOMEROW_RECORD=0)
    let records: Bool
    static let maxLines = 4000
    static let capBytes = 8 << 20
    static let keepBytes = 6 << 20
    static let readBytes = 8 << 20
    static let checkEvery: TimeInterval = 1

    private(set) var app: String?
    private(set) var lines: [String] = []
    private(set) var version = 0
    // the place lets the screen be read (apps.json "screen") and keeps the lines typed in it ("typed")
    private(set) var screenAllowed = true
    private(set) var typedAllowed = false
    private var wordsByCode: [String: [String]]?
    private var stamps: [String] = []
    private var checkedAt: TimeInterval = -1
    private var loaded = false

    init(support: URL?, records: Bool) {
        self.support = support
        self.records = records
    }

    private func file(_ name: String) -> URL? { support?.appendingPathComponent(name) }

    private func stamp() -> [String] {
        ["apps.json", "prompts.jsonl", "prompts-edits.json", "typed.jsonl", "learning-off"].map { name in
            guard let p = file(name)?.path, let a = try? FileManager.default.attributesOfItem(atPath: p) else { return "-" }
            return "\((a[.size] as? NSNumber)?.intValue ?? 0):\((a[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        }
    }

    var learningOn: Bool {
        guard let p = file("learning-off")?.path else { return false }
        return !FileManager.default.fileExists(atPath: p)
    }

    /// the app in front: its lines, read again when it changes or one of the files did
    func use(app: String?) {
        let now = ProcessInfo.processInfo.systemUptime
        if loaded && app == self.app && now - checkedAt < Self.checkEvery { return }
        checkedAt = now
        let s = stamp()
        if loaded && app == self.app && s == stamps { return }
        stamps = s
        loaded = true
        self.app = app
        load()
    }

    private func load() {
        let settings = json(file("apps.json")) as? [String: Any] ?? [:]
        let apps = settings["apps"] as? [String: Any] ?? [:]
        let c = app.flatMap { apps[$0] as? [String: Any] }
        screenAllowed = (c?["screen"] as? Bool) != false
        var got: [String] = []
        if let app, let c, (c["on"] as? Bool) != false {
            typedAllowed = (c["typed"] as? Bool) != false
            let sources = Set((c["sources"] as? [Any] ?? []).compactMap { $0 as? String })
            if !sources.isEmpty { got += promptLines(sources, accents: (settings["accents"] as? Bool) != false) }
            if typedAllowed { got += typedLines(app) }
        } else {
            typedAllowed = false
        }
        lines = Array(got.suffix(Self.maxLines))
        wordsByCode = nil
        version += 1
    }

    private func json(_ url: URL?) -> Any? {
        guard let url, let d = try? Data(contentsOf: url) else { return nil }
        return try? JSONSerialization.jsonObject(with: d)
    }

    private func jsonLines(_ url: URL?, tail: Int? = nil, having: String? = nil) -> [[String: Any]] {
        guard let url, let h = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? h.close() }
        var data: Data
        if let tail, let size = try? h.seekToEnd(), size > UInt64(tail) {
            try? h.seek(toOffset: size - UInt64(tail))
            data = (try? h.readToEnd()) ?? Data()
            if let nl = data.firstIndex(of: 0x0A) { data = data[data.index(after: nl)...] }
        } else {
            try? h.seek(toOffset: 0)
            data = (try? h.readToEnd()) ?? Data()
        }
        let want = having.map { Data($0.utf8) }
        var out: [[String: Any]] = []
        for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
            if let want, line.range(of: want) == nil { continue }
            if let r = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] { out.append(r) }
        }
        return out
    }

    private static func nonEmpty(_ v: Any?) -> String? {
        guard let s = v as? String, !s.isEmpty else { return nil }
        return s
    }

    /// your typed prompts from these sources, fixed (with accents unless turned off), oldest first (profiles.prompt_lines)
    func promptLines(_ sources: Set<String>, accents: Bool) -> [String] {
        let edits = json(file("prompts-edits.json")) as? [String: Any] ?? [:]
        var got: [(Double, String)] = []
        for r in jsonLines(file("prompts.jsonl")) {
            let e = (r["hash"] as? String).flatMap { edits[$0] as? [String: Any] } ?? [:]
            guard (Self.nonEmpty(e["kind"]) ?? Self.nonEmpty(r["kind"])) == "typed", let s = r["source"] as? String,
                  sources.contains(s), (e["skip"] as? Bool) != true else { continue }
            let t = Self.nonEmpty(e["text"]) ?? (accents ? Self.nonEmpty(r["accented"]) : nil) ?? Self.nonEmpty(r["fixed"])
                ?? Self.nonEmpty(r["text"])
            guard let t else { continue }
            let one = t.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            if !one.isEmpty { got.append((Self.when(r["time"]), one)) }
        }
        // a stable sort by time, as Python's
        return got.enumerated().sorted { ($0.element.0, $0.offset) < ($1.element.0, $1.offset) }.map { $0.element.1 }
    }

    /// a prompt's time in seconds: the stores keep seconds, milliseconds or an ISO date (profiles.when)
    static func when(_ t: Any?) -> Double {
        if let n = t as? NSNumber { let x = n.doubleValue; return x > 1e11 ? x / 1000 : x }
        guard let s = t as? String else { return 0 }
        if let x = Double(s) { return x > 1e11 ? x / 1000 : x }
        let f = ISO8601DateFormatter()
        for o: ISO8601DateFormatter.Options in [[.withInternetDateTime, .withFractionalSeconds], [.withInternetDateTime]] {
            f.formatOptions = o
            if let d = f.date(from: s.replacingOccurrences(of: "Z", with: "+00:00")) ?? f.date(from: s) {
                return d.timeIntervalSince1970
            }
        }
        return 0
    }

    /// the lines you finished in this app with the keyboard (profiles.typed_lines)
    func typedLines(_ app: String) -> [String] {
        let kind = "app:" + app
        return jsonLines(file("typed.jsonl"), tail: Self.readBytes, having: "app:").compactMap { r in
            guard r["kind"] as? String == kind, r["ended"] as? Bool == true,
                  let t = (r["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
            return t
        }
    }

    /// the words of your lines whose keys are `code` (home-key letters, other characters as they are), commonest first
    func words(code: String) -> [String] {
        if wordsByCode == nil {
            var counts: [String: Int] = [:]
            for l in lines {
                for w in l.split(whereSeparator: { $0 == " " || $0 == "\n" }) {
                    let t = w.trimmingCharacters(in: CharacterSet(charactersIn: "\"()[]{}«»"))
                    if !t.isEmpty { counts[t, default: 0] += 1 }
                }
            }
            var by: [String: [(String, Int)]] = [:]
            for (w, n) in counts { by[NKKeys.code(w.lowercased()), default: []].append((w, n)) }
            wordsByCode = by.mapValues { $0.sorted { ($0.1, $1.0) > ($1.1, $0.0) }.prefix(8).map { $0.0 } }
        }
        return wordsByCode?[code] ?? []
    }

    /// worth keeping in typed.jsonl, as record.worth_keeping for a place: not a number (6 digits or more), more than a word
    static func worthKeeping(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !t.isEmpty && t.filter(\.isNumber).count < 6 && t.contains(where: { $0.isWhitespace })
    }

    /// a line you finished in this app: read from now on, and kept in typed.jsonl, only if its place keeps typed lines
    @discardableResult
    func learn(text: String, corrected: [Any], ended: Bool) -> Bool {
        guard ended, let app, typedAllowed, learningOn, Self.worthKeeping(text) else { return false }
        lines.append(text.trimmingCharacters(in: .whitespacesAndNewlines))
        if lines.count > Self.maxLines { lines.removeFirst(lines.count - Self.maxLines) }
        wordsByCode = nil
        version += 1
        if records { record(text, corrected, kind: "app:" + app) }
        return true
    }

    private func record(_ text: String, _ corrected: [Any], kind: String) {
        guard let support, let url = file("typed.jsonl") else { return }
        let f = ISO8601DateFormatter()
        f.timeZone = TimeZone.current
        f.formatOptions = [.withInternetDateTime]
        var r: [String: Any] = ["time": f.string(from: Date()), "text": text, "ended": true, "kind": kind]
        if !corrected.isEmpty { r["corrected"] = corrected }
        guard var d = try? JSONSerialization.data(withJSONObject: r) else { return }
        d.append(0x0A)
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        guard fd >= 0 else { return }
        _ = d.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        close(fd)
        cap(url)
        stamps = stamp()
    }

    // as record._cap: past 8 MB, the newest 6 MB from a line's start
    private func cap(_ url: URL) {
        guard let a = try? FileManager.default.attributesOfItem(atPath: url.path), let size = (a[.size] as? NSNumber)?.intValue,
              size > Self.capBytes, let h = try? FileHandle(forReadingFrom: url) else { return }
        try? h.seek(toOffset: UInt64(size - Self.keepBytes))
        let tail = (try? h.readToEnd()) ?? Data()
        try? h.close()
        guard let nl = tail.firstIndex(of: 0x0A) else { return }
        let tmp = url.path + ".tmp"
        let fd = open(tmp, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        guard fd >= 0 else { return }
        let keep = tail[tail.index(after: nl)...]
        _ = keep.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        close(fd)
        _ = rename(tmp, url.path)
    }
}
