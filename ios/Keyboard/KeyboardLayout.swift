// Where everything sits on the keyboard, without UIKit (the Linux tests check it): the PC's ten columns as ten tall
// keys over the height of the three QWERTY letter rows, a bottom row with both Shift keys, 123, space, delete and
// return, and, only while a word is selected, a strip on top. The touch areas tile the whole keyboard with no dead gap:
// each key's area reaches halfway into the gaps around its face, and the columns reach the screen edges.
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

struct KeyboardLayout {
    static let columnCount = 10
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
    func rowCenterY(_ row: Int) -> CGFloat { rowTop(row) + rowHeight / 2 }

    /// The letter row a touch at `y` means; the boundaries are halfway through the gaps between separate rows.
    func row(atY y: CGFloat) -> Int {
        if y < rowTop(1) - splitGap / 2 { return 0 }
        if y < rowTop(2) - splitGap / 2 { return 1 }
        return 2
    }

    /// The touch band of row `row` (for the symbol rows): the first reaches the top, the last the bottom.
    func band(_ row: Int) -> ClosedRange<CGFloat> {
        let top: CGFloat = row <= 0 ? 0 : rowTop(row) - splitGap / 2
        let bottom: CGFloat = row >= 2 ? size.height : rowTop(row + 1) - splitGap / 2
        return top...max(top, bottom)
    }

    /// What a touch at `point` (in the slot's coordinates) of column `column` shows at first, and types if nothing
    /// reads the column: the letter of the touched row. While the columns are whole (`whole`) the empty places under
    /// K, L and P are the PC's marks of those keys (, . ; and / ' side by side: the touched side's); when letters type
    /// themselves the column's last letter takes the rows below it. Either way the PC or the decoder gets the column,
    /// with no preference among what it reads.
    func reading(column: Int, at point: CGPoint, slotWidth: CGFloat, whole: Bool) -> String {
        let letters = NaimerColumns.columnLetters[column]
        let row = row(atY: point.y)
        if row < letters.count { return letters[row] }
        let marks = NaimerColumns.marks(column: column, row: row)
        guard whole, !marks.isEmpty else { return letters[letters.count - 1] }
        let side = Int((point.x / max(1, slotWidth) * CGFloat(marks.count)).rounded(.down))
        return String(marks[min(marks.count - 1, max(0, side))].plain)
    }

    /// A whole column's face, in its slot's coordinates.
    func columnFace(slotWidth: CGFloat) -> CGRect {
        CGRect(x: columnGap / 2, y: faceTop, width: max(0, slotWidth - columnGap), height: faceHeight)
    }

    /// One letter's face when the letters are separate keys: the column's last letter reaches the column's bottom,
    /// so i k, o l and p leave no hole.
    func letterFace(row: Int, count: Int, slotWidth: CGFloat) -> CGRect {
        let top = rowTop(row)
        let bottom = row >= count - 1 ? faceBottom : top + rowHeight
        return CGRect(x: columnGap / 2, y: top, width: max(0, slotWidth - columnGap), height: max(0, bottom - top))
    }
}

enum BottomKey: Equatable {
    case shiftLeft, plane, globe, space, shiftRight, delete, enter
}

/// The bottom row: left Shift, 123, the globe when the phone has no globe of its own, space, right Shift, delete,
/// return. Weights are in columns: they add up to ten.
struct BottomRow {
    let keys: [BottomKey]
    let weights: [CGFloat]

    init(globe: Bool) {
        if globe {
            keys = [.shiftLeft, .plane, .globe, .space, .shiftRight, .delete, .enter]
            weights = [1.2, 1.15, 1.0, 2.95, 1.0, 1.2, 1.5]
        } else {
            keys = [.shiftLeft, .plane, .space, .shiftRight, .delete, .enter]
            weights = [1.25, 1.25, 3.4, 1.1, 1.25, 1.75]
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
/// changes nothing.
struct PressTracker {
    enum Step: Equatable {
        case press
        case release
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

    mutating func cancel() -> [Step] {
        guard owner != nil else { return [] }
        owner = nil
        return [.release]
    }
}
