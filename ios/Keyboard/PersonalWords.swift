// The person's own words for the typo corrector: how often each is used, by its columns. From personal.bin, the counts
// ios/scripts/build_personal.py makes on their PC and ios/scripts/add_model.py --personal packs into the extension; a
// build without it (every public one) has none and nothing changes.
import Foundation

struct PersonalWords {
    struct Word {
        let word: String
        /// Of the words the person writes, how many are this one.
        let share: Double
    }

    private var bySignature: [[UInt8]: [Word]] = [:]

    init(_ counts: TinyCounts) {
        for (word, count) in zip(counts.words, counts.counts) {
            // marks and the line's ends have no columns
            guard let signature = NaimerColumns.signature(for: word), signature.utf8.count == word.count else { continue }
            bySignature[Array(signature.utf8), default: []].append(Word(word: word, share: count / counts.total))
        }
        for signature in bySignature.keys { bySignature[signature]?.sort { ($0.share, $1.word) > ($1.share, $0.word) } }
    }

    /// The person's words of a signature (NaimerColumns.signature's characters), most used first.
    func words(_ signature: [UInt8]) -> [Word] { bySignature[signature] ?? [] }

    /// The counts packed into `bundle`; nil when it has none, or a file this build cannot read.
    static func bundled(in bundle: Bundle) -> TinyCounts? {
        bundle.url(forResource: "personal", withExtension: "bin").flatMap { try? TinyCounts(url: $0) }
    }
}
