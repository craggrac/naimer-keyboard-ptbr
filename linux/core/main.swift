// naimer-core: the typing logic of Naimer Keyboard for the Linux front end (linux/naimer_linux.py), one JSON object a
// line both ways. The host sends what happens; naimer-core answers each key and sends the changes that come later.
//
// From the host (stdin):
//   {"t":"key","id":N,"code":C,"mods":M,"rep":false,"time":T}  a key went down (Mac key code, Modifiers bits)
//       -> {"id":N,"way":"pass"|"swallow"|"edit","d":D,"text":S,"then":B,"as":A}: let it through, drop it, or delete D
//          characters before the cursor and type S (and then let the key through, when B); a key let through goes as
//          key A when "as" is there (with the left hand alone, Tab goes as Return and the key left of 1 as Tab)
//   {"t":"up","code":C,"time":T}             a key went up
//   {"t":"shift","code":56|60,"down":B,"time":T,"mods":M}  a Shift key (56 left, 60 right), the other modifiers held
//   {"t":"mod","code":58,"down":B,"time":T}  the left Alt key (Option): tapped twice, the left hand alone switches off
//   {"t":"keys"}                             three taps of the right Alt key: ten keys or all 26, then on
//       -> {"keys":10|26,"on":true}
//   {"t":"on"} / {"t":"off"}                 the keyboard switched on or off
//   {"t":"front","app":A,"window":W,"kind":K,"terminal":B}  the window in front changed
//   {"t":"guard","on":B}                     a password is asked for in the window in front
//   {"t":"above","text":S,"before":S,"after":S}  the text above the field and around the cursor
//   {"t":"break","why":S}                    the line is over (a click)
//   {"t":"ping","id":N}                      -> {"id":N}
// To the host (stdout): {"post":[D,S]} a later change, typed as above; {"ready":B} the decoder loaded, or there is none
// that can read (then every key goes through as it is typed); {"off":true} the keyboard switched itself off.
// The keys are kept in the support folder's file "keys": 26, left or right (one hand for good), else the ten keys.
// Who reads them: naimer-tiny (the tiny model, on the CPU) wherever it is installed; the language model (Llama, Python's
// homerow.server) only when chosen ("llama" in the support folder's file "decoder", or NAIMER_DECODER=llama) and
// installed, or on an install without the tiny model that did not choose it. Nothing else is ever started, downloaded or
// loaded in its place: a decoder that cannot read, or fails to load, leaves the keys as they are typed.
// One hand is recognised by itself (the Mac app's autoHand) unless the support folder's apps.json has "autoHand": false,
// read at each switch-on; its four counts (numbers only) are kept in the support folder's file "hand-odds".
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
let support = env["NAIMER_SUPPORT"] ?? home + "/.local/share/naimer-keyboard/support"
let keysFile = support + "/keys"
// "26": every letter its own key; "left" or "right": that hand alone for good; else the ten keys
switch (try? String(contentsOfFile: keysFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) {
case "26"?: Keys.map = KeyMap.linux(hand: Hand.all.rawValue)
case "left"?: Keys.map = KeyMap.linux(hand: Hand.left.rawValue)
case "right"?: Keys.map = KeyMap.linux(hand: Hand.right.rawValue)
default: break
}
func setting(_ name: String) -> String? {
    guard let v = try? String(contentsOfFile: support + "/" + name, encoding: .utf8) else { return nil }
    let t = v.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return t.isEmpty ? nil : t
}
func given(_ name: String) -> String? { env[name].flatMap { $0.isEmpty ? nil : $0.lowercased() } }
let fm = FileManager.default
let chosen = given("NAIMER_DECODER") ?? setting("decoder")
// the tiny model: naimer-tiny and its model (NAIMER_TINY_MODEL, else tiny/naimer.bin beside the support folder), for
// Portuguese on QWERTY, with any keys
let tinyServer = env["NAIMER_TINY_SERVER"] ?? rt + "/linux/naimer-tiny"
let tinyModel = env["NAIMER_TINY_MODEL"]
    ?? URL(fileURLWithPath: support).deletingLastPathComponent().appendingPathComponent("tiny/naimer.bin").path
let tinyHas = (server: fm.isExecutableFile(atPath: tinyServer), model: fm.isReadableFile(atPath: tinyModel),
               pt: (given("HOMEROW_LANG") ?? setting("lang") ?? "pt") == "pt",
               qwerty: Keys.layoutName == "qwerty" && (given("HOMEROW_LAYOUT") ?? setting("layout") ?? "qwerty") != "norman")
let tinyInstalled = tinyHas.server && tinyHas.model
// the language model, as the full install (linux/install.sh --llama) left it: Python, homerow.server and the model
var isFolder: ObjCBool = false
let llamaInstalled = fm.isExecutableFile(atPath: python) && fm.fileExists(atPath: rt + "/homerow/server.py")
    && fm.fileExists(atPath: rt + "/models/sent", isDirectory: &isFolder) && isFolder.boolValue
let reads: ServerDecoder.Config?
if chosen == "llama" && llamaInstalled {
    reads = .init(python: python, repo: rt, decoder: "sent")
} else if tinyInstalled && tinyHas.pt && tinyHas.qwerty {
    setenv("NAIMER_TINY_MODEL", tinyModel, 1)
    reads = .init(python: tinyServer, repo: rt, decoder: "tiny")
} else if chosen == nil && !tinyInstalled && llamaInstalled {
    reads = .init(python: python, repo: rt, decoder: "sent")
} else {
    reads = nil
}
Log.event("decoder-chosen", [("tiny", reads?.decoder == "tiny" ? 1 : 0), ("llama", reads?.decoder == "sent" ? 1 : 0),
                             ("llama_asked", chosen == "llama" ? 1 : 0), ("tiny_server", tinyHas.server ? 1 : 0),
                             ("tiny_model", tinyHas.model ? 1 : 0), ("llama_installed", llamaInstalled ? 1 : 0),
                             ("pt", tinyHas.pt ? 1 : 0), ("qwerty", tinyHas.qwerty ? 1 : 0)])
let engine = LinuxEngine(config: reads)

func send(_ obj: [String: Any]) {
    guard let d = try? JSONSerialization.data(withJSONObject: obj), let s = String(data: d, encoding: .utf8) else { return }
    print(s)
    fflush(stdout)
}

engine.post = { d, t in send(["post": [d, t]]) }
engine.onReady = { ok in send(["ready": ok]) }
engine.onSelfOff = { send(["off": true]) }
let appsFile = support + "/apps.json", handOddsFile = support + "/hand-odds"
engine.autoHand = {
    guard let d = FileManager.default.contents(atPath: appsFile),
          let s = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let on = s["autoHand"] as? Bool else { return true }
    return on
}
engine.keptHandCounts = {
    FileManager.default.contents(atPath: handOddsFile).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [Int] }
}
engine.keepHandCounts = { c in
    guard let d = try? JSONSerialization.data(withJSONObject: c) else { return }
    try? FileManager.default.createDirectory(atPath: support, withIntermediateDirectories: true)
    try? d.write(to: URL(fileURLWithPath: handOddsFile), options: .atomic)
}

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
        if let a = engine.passAs { out["as"] = Int(a) }
        send(out)
    case "up":
        engine.keyUp(UInt16(number(m["code"]) ?? 0), at: time)
    case "shift":
        engine.shift(UInt16(number(m["code"]) ?? 0), down: m["down"] as? Bool ?? false, at: time,
                     mods: Modifiers(rawValue: Int(number(m["mods"]) ?? 0)))
    case "mod":
        engine.modifier(UInt16(number(m["code"]) ?? 0), down: m["down"] as? Bool ?? false, at: time)
    case "keys":
        engine.setKeys(all: !engine.allKeys)
        try? FileManager.default.createDirectory(atPath: support, withIntermediateDirectories: true)
        if engine.allKeys { try? "26\n".write(toFile: keysFile, atomically: true, encoding: .utf8) }
        else { try? FileManager.default.removeItem(atPath: keysFile) }
        send(["keys": engine.allKeys ? 26 : 10, "on": true])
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
