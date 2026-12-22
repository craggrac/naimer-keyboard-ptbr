// Measures the person's own counts (ios/scripts/build_personal.py) on lines held out of them, for
// ios/tests/personal_eval.py, which makes the lines and the counts and reads the answers: numbers only, never a word.
import Foundation

private struct Job: Decodable {
    struct Line: Decodable {
        let text: String
        /// the counts it is read with: a key of `counts`, nil for none
        let set: String?
    }
    let model: String
    let counts: [String: String]
    let lines: [Line]
    /// [word, pair, triple, own] of TinyStyle.Weights to read the lines with, one after the other; none: as shipped
    let weights: [[Double]]
    /// typed in the keyboard session, a word at a time, with the typo corrector and a slip in some words; else each line
    /// read whole by the decoder alone, its marks and capitals typed
    let session: Bool
    let slips: Bool
    /// typed in the keyboard session with the options on show and the place of each touch (simulated), as
    /// testSuggestionsWithTheModel does: "right", "slips", or the error of a simulated thumb in columns ("0.25"); with a -
    /// after it, without that place
    let options: String?
    /// the decoder's threads; none: its own choice
    let threads: Int?

    func decoder(at model: URL, counts: TinyCounts?) throws -> TinyDecoder {
        let decoder = try LocalEngine.decoder(at: model, counts: counts)
        if let threads { decoder.threads = threads }
        return decoder
    }
}

private func wanted(_ line: String) -> [String] {
    line.split(separator: " ").map { $0.lowercased().filter(\.isLetter) }
        .filter { NaimerColumns.signature(for: $0)?.count == $0.count }
}

/// The lines of `job` typed one after the other by one thumb, whatever each is read with: a row for each, the words, those
/// typed with other keys, those right when no option is touched, those that were the reading and those among the options as
/// their last key was read, those right when the word meant is touched there, and those typed with other keys that are
/// right when none is.
private func readOptions(_ job: Job, as typing: String, model: URL) throws -> [[Int]] {
    let worker = ManualWorker()
    var readers: [String?: (engine: LocalEngine, corrector: TypoCorrector?)] = [:]
    for set in Set(job.lines.map(\.set)) {
        let counts = try set.map { try TinyCounts(url: URL(fileURLWithPath: job.counts[$0]!)) }
        readers[set] = (LocalEngine(worker: worker, loadContext: { try TinyWordContext(modelURL: model) },
                                    load: { try job.decoder(at: model, counts: counts) }),
                        realIndex.map { TypoCorrector(index: $0, personal: counts.map(PersonalWords.init)) })
    }
    let told = !typing.hasSuffix("-"), kind = told ? typing : String(typing.dropLast())
    let keys: Typing.Keys = kind == "right" ? .right : kind == "slips" ? .slips : .thumb(Double(kind)!)
    let lines = job.lines.map { wanted($0.text) }
    func read(chooses: Bool) -> [Suggested] {
        measureSuggestions(lines, Typing(kind, keys, told: told), chooses: chooses, worker: worker) { number in
            let reader = readers[job.lines[number].set]!
            return Rig(online: false, fullAccess: false, local: reader.engine, mode: .local, corrector: reader.corrector)
        }
    }
    return zip(read(chooses: false), read(chooses: true)).map { left, chose in
        [left.words, left.slipped, left.right, chose.first, chose.three, chose.right, left.fixed]
    }
}

/// Reads the job at `path`; writes, for each weights, a row of numbers for each line: words read right, words, slips read
/// right, slips (readOptions' own for `options`).
func evaluatePersonal(job path: String, out: String) throws {
    let job = try JSONDecoder().decode(Job.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    let model = URL(fileURLWithPath: job.model)
    if let typing = job.options {
        try JSONEncoder().encode([readOptions(job, as: typing, model: model)]).write(to: URL(fileURLWithPath: out))
        return
    }
    let weights: [TinyStyle.Weights?] = job.weights.isEmpty ? [nil]
        : job.weights.map { TinyStyle.Weights(word: $0[0], pair: $0[1], triple: $0[2], own: $0[3]) }
    var rows = [[[Int]]](repeating: [], count: weights.count)
    var sets: [String?] = []
    for line in job.lines where !sets.contains(line.set) { sets.append(line.set) }
    var results = [[[Int]]](repeating: [[Int]](repeating: [], count: job.lines.count), count: weights.count)
    for set in sets {
        let counts = try set.map { try TinyCounts(url: URL(fileURLWithPath: job.counts[$0]!)) }
        let mine = job.lines.indices.filter { job.lines[$0].set == set }
        if job.session {
            let worker = ManualWorker()
            let engine = LocalEngine(worker: worker, loadContext: { try TinyWordContext(modelURL: model) },
                                     load: { try job.decoder(at: model, counts: counts) })
            let corrector = realIndex.map { TypoCorrector(index: $0, personal: counts.map(PersonalWords.init)) }
            for i in mine { results[0][i] = type(wanted(job.lines[i].text), engine, worker, corrector, slips: job.slips, seed: i) }
            continue
        }
        let decoder = try job.decoder(at: model, counts: counts)
        for i in mine {
            let text = job.lines[i].text
            let keys = String(text.map { LocalRun.key(for: $0) ?? $0 })
            let words = text.split(separator: " ")
            for (w, weight) in weights.enumerated() {
                if let weight { decoder.style?.weights = weight }
                // forgets the readings weighed otherwise, not the encoder's
                decoder.setPersonal(["a"])
                decoder.setPersonal([])
                let read = decoder.decode(keys, context: "", personal: []).split(separator: " ")
                var right = 0, count = 0
                for (k, word) in words.enumerated() where word.contains(where: \.isLetter) {
                    count += 1
                    if k < read.count, read[k] == word { right += 1 }
                }
                results[w][i] = [right, count, 0, 0]
            }
        }
    }
    rows = results
    try JSONEncoder().encode(rows).write(to: URL(fileURLWithPath: out))
}

/// What the counts cost: the time to read them and make both of their readers, what the process holds more once a public
/// line was read, and ms for each key of public lines (one decode a key, the keyboard's worst case).
func measurePersonal(model: String, counts path: String?) throws {
    // the weights read and paged in first, so that only the counts are timed
    let model = URL(fileURLWithPath: model)
    let lines = ["Oi, tudo bem com você?", "Amanhã a gente se vê na escola.", "Preciso comprar pão e leite.",
                 "Você viu o jogo ontem à noite?", "Vou chegar um pouco atrasado hoje."].map { $0.map { LocalRun.key(for: $0) ?? $0 } }
    func milliseconds(_ work: () throws -> Void) rethrows -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        try work()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    }
    _ = try LocalEngine.decoder(at: model).decode("asetg", context: "", personal: [])
    var counts: TinyCounts?, words: PersonalWords?, context: TinyWordContext?, decoder: TinyDecoder!
    let before = residentMB().anon
    let read = try milliseconds {
        counts = try path.map { try TinyCounts(url: URL(fileURLWithPath: $0)) }
        words = counts.map(PersonalWords.init)
    }
    let load = try milliseconds { decoder = try LocalEngine.decoder(at: model, counts: counts) }
    context = try TinyWordContext(modelURL: model)
    var keys: [Double] = []
    for line in lines {
        for n in 1...line.count {
            keys.append(milliseconds { _ = decoder.decode(String(line[..<n]), context: "", personal: []) })
        }
    }
    keys.sort()
    print(String(format: "%.2f ms to read the counts, %.2f ms to load the decoder, +%.2f MB anonymous, %.2f ms/key mean, %.2f median, %.2f p95",
                 read, load, residentMB().anon - before, keys.reduce(0, +) / Double(keys.count), keys[keys.count / 2],
                 keys[keys.count * 95 / 100]))
    withExtendedLifetime((words, context, decoder)) {}
}

/// The line typed as testTyposWithTheModel types a tweet, with this line's own hand.
private func type(_ words: [String], _ engine: LocalEngine, _ worker: ManualWorker, _ corrector: TypoCorrector?,
                  slips: Bool, seed: Int) -> [Int] {
    let rig = Rig(online: false, fullAccess: false, local: engine, mode: .local, corrector: corrector)
    var hand = Hand(seed: 0x7E57 &+ UInt64(seed) &* 0x9E37)
    var slipped: Set<Int> = []
    for (index, word) in words.enumerated() {
        var typed = columns(word)
        let slip = hand.slip(TypoCorrector.Slip.allCases[hand.below(4)], in: typed)
        if slips, index % 3 == 1, word.count >= 5, let slip {
            typed = slip
            slipped.insert(index)
        }
        for key in typed {
            let letters = NaimerColumns.columnLetters[Int(key) - 48]
            rig.tap(.letter(letters[hand.below(letters.count)], column: Int(key) - 48))
        }
        rig.tap(index + 1 == words.count ? .enter : .space)
        worker.runAll()
    }
    let read = rig.host.text.split(whereSeparator: \.isWhitespace).map(String.init)
    guard read.count == words.count else { return [0, words.count, 0, slipped.count] }
    let right = words.indices.filter { read[$0] == words[$0] }
    return [right.count, words.count, right.filter(slipped.contains).count, slipped.count]
}
