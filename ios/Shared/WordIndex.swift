// The compact PT-BR alternatives index built at build time from decoder/lang/pt (dictionary + frequencies).
// Words are grouped by their ten-key column signature; looking up a selected word's signature gives real words
// that the same column keys can produce (viação and viadão share the same keys because ç and d are one column).
import Foundation

struct WordIndex {
    private static let magic: [UInt8] = [0x4E, 0x4D, 0x50, 0x54] // "NMPT"
    private static let version: UInt8 = 1
    private static let headerSize = 12

    private let data: Data
    private let groupCount: Int
    private let dataStart: Int

    init?(data: Data) {
        guard data.count >= Self.headerSize else { return nil }
        for (index, expected) in Self.magic.enumerated() {
            guard data[data.startIndex + index] == expected else { return nil }
        }
        guard data[data.startIndex + 4] == Self.version else { return nil }
        guard let count = Self.readUInt32(data, 8) else { return nil }
        // The offset table holds count + 1 UInt32 values after the header.
        guard let groups = Int(exactly: count), groups >= 0 else { return nil }
        let maxGroups = (data.count - Self.headerSize) / 4 - 1
        guard groups <= maxGroups else { return nil }
        let start = Self.headerSize + 4 * (groups + 1)
        guard let last = Self.readUInt32(data, Self.headerSize + 4 * groups), Int(last) <= data.count - start else {
            return nil
        }
        self.data = data
        self.groupCount = groups
        self.dataStart = start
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
    /// best (dictionary words, then frequency) first.
    func alternatives(for selected: String, limit: Int = 8) -> [String] {
        guard limit > 0 else { return [] }
        let trimmed = selected.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let signature = NaimerColumns.signature(for: trimmed) else { return [] }
        guard let group = findGroup(signature: signature), let words = words(inGroup: group) else { return [] }
        let wanted = trimmed.precomposedStringWithCanonicalMapping.lowercased()
        var result: [String] = []
        result.reserveCapacity(min(limit, words.count))
        for word in words {
            if word.precomposedStringWithCanonicalMapping.lowercased() == wanted { continue }
            result.append(word)
            if result.count >= limit { break }
        }
        return result
    }

    // ---- binary search over the signature-sorted groups

    private func findGroup(signature: String) -> Int? {
        var low = 0
        var high = groupCount
        while low < high {
            let mid = low + (high - low) / 2
            guard let groupSignature = firstSignature(inGroup: mid) else { return nil }
            if groupSignature < signature {
                low = mid + 1
            } else {
                high = mid
            }
        }
        guard low < groupCount, firstSignature(inGroup: low) == signature else { return nil }
        return low
    }

    private func firstSignature(inGroup index: Int) -> String? {
        guard let bounds = bounds(ofGroup: index), bounds.start < bounds.end else { return nil }
        guard let count = byte(bounds.start), count > 0 else { return nil }
        guard let word = word(at: bounds.start + 1, limit: bounds.end) else { return nil }
        return NaimerColumns.signature(for: word)
    }

    private func words(inGroup index: Int) -> [String]? {
        guard let bounds = bounds(ofGroup: index), bounds.start < bounds.end else { return nil }
        guard let count = byte(bounds.start) else { return nil }
        var position = bounds.start + 1
        var words: [String] = []
        words.reserveCapacity(Int(count))
        for _ in 0..<Int(count) {
            guard let word = word(at: position, limit: bounds.end), let next = nextOffset(afterWordAt: position, limit: bounds.end)
            else { return nil }
            words.append(word)
            position = next
        }
        return words
    }

    private func word(at position: Int, limit: Int) -> String? {
        guard position < limit, let length = byte(position) else { return nil }
        let start = position + 1
        let end = start + Int(length)
        guard end <= limit else { return nil }
        let slice = data[(data.startIndex + start)..<(data.startIndex + end)]
        return String(decoding: slice, as: UTF8.self)
    }

    private func nextOffset(afterWordAt position: Int, limit: Int) -> Int? {
        guard position < limit, let length = byte(position) else { return nil }
        let next = position + 1 + Int(length)
        return next <= limit ? next : nil
    }

    private func bounds(ofGroup index: Int) -> (start: Int, end: Int)? {
        guard index >= 0, index < groupCount else { return nil }
        guard let startOffset = Self.readUInt32(data, Self.headerSize + 4 * index),
              let endOffset = Self.readUInt32(data, Self.headerSize + 4 * (index + 1)),
              endOffset >= startOffset else { return nil }
        let start = dataStart + Int(startOffset)
        let end = dataStart + Int(endOffset)
        guard start <= data.count, end <= data.count, start <= end else { return nil }
        return (start, end)
    }

    private func byte(_ offset: Int) -> UInt8? {
        guard offset >= 0, offset < data.count else { return nil }
        return data[data.startIndex + offset]
    }

    private static func readUInt32(_ data: Data, _ offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        let base = data.startIndex + offset
        let b0 = UInt32(data[base])
        let b1 = UInt32(data[base + 1]) << 8
        let b2 = UInt32(data[base + 2]) << 16
        let b3 = UInt32(data[base + 3]) << 24
        return b0 | b1 | b2 | b3
    }
}
