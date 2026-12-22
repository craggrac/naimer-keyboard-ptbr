// The compact PT-BR word index built at build time from decoder/lang/pt (dictionary + frequencies).
// Words are grouped by their ten-key column signature; looking up a selected word's signature gives real words
// that the same column keys can produce (viação and viadão share the same keys because ç and d are one column). Each
// word carries how often people write it, for the typo corrector (Keyboard/TypoCorrector.swift). Lookups compare the
// mapped bytes in place: a miss allocates nothing.
import Foundation

struct WordIndex {
    struct Entry: Equatable {
        let word: String
        /// Times it was seen (rounded to about 9%), 0 for a dictionary word no text had.
        let count: Double
    }

    private static let magic: [UInt8] = [0x4E, 0x4D, 0x50, 0x54] // "NMPT"
    private static let version: UInt8 = 2
    private static let headerSize = 16

    private let data: Data
    private let groupCount: Int
    private let dataStart: Int
    /// The sum of every word's count.
    let total: Double

    init?(data: Data) {
        guard data.count >= Self.headerSize else { return nil }
        // offsets below count from 0
        let data = data.startIndex == 0 ? data : Data(data)
        guard data.prefix(4).elementsEqual(Self.magic), data[4] == Self.version else { return nil }
        let header = data.withUnsafeBytes { (Self.uint32($0, 8), Self.uint32($0, 12)) }
        // The offset table holds count + 1 UInt32 values after the header.
        let groups = header.0
        guard groups <= (data.count - Self.headerSize) / 4 - 1 else { return nil }
        let start = Self.headerSize + 4 * (groups + 1)
        guard data.withUnsafeBytes({ Self.uint32($0, Self.headerSize + 4 * groups) }) <= data.count - start else {
            return nil
        }
        self.data = data
        self.groupCount = groups
        self.dataStart = start
        self.total = Double(max(1, header.1))
    }

    // mapped, not read: the keyboard extension's memory stays small (its pages come from the file as they are used)
    init?(path: String) {
        guard let loaded = try? Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped) else { return nil }
        self.init(data: loaded)
    }

    /// The index built into `bundle` (the keyboard extension, or the test bundle that compiles the keyboard).
    static func bundled(in bundle: Bundle = .main) -> WordIndex? {
        guard let url = bundle.url(forResource: "ptbr-index", withExtension: "bin") else { return nil }
        return WordIndex(path: url.path)
    }

    /// Real PT-BR words sharing the selected word's column signature, excluding the selected spelling itself,
    /// best (dictionary words people write, then frequency) first.
    func alternatives(for selected: String, limit: Int = 8) -> [String] {
        guard limit > 0 else { return [] }
        let trimmed = selected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let signature = NaimerColumns.signature(for: trimmed) else { return [] }
        let wanted = trimmed.precomposedStringWithCanonicalMapping.lowercased()
        return Array(entries(Array(signature.utf8)).lazy.map(\.word).filter { $0 != wanted }.prefix(limit))
    }

    /// The words of a signature (NaimerColumns.signature's characters): the dictionary's that people write first, then
    /// by count (chat spellings, names, words hardly anyone writes).
    func entries(_ signature: [UInt8]) -> [Entry] {
        data.withUnsafeBytes { raw in
            guard let group = find(signature, raw), var at = start(of: group, raw) else { return [] }
            let end = min(raw.count, dataStart + Self.uint32(raw, Self.headerSize + 4 * (group + 1)))
            guard at < end else { return [] }
            let count = Int(raw[at])
            at += 1
            var out: [Entry] = []
            out.reserveCapacity(count)
            for _ in 0..<count {
                guard at < end else { break }
                let from = at + 1, to = from + Int(raw[at])
                guard to < end else { break }
                out.append(Entry(word: String(decoding: raw[from..<to], as: UTF8.self),
                                 count: Self.count(byte: raw[to])))
                at = to + 1
            }
            return out
        }
    }

    private static func count(byte: UInt8) -> Double { exp2(Double(byte) / 8) - 1 }

    // ---- binary search over the signature-sorted groups

    private func find(_ signature: [UInt8], _ raw: UnsafeRawBufferPointer) -> Int? {
        var low = 0, high = groupCount
        while low < high {
            let mid = low + (high - low) / 2
            guard let at = start(of: mid, raw), let order = Self.compare(raw, at, signature) else { return nil }
            if order == 0 { return mid }
            if order < 0 { low = mid + 1 } else { high = mid }
        }
        return nil
    }

    private func start(of group: Int, _ raw: UnsafeRawBufferPointer) -> Int? {
        let at = dataStart + Self.uint32(raw, Self.headerSize + 4 * group)
        return at + 1 < raw.count ? at : nil
    }

    /// The signature of the group at `at` (that of its first word) against `signature`: < 0, 0 or > 0; nil if the
    /// bytes are no word of the columns.
    private static func compare(_ raw: UnsafeRawBufferPointer, _ at: Int, _ signature: [UInt8]) -> Int? {
        var i = at + 2
        let end = i + Int(raw[at + 1])
        guard end <= raw.count else { return nil }
        var n = 0
        while i < end {
            var symbol = Int(raw[i])
            i += 1
            if symbol == 0xC3, i < end { // every accented letter of the columns is U+00C0..U+00FF
                symbol = 0x80 | Int(raw[i] & 0x3F)
                i += 1
            }
            let mine = signatureByte[symbol]
            guard mine != 0 else { return nil }
            guard n < signature.count else { return 1 }
            if mine != signature[n] { return Int(mine) - Int(signature[n]) }
            n += 1
        }
        return n - signature.count
    }

    /// The signature character of each byte of ASCII and, from 0x80, of each letter U+00C0..U+00FF; 0: none.
    private static let signatureByte: [UInt8] = {
        var table = [UInt8](repeating: 0, count: 256)
        table[Int(UInt8(ascii: "-"))] = UInt8(ascii: "-")
        let letters = NaimerColumns.letterRows.joined().map { ($0.letter, $0.column) }
            + NaimerColumns.accentedLetters.map { ($0.letter, $0.column) }
        for (letter, column) in letters {
            guard let value = letter.unicodeScalars.first?.value else { continue }
            table[value < 0x80 ? Int(value) : 0x80 | Int(value & 0x3F)] = 48 + UInt8(column)
        }
        return table
    }()

    private static func uint32(_ raw: UnsafeRawBufferPointer, _ offset: Int) -> Int {
        Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
    }
}
