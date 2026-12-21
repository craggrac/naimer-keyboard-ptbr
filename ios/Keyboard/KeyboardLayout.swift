// Where everything sits on the keyboard, without UIKit (the Linux tests check it): the PC's ten columns as tall keys
// over the QWERTY letter rows (QAZ … UJM over all three, I K, O L and P over the first two), the ABC key under K, L
// and P, a bottom row with both Shift keys, 123, space, delete and return, and, only while a word is selected, a strip
// on top. The ABC key opens the normal keyboard (ExactRows): 26 letters of their own in staggered rows, Shift and
// delete, and a bottom row with 123, "10 colunas", space and return. The touch areas tile the whole keyboard with no
// dead gap: each key's area reaches halfway into the gaps around its face, and the edge keys reach the screen edges.
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

struct KeyboardLayout {
    static let columnCount = 10
    /// The columns over the ABC key: I K, O L and P stop at the second row, the ABC key takes their third.
    static let abcColumns = 7..<10
    static let topInset: CGFloat = 8
    static let bottomInset: CGFloat = 4
    static let stripTop: CGFloat = 5
    static let stripHeight: CGFloat = 38
    static let stripGap: CGFloat = 7

    let width: CGFloat
    let height: CGFloat
    let stripShown: Bool

    /// The keyboard's height: tall enough that the columns keep iOS-sized rows while the strip is shown; lower on a
    /// phone held sideways (wider than any phone is in portrait).
    static func preferredHeight(width: CGFloat) -> CGFloat { width >= 500 ? 196 : (width >= 400 ? 244 : 234) }

    /// The letter rows column `column` covers: three, or the first two over the ABC key.
    static func rows(ofColumn column: Int) -> Int { abcColumns.contains(column) ? 2 : 3 }

    var landscape: Bool { width >= 500 }
    var wide: Bool { width >= 400 }
    /// The bottom row's key height (iOS: 45 points on the Max and Plus phones, 42 on the others, less sideways).
    var keyHeight: CGFloat { landscape ? 38 : (wide ? 45 : 42) }
    var rowGap: CGFloat { landscape ? 8 : (wide ? 11 : 12) }
    /// The horizontal gap between faces; half of it is the margin at the screen edges.
    var columnGap: CGFloat { width < 350 ? 5 : 6 }

    var bottomFaceTop: CGFloat { height - Self.bottomInset - keyHeight }
    var keysFaceTop: CGFloat { stripShown ? Self.stripTop + Self.stripHeight + Self.stripGap : Self.topInset }
    var keysFaceBottom: CGFloat { bottomFaceTop - rowGap }
    var stripFace: CGRect {
        CGRect(x: columnGap / 2, y: Self.stripTop, width: max(0, width - columnGap), height: Self.stripHeight)
    }

    var stripArea: CGRect {
        guard stripShown else { return CGRect(x: 0, y: 0, width: width, height: 0) }
        return CGRect(x: 0, y: 0, width: width, height: (stripFace.maxY + keysFaceTop) / 2)
    }

    var keysArea: CGRect {
        let top = stripArea.maxY
        let bottom = (keysFaceBottom + bottomFaceTop) / 2
        return CGRect(x: 0, y: top, width: width, height: max(0, bottom - top))
    }

    var bottomArea: CGRect {
        let top = keysArea.maxY
        return CGRect(x: 0, y: top, width: width, height: max(0, height - top))
    }

    /// The upper keys (columns or symbol rows) inside `keysArea`.
    var keysGrid: KeyGrid {
        let area = keysArea
        return KeyGrid(size: area.size, faceTop: keysFaceTop - area.minY, faceBottom: keysFaceBottom - area.minY,
                       columnGap: columnGap, rowGap: rowGap)
    }

    /// The bottom row's faces inside `bottomArea`: from this y, `keyHeight` tall.
    var bottomFaceTopInArea: CGFloat { bottomFaceTop - bottomArea.minY }

    /// Point size of the column letters.
    var letterFontSize: CGFloat { width >= 400 ? 24 : (width >= 360 ? 22.5 : 20) }
}

/// The keys above the bottom row, in their own area: ten columns (or the symbol rows), faces from `faceTop` to
/// `faceBottom`, cut into three rows only when letters type themselves.
struct KeyGrid: Equatable {
    var size: CGSize
    var faceTop: CGFloat
    var faceBottom: CGFloat
    var columnGap: CGFloat
    var rowGap: CGFloat

    var faceHeight: CGFloat { max(0, faceBottom - faceTop) }
    /// The gap between separate rows: the layout's, smaller while the strip leaves less room.
    var splitGap: CGFloat { min(rowGap, max(6, faceHeight * 0.07)) }
    var rowHeight: CGFloat { max(0, (faceHeight - 2 * splitGap) / 3) }

    func slot(_ index: Int, of count: Int = KeyboardLayout.columnCount) -> CGRect {
        let w = size.width / CGFloat(max(1, count))
        return CGRect(x: CGFloat(index) * w, y: 0, width: w, height: size.height)
    }

    /// The column (or key of a row of `count`) a touch at `x` belongs to; points past the edges go to the edge keys.
    func index(atX x: CGFloat, of count: Int = KeyboardLayout.columnCount) -> Int {
        guard size.width > 0, count > 0 else { return 0 }
        var i = min(count - 1, max(0, Int((x / (size.width / CGFloat(count))).rounded(.down))))
        // the same edges as the keys' frames, to the last bit: a junction belongs to the key on its right
        if i + 1 < count, x >= slot(i + 1, of: count).minX {
            i += 1
        } else if i > 0, x < slot(i, of: count).minX {
            i -= 1
        }
        return i
    }

    func rowTop(_ row: Int) -> CGFloat { faceTop + CGFloat(row) * (rowHeight + splitGap) }
    func rowBottom(_ row: Int) -> CGFloat { rowTop(row) + rowHeight }
    func rowCenterY(_ row: Int) -> CGFloat { rowTop(row) + rowHeight / 2 }
    /// Where the touch areas of row `row` and the one under it meet: halfway through the gap between them.
    func junction(below row: Int) -> CGFloat { rowTop(row + 1) - splitGap / 2 }

    /// The letter row a touch at `y` means; the boundaries are halfway through the gaps between separate rows.
    func row(atY y: CGFloat) -> Int {
        if y < junction(below: 0) { return 0 }
        if y < junction(below: 1) { return 1 }
        return 2
    }

    /// The touch band of row `row` (for the symbol rows): the first reaches the top, the last the bottom.
    func band(_ row: Int) -> ClosedRange<CGFloat> {
        let top: CGFloat = row <= 0 ? 0 : junction(below: row - 1)
        let bottom: CGFloat = row >= 2 ? size.height : junction(below: row)
        return top...max(top, bottom)
    }

    /// The height of the touch area of a column over `rows` rows, from the top: the whole area, or down to the
    /// junction above the ABC key.
    func columnHeight(rows: Int) -> CGFloat { rows >= 3 ? size.height : junction(below: rows - 1) }

    /// A whole column's face over `rows` rows, in its slot's coordinates.
    func columnFace(slotWidth: CGFloat, rows: Int = 3) -> CGRect {
        CGRect(x: columnGap / 2, y: faceTop, width: max(0, slotWidth - columnGap),
               height: max(0, rowBottom(min(3, max(1, rows)) - 1) - faceTop))
    }

    /// One letter's face when the letters are separate keys: the column's last letter reaches the column's bottom
    /// (the second row over the ABC key), so i k, o l and p leave no hole.
    func letterFace(row: Int, count: Int, slotWidth: CGFloat, rows: Int = 3) -> CGRect {
        let top = rowTop(row)
        let bottom = row >= count - 1 ? rowBottom(min(3, max(1, rows)) - 1) : rowBottom(row)
        return CGRect(x: columnGap / 2, y: top, width: max(0, slotWidth - columnGap), height: max(0, bottom - top))
    }

    /// The ABC key's touch area: the third row under K, L and P, out to the right edge and down to the bottom row.
    var abcArea: CGRect {
        let x = slot(KeyboardLayout.abcColumns.lowerBound).minX
        let top = junction(below: 1)
        return CGRect(x: x, y: top, width: max(0, size.width - x), height: max(0, size.height - top))
    }

    /// The ABC key's face: one key three columns wide, in the third row's place, one gap from I K, O L and P.
    var abcFace: CGRect {
        let x = slot(KeyboardLayout.abcColumns.lowerBound).minX + columnGap / 2
        return CGRect(x: x, y: rowTop(2), width: max(0, size.width - columnGap / 2 - x), height: rowHeight)
    }

    /// Whether a touch at `point` is the ABC key's (else it is the column's under it).
    func isABC(_ point: CGPoint) -> Bool {
        index(atX: point.x) >= KeyboardLayout.abcColumns.lowerBound && point.y >= junction(below: 1)
    }
}

enum BottomKey: Equatable {
    case shiftLeft, plane, globe, space, shiftRight, delete, enter
    /// "10 colunas": back from the normal keyboard to the ten columns.
    case columns
}

/// The bottom row. With the ten columns: left Shift, 123, the globe when the phone has no globe of its own, space,
/// right Shift, delete, return. With the normal keyboard (`exact`), as on the iPhone's own: 123, the globe, "10
/// colunas", space, return (Shift and delete are beside Z and M). Weights are in columns: they add up to ten.
struct BottomRow {
    let keys: [BottomKey]
    let weights: [CGFloat]

    init(globe: Bool, exact: Bool = false) {
        switch (exact, globe) {
        case (false, true):
            keys = [.shiftLeft, .plane, .globe, .space, .shiftRight, .delete, .enter]
            weights = [1.2, 1.15, 1.0, 2.95, 1.0, 1.2, 1.5]
        case (false, false):
            keys = [.shiftLeft, .plane, .space, .shiftRight, .delete, .enter]
            weights = [1.25, 1.25, 3.4, 1.1, 1.25, 1.75]
        case (true, true):
            keys = [.plane, .globe, .columns, .space, .enter]
            weights = [1.15, 1.0, 2.1, 3.5, 2.25]
        case (true, false):
            keys = [.plane, .columns, .space, .enter]
            weights = [1.25, 2.25, 4.0, 2.5]
        }
    }

    /// Each key's touch area across `width` (contiguous, edge to edge).
    func slots(width: CGFloat, height: CGFloat) -> [CGRect] {
        let total = weights.reduce(0, +)
        guard total > 0 else { return [] }
        var x: CGFloat = 0
        return weights.map { weight in
            let w = width * weight / total
            defer { x += w }
            return CGRect(x: x, y: 0, width: w, height: height)
        }
    }

    func index(atX x: CGFloat, width: CGFloat) -> Int {
        let slots = slots(width: width, height: 1)
        guard let last = slots.indices.last else { return 0 }
        return slots.firstIndex { x < $0.maxX } ?? last
    }
}

/// A key of the normal keyboard: a letter of its own, Shift (beside Z) or delete (beside M).
enum ExactKey: Equatable {
    case letter(String)
    case shift
    case delete
}

/// The normal iPhone keyboard the ABC key opens, in the three rows' places: Q to P across, A to L half a key in, then
/// Shift, Z to M and delete. Every letter is a key of its own and types itself; held, a letter offers its accents.
enum ExactRows {
    static let letters: [[String]] = ["qwertyuiop", "asdfghjkl", "zxcvbnm"].map { $0.map(String.init) }

    /// What holding a letter offers, as the iPhone's PT-BR keyboard does (the letter itself first).
    static let accents: [String: [String]] = [
        "a": ["a", "á", "à", "â", "ã", "ä"],
        "e": ["e", "é", "ê", "è", "ë"],
        "i": ["i", "í", "î", "ì", "ï"],
        "o": ["o", "ó", "ô", "õ", "ò", "ö"],
        "u": ["u", "ú", "ü", "ù", "û"],
        "c": ["c", "ç"],
        "n": ["n", "ñ"],
    ]

    /// One key across a row: its touch area (`minX`..<`maxX`; the row's areas tile it edge to edge) and its face.
    struct Slot: Equatable {
        let key: ExactKey
        let minX: CGFloat
        let maxX: CGFloat
        let faceMinX: CGFloat
        let faceMaxX: CGFloat
    }

    /// The keys of row `row` across `width`, faces `gap` apart (half a gap from the screen edges), in key widths of a
    /// tenth of the width: the second row is half a key in (its edge keys reach the edges), Shift and delete take a
    /// key and a half each beside the seven letters of the third.
    static func slots(row: Int, width: CGFloat, gap: CGFloat) -> [Slot] {
        let u = width / 10
        let letters = Self.letters[max(0, min(2, row))]
        // each key: where its touch area starts (the first at the left edge), and its face
        var keys: [(key: ExactKey, start: CGFloat, faceMinX: CGFloat, faceMaxX: CGFloat)] = []
        let first: CGFloat = row == 0 ? 0 : (row == 1 ? u / 2 : 1.5 * u)
        if row >= 2 { keys.append((.shift, 0, gap / 2, 1.25 * u)) }
        for (i, text) in letters.enumerated() {
            let x = first + CGFloat(i) * u
            keys.append((.letter(text), keys.isEmpty ? 0 : x, x + gap / 2, x + u - gap / 2))
        }
        if row >= 2 { keys.append((.delete, 8.5 * u, 8.75 * u, width - gap / 2)) }
        // one key's area ends exactly where the next one's starts; the last reaches the right edge
        return keys.indices.map { i in
            Slot(key: keys[i].key, minX: keys[i].start, maxX: i + 1 < keys.count ? keys[i + 1].start : width,
                 faceMinX: keys[i].faceMinX, faceMaxX: keys[i].faceMaxX)
        }
    }

    /// The key of `slots` a touch at `x` belongs to; points past the edges go to the edge keys.
    static func index(atX x: CGFloat, in slots: [Slot]) -> Int {
        slots.firstIndex { x < $0.maxX } ?? max(0, slots.count - 1)
    }
}

/// The 123 plane: digits, punctuation and accented letters, each a key of its own, in the three rows' places.
enum SymbolPlane {
    static let digits: [(title: String, code: UInt16)] = [
        ("1", 18), ("2", 19), ("3", 20), ("4", 21), ("5", 23),
        ("6", 22), ("7", 26), ("8", 28), ("9", 25), ("0", 29),
    ]
    // character, Mac key code (nil: typed here, ending the PC's line), whether Shift is part of the character
    static let marks: [(title: String, code: UInt16?, shift: Bool)] = [
        (",", 43, false), (".", 47, false), ("?", 44, true), ("!", 18, true),
        ("-", 27, false), ("/", 44, false), (":", nil, false), (";", nil, false),
        ("(", 25, true), (")", 29, true), ("@", 19, true), ("\"", 39, true), ("'", 39, false),
    ]

    static var rows: [[TypedKey]] {
        [
            digits.map { .symbol($0.title, code: $0.code, shift: false) },
            marks.map { .symbol($0.title, code: $0.code, shift: $0.shift) },
            NaimerColumns.accentedLetters.map { .letter($0.letter, column: $0.column) },
        ]
    }
}

/// One key's touches: a press lasts from touch down to lift however the finger moves (a drag is one key); a second
/// finger on a key already down ends the first press before starting its own; a lift that no longer owns the key
/// changes nothing. A press cancelled (the key going away, the system taking the touch) ends without a lift: the keys
/// that type when lifted (the normal keyboard's) type nothing then.
struct PressTracker {
    enum Step: Equatable {
        case press
        case release
        case cancel
    }

    private(set) var owner: AnyHashable?

    mutating func begin(_ touch: AnyHashable) -> [Step] {
        var steps: [Step] = []
        if owner != nil { steps.append(.release) }
        owner = touch
        steps.append(.press)
        return steps
    }

    mutating func end(_ touch: AnyHashable) -> [Step] {
        guard owner == touch else { return [] }
        owner = nil
        return [.release]
    }

    /// Whether `touch` is the one pressing the key (a finger moving on it counts only if it is).
    func owns(_ touch: AnyHashable) -> Bool { owner == touch }

    /// The key is going away, or the system took the touch: the press ends without counting as a lift.
    mutating func cancel() -> [Step] {
        guard owner != nil else { return [] }
        owner = nil
        return [.cancel]
    }

    /// The system took `touch` from the key (touchesCancelled): like `cancel`, if it is the one pressing.
    mutating func cancel(_ touch: AnyHashable) -> [Step] {
        guard owner == touch else { return [] }
        return cancel()
    }
}
