// naimer-tiny: the decoder process naimer-core starts in place of homerow.server (the language model, kept only for those
// who choose it: naimer-keyboard motor llama), for Portuguese on QWERTY. It speaks the same JSON lines
// (decoder/homerow/server.py) and reads with TinyDecoder (tiny/*.swift, the model shared with the iPhone), on the CPU:
// the ten keys as the model reads them; all 26 keys (HOMEROW_HAND=all: each its letter, or its accented forms) and one
// hand (HOMEROW_HAND=left|right, or one hand typing alone for a while within the ten: the requests' "hands") with what
// each key may read in naimer-core's own maps (linux/core/KeyMaps.swift, linux/tiny/Allowed.swift).
//
//   naimer-tiny [--model FILE] [--words FILE] [--check] [--keep-stderr]
//
// naimer-core starts it as it starts Python (`-c CODE --decoder NAME`): both are taken and set aside.
// The model: --model, else NAIMER_TINY_MODEL, else tiny/naimer.bin beside the support folder (NAIMER_SUPPORT).
// The word list for other readings: --words, else NAIMER_TINY_WORDS, else lang/pt/words-MODE.tsv in the folder it runs in.
// --check loads the model, reads one public sentence and says how long it took. Nothing you type is written anywhere
// but typed.jsonl (record.py's file, for the apps whose place keeps your lines), and stderr is closed once it is ready.
import Foundation

func nkMain() -> Never {
    signal(SIGPIPE, SIG_IGN)
    let env = ProcessInfo.processInfo.environment
    var model = env["NAIMER_TINY_MODEL"], words = env["NAIMER_TINY_WORDS"]
    var check = false, keepStderr = false
    var args = Array(CommandLine.arguments.dropFirst())[...]
    while let a = args.popFirst() {
        switch a {
        case "-c", "--decoder": _ = args.popFirst()
        case "--model": model = args.popFirst()
        case "--words": words = args.popFirst()
        case "--check": check = true
        case "--keep-stderr": keepStderr = true
        default: break
        }
    }
    // the answers go out on a descriptor of their own: whatever else writes to stdout goes to stderr
    let proto = dup(1)
    dup2(2, 1)
    let t0 = DispatchTime.now().uptimeNanoseconds
    func loadMs() -> Int { Int((DispatchTime.now().uptimeNanoseconds - t0) / 1_000_000) }
    func notReady(_ error: String) -> Never {
        NKServe.say(["ready": false, "decoder": "tiny", "error": error, "load_ms": loadMs()], to: proto)
        exit(4)
    }
    let support = env["NAIMER_SUPPORT"].map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
    func setting(_ name: String) -> String? {
        guard let s = support, let v = try? String(contentsOf: s.appendingPathComponent(name), encoding: .utf8) else { return nil }
        let t = v.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return t.isEmpty ? nil : t
    }
    // the model reads Portuguese from the columns of QWERTY: English and Norman it does not (naimer-core then types every
    // key as it is, unless the language model is chosen)
    let hand = Hand(setting: env["HOMEROW_HAND"])
    if (env["HOMEROW_LANG"].flatMap { $0.isEmpty ? nil : $0.lowercased() } ?? setting("lang") ?? "pt") != "pt" {
        notReady("LanguageNotTaken")
    }
    if (env["HOMEROW_LAYOUT"].flatMap { $0.isEmpty ? nil : $0.lowercased() } ?? setting("layout") ?? "qwerty") == "norman" {
        notReady("LayoutNotTaken")
    }
    let modelPath = model ?? support.map { $0.deletingLastPathComponent().appendingPathComponent("tiny/naimer.bin").path }
        ?? NSHomeDirectory() + "/.local/share/naimer-keyboard/tiny/naimer.bin"
    guard FileManager.default.isReadableFile(atPath: modelPath) else { notReady("FileNotFoundError") }
    let decoder: TinyDecoder
    do {
        decoder = try TinyDecoder(modelURL: URL(fileURLWithPath: modelPath))
    } catch {
        notReady("ModelError")
    }
    if check {
        let text = "Olá, tudo bem? Vamos testar o teclado novo hoje."
        let keys = NKKeys.compact(text)
        let t = DispatchTime.now().uptimeNanoseconds
        let got = decoder.decode(keys, context: "", personal: [])
        let ms = Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6
        let same = got.count == keys.count
        NKServe.say(["ok": same, "load_ms": loadMs(), "ms": (ms * 10).rounded() / 10, "keys": keys, "reading": got], to: proto)
        exit(same ? 0 : 1)
    }
    let mode = env["NAIMER_MODE"].flatMap { $0.isEmpty ? nil : $0.lowercased() } ?? setting("mode") ?? "casual"
    let wordsPath = words ?? FileManager.default.currentDirectoryPath + "/lang/pt/words-\(mode == "formal" ? "formal" : "casual").tsv"
    var lexicon: NKLexicon?
    if FileManager.default.isReadableFile(atPath: wordsPath) {
        lexicon = NKLexicon()
        lexicon?.load(URL(fileURLWithPath: wordsPath))
    }
    let personal = NKPersonal(support: support, records: env["HOMEROW_RECORD"] != "0")
    let bridge = NKBridge(decode: { decoder.decode($0, context: $1, personal: $2, letters: $3) },
                          decodeAllowed: { decoder.decode(allowed: $0, context: $1, personal: $2) },
                          personal: personal, lexicon: lexicon, hand: hand)
    var hello = bridge.helloLine
    hello["load_ms"] = loadMs()
    NKServe.say(hello, to: proto)
    if !keepStderr {
        let null = open("/dev/null", O_WRONLY)
        dup2(null, 2)
        dup2(null, 1)
    }
    NKServe(bridge: bridge, out: proto).run()
    exit(0)
}

nkMain()
