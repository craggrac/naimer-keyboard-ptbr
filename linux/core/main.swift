// naimer-core: the typing logic of Naimer Keyboard for the Linux front end (linux/naimer_linux.py), one JSON object a
// line both ways. The host sends what happens; naimer-core answers each key and sends the changes that come later.
//
// From the host (stdin):
//   {"t":"key","id":N,"code":C,"mods":M,"rep":false,"time":T}  a key went down (Mac key code, Modifiers bits)
//       -> {"id":N,"way":"pass"|"swallow"|"edit","d":D,"text":S,"then":B}: let it through, drop it, or delete D
//          characters before the cursor and type S (and then let the key through, when B)
//   {"t":"up","code":C,"time":T}             a key went up
//   {"t":"shift","code":56|60,"down":B,"time":T}  a Shift key (56 left, 60 right)
//   {"t":"on"} / {"t":"off"}                 the keyboard switched on or off
//   {"t":"front","app":A,"window":W,"kind":K,"terminal":B}  the window in front changed
//   {"t":"guard","on":B}                     a password is asked for in the window in front
//   {"t":"above","text":S,"before":S,"after":S}  the text above the field and around the cursor
//   {"t":"break","why":S}                    the line is over (a click)
//   {"t":"ping","id":N}                      -> {"id":N}
// To the host (stdout): {"post":[D,S]} a later change, typed as above; {"ready":B} the decoder loaded or failed.
// T is seconds since boot (CLOCK_MONOTONIC), as the key events' own time.
import Foundation

setvbuf(stdout, nil, _IOLBF, 0)
let env = ProcessInfo.processInfo.environment
let home = NSHomeDirectory()
let state = env["NAIMER_STATE"] ?? home + "/.local/state/naimer-keyboard"
try? FileManager.default.createDirectory(atPath: state, withIntermediateDirectories: true)
Log.url = URL(fileURLWithPath: state).appendingPathComponent("core.log")

let rt = env["NAIMER_RT"] ?? home + "/.local/share/naimer-keyboard/rt"
let python = env["NAIMER_PYTHON"] ?? rt + "/.venv/bin/python"
let engine = LinuxEngine(config: .init(python: python, repo: rt, decoder: "sent"))

func send(_ obj: [String: Any]) {
    guard let d = try? JSONSerialization.data(withJSONObject: obj), let s = String(data: d, encoding: .utf8) else { return }
    print(s)
    fflush(stdout)
}

engine.post = { d, t in send(["post": [d, t]]) }
engine.onReady = { ok in send(["ready": ok]) }

func number(_ v: Any?) -> Double? {
    if let n = v as? NSNumber { return n.doubleValue }
    if let n = v as? Double { return n }
    if let n = v as? Int { return Double(n) }
    return nil
}

func handle(_ m: [String: Any]) {
    let t = m["t"] as? String ?? ""
    let time = number(m["time"]) ?? ProcessInfo.processInfo.systemUptime
    switch t {
    case "key":
        let k = LinuxKey(keyCode: UInt16(number(m["code"]) ?? 0), modifiers: Modifiers(rawValue: Int(number(m["mods"]) ?? 0)),
                         isRepeat: m["rep"] as? Bool ?? false, time: time)
        var out: [String: Any] = ["id": number(m["id"]).map { Int($0) } ?? 0]
        switch engine.key(k) {
        case .pass: out["way"] = "pass"
        case .swallow: out["way"] = "swallow"
        case let .edit(d, text, then):
            out["way"] = "edit"
            out["d"] = d
            out["text"] = text
            out["then"] = then
        }
        send(out)
    case "up":
        engine.keyUp(UInt16(number(m["code"]) ?? 0), at: time)
    case "shift":
        engine.shift(UInt16(number(m["code"]) ?? 0), down: m["down"] as? Bool ?? false, at: time)
    case "on":
        engine.setOn(true)
    case "off":
        engine.setOn(false)
    case "front":
        engine.front(app: m["app"] as? String, window: m["window"] as? String, kind: m["kind"] as? String,
                     terminal: m["terminal"] as? Bool ?? false)
    case "guard":
        engine.setGuarded(m["on"] as? Bool ?? false)
    case "above":
        engine.above(AboveSend(text: m["text"] as? String ?? "", before: m["before"] as? String ?? "",
                               after: m["after"] as? String ?? ""))
    case "break":
        engine.breakRun(m["why"] as? String ?? "other")
    case "ping":
        send(["id": number(m["id"]).map { Int($0) } ?? 0])
    default:
        break
    }
}

signal(SIGPIPE, SIG_IGN)
var _keepSignals: [DispatchSourceSignal] = []
// every message goes on the main queue as soon as it is read, in order: a key's release told while that key's answer is
// still being worked out comes before the hold timer that answer sets, so a slow answer is not taken for a long press
let reader = Thread {
    while let line = readLine(strippingNewline: true) {
        guard let d = line.data(using: .utf8), let m = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { continue }
        DispatchQueue.main.async { handle(m) }
    }
    DispatchQueue.main.async {
        engine.shutdown()
        exit(0)
    }
}
for s in [SIGTERM, SIGINT] {
    signal(s, SIG_IGN)
    let src = DispatchSource.makeSignalSource(signal: s, queue: .main)
    src.setEventHandler {
        engine.shutdown()
        exit(0)
    }
    src.resume()
    _keepSignals.append(src)
}
engine.load()
reader.start()
dispatchMain()
