// tinybench: runs TinyDecoder from the command line, for the measurements and the parity tests (tiny/build.sh).
//
//   tinybench decode MODEL JOBS.jsonl OUT.jsonl [--personal SETS.json] [--set k=v,..] [--threads N] [--keys]
//       JOBS lines: {"keys": "...", "context": "...", "personal": "set name"}; SETS: {"name": ["phrase", ...]}
//       OUT lines: {"got": "...", "ms": decode time of the whole keys} (+ "key_ms": one decode per key typed, with
//       --keys: the keyboard's case, each prefix in turn, caches warm from the key before)
//   tinybench logp MODEL CASES.jsonl OUT.jsonl     the encoder's reading log-probabilities, 8 per key position
//   tinybench mem MODEL LINES.txt [--threads N]    peak memory (VmHWM / VmRSS) before and after loading and typing
//   --low-memory: the encoder's weights stay int8 (TinyDecoder.expandWeights = false, the iPhone's default)

import Foundation

func fail(_ s: String) -> Never {
    FileHandle.standardError.write((s + "\n").data(using: .utf8)!)
    exit(2)
}

func now() -> Double {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return Double(ts.tv_sec) * 1e3 + Double(ts.tv_nsec) / 1e6
}

func status(_ key: String) -> Int {
    guard let s = try? String(contentsOfFile: "/proc/self/status", encoding: .utf8) else { return -1 }
    for l in s.split(separator: "\n") where l.hasPrefix(key + ":") {
        return Int(l.split(separator: " ", omittingEmptySubsequences: true)[1]) ?? -1
    }
    return -1
}

func jsonLines(_ path: String) -> [[String: Any]] {
    guard let s = try? String(contentsOfFile: path, encoding: .utf8) else { fail("cannot read \(path)") }
    return s.split(separator: "\n").compactMap {
        try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]
    }
}

func writeLines(_ path: String, _ rows: [[String: Any]]) {
    var out = Data()
    for r in rows {
        out.append(try! JSONSerialization.data(withJSONObject: r))
        out.append(10)
    }
    _ = FileManager.default.createFile(atPath: path, contents: out)
}

var args = Array(CommandLine.arguments.dropFirst())
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let v = args[i + 1]
    args.removeSubrange(i...(i + 1))
    return v
}
func flag(_ name: String) -> Bool {
    guard let i = args.firstIndex(of: name) else { return false }
    args.remove(at: i)
    return true
}

let threads = option("--threads").flatMap { Int($0) }
let sets = option("--set")
let personalPath = option("--personal")
let byKey = flag("--keys")
if flag("--low-memory") { TinyDecoder.expandWeights = false }
guard args.count >= 3 else { fail("usage: tinybench decode|logp|mem MODEL ...") }
let cmd = args[0]
let rss0 = status("VmRSS"), anon0 = status("RssAnon")
let t0 = now()
let dec: TinyDecoder
do {
    dec = try TinyDecoder(modelURL: URL(fileURLWithPath: args[1]))
} catch {
    fail("\(error)")
}
let loadMs = now() - t0
if let t = threads { dec.threads = t }
if let sets = sets {
    var p = dec.params
    for kv in sets.split(separator: ",") {
        let a = kv.split(separator: "=")
        guard a.count == 2, let v = Double(a[1]) else { fail("bad --set \(kv)") }
        switch a[0] {
        case "alpha": p.alpha = v
        case "oov": p.oov = v
        case "lam": p.lam = v
        case "gamma": p.gamma = v
        case "beam": p.beam = Int(v)
        case "k": p.k = Int(v)
        case "per_word": p.perWord = Int(v)
        case "cap": p.cap = Int(v)
        case "full": p.full = Int(v)
        case "block": p.block = Int(v)
        case "left": p.left = Int(v)
        case "right": p.right = Int(v)
        case "ctx_chars": p.ctxChars = Int(v)
        default: fail("unknown parameter \(a[0])")
        }
    }
    dec.params = p
}

switch cmd {
case "decode":
    var personal: [String: [String]] = [:]
    if let pp = personalPath {
        guard let d = FileManager.default.contents(atPath: pp),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: [String]] else { fail("bad \(pp)") }
        personal = j
    }
    var rows: [[String: Any]] = []
    for job in jsonLines(args[2]) {
        let keys = job["keys"] as? String ?? ""
        let ctx = job["context"] as? String ?? ""
        let pers = (job["personal"] as? String).flatMap { personal[$0] } ?? []
        var row: [String: Any] = [:]
        if byKey {
            var ms: [Double] = []
            var prefix = ""
            for ch in keys {
                prefix.append(ch)
                let t = now()
                _ = dec.decode(prefix, context: ctx, personal: pers)
                ms.append(now() - t)
            }
            row["key_ms"] = ms
        }
        let t = now()
        row["got"] = dec.decode(keys, context: ctx, personal: pers)
        row["ms"] = now() - t
        rows.append(row)
    }
    writeLines(args[3], rows)
    let s = dec.stats
    FileHandle.standardError.write(String(format: "tinybench: %d decodes, ms in encoder %.0f, readings %.0f, beam %.0f, personal %.0f\n",
                                          s.calls, s.net, s.cands, s.beam, s.personal).data(using: .utf8)!)
case "personal":
    // tinybench personal MODEL SETS.json NAME: ms to read the list whole, then with one phrase appended
    guard args.count >= 4, let d = FileManager.default.contents(atPath: args[2]),
          let sets = try? JSONSerialization.jsonObject(with: d) as? [String: [String]], let lines = sets[args[3]]
    else { fail("usage: tinybench personal MODEL SETS.json NAME") }
    _ = dec.decode("a", context: "", personal: lines)
    let whole = dec.stats.personal
    _ = dec.decode("a", context: "", personal: lines + ["mais uma frase pra lista"])
    print(String(format: "{\"phrases\": %d, \"whole_ms\": %.2f, \"append_ms\": %.2f}", lines.count, whole,
                 dec.stats.personal - whole))
case "logp":
    var rows: [[String: Any]] = []
    for job in jsonLines(args[2]) {
        let lp = dec.readingLogp(job["keys"] as? String ?? "", context: job["context"] as? String ?? "")
        rows.append(["logp": lp.map { Double($0) }])
    }
    writeLines(args[3], rows)
case "mem":
    let rss1 = status("VmRSS"), anon1 = status("RssAnon")
    guard let text = try? String(contentsOfFile: args[2], encoding: .utf8) else { fail("cannot read \(args[2])") }
    var ms: [Double] = []
    for line in text.split(separator: "\n") {
        var prefix = ""
        for ch in line {
            prefix.append(ch)
            let t = now()
            _ = dec.decode(prefix, context: "", personal: [])
            ms.append(now() - t)
        }
    }
    ms.sort()
    let r: [String: Any] = [
        "rss_start_kb": rss0, "rss_loaded_kb": rss1, "rss_end_kb": status("VmRSS"), "hwm_kb": status("VmHWM"),
        "anon_start_kb": anon0, "anon_loaded_kb": anon1, "anon_end_kb": status("RssAnon"),
        "file_end_kb": status("RssFile"),
        "load_ms": loadMs, "keys": ms.count, "ms_mean": ms.reduce(0, +) / Double(max(1, ms.count)),
        "ms_p50": ms.isEmpty ? 0 : ms[ms.count / 2], "ms_p95": ms.isEmpty ? 0 : ms[ms.count * 95 / 100],
        "resident_bytes": dec.residentBytes, "file_bytes": dec.fileBytes,
    ]
    print(String(data: try! JSONSerialization.data(withJSONObject: r, options: [.sortedKeys]), encoding: .utf8)!)
default:
    fail("unknown command \(cmd)")
}
