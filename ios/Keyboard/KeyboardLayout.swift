// Where everything sits on the keyboard, without UIKit (the Linux tests check it): the PC's ten columns as ten keys,
// each with its letters in one compact group in its middle (I K, O L and P shorter, over the ABC key), the ABC key
// under K, L and P, a bottom row with both Shift keys, 123, space, delete and return. Over the columns, a band: the digits 1 to
// 0, one over each column, while the columns are whole (the PC or the iPhone reads them) and the phone has the room;
// in their place, three slots with what the word being typed may be, or the strip of a selected word's alternatives. The ABC key opens the normal
// keyboard (ExactRows): 26 letters of their own in staggered rows, Shift and delete, and a bottom row with 123, "10
// colunas", space and return. 123 opens the panels of special characters (SymbolPlane.swift) in the three rows' places,
// over a bottom row with ABC, space and return. The touch areas tile the whole keyboard with no dead gap: each key's
// area reaches halfway into the gaps around its face, and the edge keys reach the screen edges.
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
    /// The face height of the band over the keys (the digits, or the strip).
    static let bandHeight: CGFloat = 30
    /// The digits show only if the columns keep at least this much face under them: the letters' group and the ABC key
    /// with room around them.
    static let columnsUnderDigits: CGFloat = 96
    /// Point sizes of a whole column's letters, at every width: the main one (A S D F G H J K L, and P), and the ones
    /// over and under it (Q W E … I O, Z X C … M).
    static let homeFontSize: CGFloat = 24
    static let minorFontSize: CGFloat = 13
    static let digitFontSize: CGFloat = 17
    static let suggestionFontSize: CGFloat = 17

    let width: CGFloat
    let height: CGFloat
    let stripShown: Bool
    /// The digits are wanted (the columns are whole and showing); they show if there is room and no strip.
    let digits: Bool

    init(width: CGFloat, height: CGFloat, stripShown: Bool, digits: Bool = false) {
        self.width = width
        self.height = height
        self.stripShown = stripShown
        self.digits = digits
    }

    /// The keyboard's height, the same in every mode: about the iPhone's own (216 on most phones), so the normal
    /// keyboard's rows are as tall as its keys, and the columns under the band about as tall as three rows of text;
    /// lower on a phone held sideways (wider than any phone is in portrait).
    static func preferredHeight(width: CGFloat) -> CGFloat { width >= 500 ? 196 : (width >= 400 ? 219 : 216) }

    /// The letter rows column `column` covers: three, or the first two over the ABC key.
    static func rows(ofColumn column: Int) -> Int { abcColumns.contains(column) ? 2 : 3 }

    var landscape: Bool { width >= 500 }
    var wide: Bool { width >= 400 }
    /// The bottom row's key height (iOS: 45 points on the Max and Plus phones, 42 on the others, less sideways).
    var keyHeight: CGFloat { landscape ? 38 : (wide ? 45 : 42) }
    var rowGap: CGFloat { landscape ? 8 : 10 }
    /// The horizontal gap between faces; half of it is the margin at the screen edges.
    var columnGap: CGFloat { width < 350 ? 5 : 6 }

    var bottomFaceTop: CGFloat { height - Self.bottomInset - keyHeight }
    var keysFaceBottom: CGFloat { bottomFaceTop - rowGap }
    /// Where the keys' faces start under the band: one row gap below it.
    var keysTopUnderBand: CGFloat { Self.topInset + Self.bandHeight + rowGap }
    /// The digits fit over the columns.
    var digitsFit: Bool { keysFaceBottom - keysTopUnderBand >= Self.columnsUnderDigits }
    /// The digit row is up: wanted, with room, and no strip in its place.
    var digitsShown: Bool { digits && !stripShown && digitsFit }
    /// The band over the keys is up (the digits or the strip). The keys start at the same height under either: the
    /// strip takes the digits' place, the columns do not move.
    var bandShown: Bool { stripShown || digitsShown }
    var keysFaceTop: CGFloat { bandShown ? keysTopUnderBand : Self.topInset }
    /// The band's face (the strip's, and the digits' height), one row gap above the keys' faces.
    var bandFace: CGRect {
        CGRect(x: columnGap / 2, y: Self.topInset, width: max(0, width - columnGap), height: Self.bandHeight)
    }

    var bandArea: CGRect {
        guard bandShown else { return CGRect(x: 0, y: 0, width: width, height: 0) }
        return CGRect(x: 0, y: 0, width: width, height: (bandFace.maxY + keysTopUnderBand) / 2)
    }

    /// The digit row inside `bandArea`: ten slots edge to edge, the same as the columns', faces as tall as the band's.
    var digitsGrid: KeyGrid {
        KeyGrid(size: bandArea.size, faceTop: bandFace.minY, faceBottom: bandFace.maxY, columnGap: columnGap,
                rowGap: rowGap)
    }

    /// The slot of `digitsGrid`, cut into as many as the suggestions shown at most, whose suggestion a finger that went
    /// down on it is still on at `point`: a finger is not steady, and the keyboard's own top edge is near.
    func isOnSuggestion(_ slot: Int, _ point: CGPoint) -> Bool {
        digitsGrid.slot(slot, of: TypoCorrector.suggested).insetBy(dx: -12, dy: -24).contains(point)
    }

    var keysArea: CGRect {
        let top = bandArea.maxY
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

    /// Point size of the letters when they are separate keys (and of the normal keyboard's).
    var letterFontSize: CGFloat { width >= 400 ? 24 : (width >= 360 ? 22.5 : 20) }

    /// Which of a whole column's `count` letters is its main one: the home row's (the middle of three, K of I K, L of
    /// O L), or P alone.
    static func homeLetter(count: Int) -> Int { count >= 2 ? 1 : 0 }

    /// The middles of the lines of a whole column's `count` letters: set one right under the other like lines of text
    /// (`minorLine` and `homeLine` tall), the group around `middle`, its face's. P takes the second line of I K and O L
    /// beside it, so K, L and P are on one line.
    static func letterCenters(count: Int, minorLine: CGFloat, homeLine: CGFloat, middle: CGFloat) -> [CGFloat] {
        let apart = (minorLine + homeLine) / 2
        if count >= 3 { return [middle - apart, middle, middle + apart] }
        let home = middle + minorLine / 2
        return count == 2 ? [home - apart, home] : [home]
    }
}

/// The digit row over the whole columns: 1 to 9 and 0, one over each column, each typing its digit exactly (the 123
/// plane's keys: the PC's key for it, no Shift of its own).
enum DigitRow {
    static let keys: [TypedKey] = SymbolPlane.digits.map(\.typed)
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
    /// The gap between separate rows: the layout's, smaller while the strip leaves the rows less than 38 points.
    var splitGap: CGFloat { min(rowGap, max(5, (faceHeight - 3 * 38) / 2)) }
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

    /// How far a touch at `x` of a slot `width` wide is from the slot's middle, in slots: -0.5 at its left edge, 0.5 at
    /// its right one (and past them); nil before the keys have a size.
    static func offset(atX x: CGFloat, slotWidth width: CGFloat) -> Double? {
        width > 0 ? Double(min(0.5, max(-0.5, x / width - 0.5))) : nil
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

    /// The ABC key's face: the third row's place, but no less than 36 points tall under the band (about a third of the
    /// columns where they are shorter than that), so it is still an easy key; a gap over it, then I K, O L and P.
    var abcFaceHeight: CGFloat { max(rowHeight, min(36, faceHeight * 0.34)) }
    var abcGap: CGFloat { max(splitGap, 6) }
    var upperFaceBottom: CGFloat { faceBottom - abcFaceHeight - abcGap }
    /// Where I K, O L and P's touch areas end and the ABC key's begins: halfway through the gap between them.
    var abcJunction: CGFloat { upperFaceBottom + abcGap / 2 }

    /// The height of the touch area of a column over `rows` rows, from the top: the whole area, or down to the
    /// junction above the ABC key.
    func columnHeight(rows: Int) -> CGFloat { rows >= 3 ? size.height : abcJunction }

    /// The bottom of the face of a column over `rows` rows.
    func columnFaceBottom(rows: Int) -> CGFloat { rows >= 3 ? faceBottom : upperFaceBottom }

    /// A whole column's face over `rows` rows, in its slot's coordinates.
    func columnFace(slotWidth: CGFloat, rows: Int = 3) -> CGRect {
        CGRect(x: columnGap / 2, y: faceTop, width: max(0, slotWidth - columnGap),
               height: max(0, columnFaceBottom(rows: rows) - faceTop))
    }

    /// One letter's face when the letters are separate keys: the column's last letter reaches the column's bottom
    /// (above the ABC key for these three), so i k, o l and p leave no hole.
    func letterFace(row: Int, count: Int, slotWidth: CGFloat, rows: Int = 3) -> CGRect {
        let top = rowTop(row)
        let bottom = row >= count - 1 ? columnFaceBottom(rows: rows) : rowBottom(row)
        return CGRect(x: columnGap / 2, y: top, width: max(0, slotWidth - columnGap), height: max(0, bottom - top))
    }

    /// The ABC key's touch area: everything under K, L and P, out to the right edge and down to the bottom row.
    var abcArea: CGRect {
        let x = slot(KeyboardLayout.abcColumns.lowerBound).minX
        let top = abcJunction
        return CGRect(x: x, y: top, width: max(0, size.width - x), height: max(0, size.height - top))
    }

    /// The ABC key's face: one key three columns wide, one gap under I K, O L and P.
    var abcFace: CGRect {
        let x = slot(KeyboardLayout.abcColumns.lowerBound).minX + columnGap / 2
        return CGRect(x: x, y: faceBottom - abcFaceHeight, width: max(0, size.width - columnGap / 2 - x),
                      height: abcFaceHeight)
    }

    /// Whether a touch at `point` is the ABC key's (else it is the column's under it).
    func isABC(_ point: CGPoint) -> Bool {
        index(atX: point.x) >= KeyboardLayout.abcColumns.lowerBound && point.y >= abcJunction
    }
}

enum BottomKey: Equatable {
    case shiftLeft, plane, globe, space, shiftRight, delete, enter
    /// "10 colunas": back from the normal keyboard to the ten columns.
    case columns
}

/// The bottom row. With the ten columns: left Shift, 123, the globe when the phone has no globe of its own, space,
/// right Shift, delete, return; without the globe, right Shift is under J and delete and return end where the ABC key
/// does. With the normal keyboard (`exact`), as on the iPhone's own: 123, the globe, "10 colunas", space, return (Shift
/// and delete are beside Z and M). With the special characters (`symbols`), as on the iPhone's own: ABC (the 123 key,
/// going back), the globe, space, return; ABC reaches over where 123 was on either keyboard, so a second tap there
/// comes back (and never meets the globe). Weights are in columns: they add up to ten.
struct BottomRow {
    let keys: [BottomKey]
    let weights: [CGFloat]

    init(globe: Bool, exact: Bool = false, symbols: Bool = false) {
        switch (symbols, exact, globe) {
        case (true, _, true):
            keys = [.plane, .globe, .space, .enter]
            weights = [2.35, 1.15, 4.25, 2.25]
        case (true, _, false):
            keys = [.plane, .space, .enter]
            weights = [2.5, 5.0, 2.5]
        case (false, false, true):
            keys = [.shiftLeft, .plane, .globe, .space, .shiftRight, .delete, .enter]
            weights = [1.2, 1.15, 1.0, 2.95, 1.0, 1.2, 1.5]
        case (false, false, false):
            keys = [.shiftLeft, .plane, .space, .shiftRight, .delete, .enter]
            weights = [1.25, 1.25, 3.5, 1.0, 1.5, 1.5]
        case (false, true, true):
            keys = [.plane, .globe, .columns, .space, .enter]
            weights = [1.15, 1.0, 2.1, 3.5, 2.25]
        case (false, true, false):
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

/// One key across a row of keys of their own widths (the normal keyboard's, the special characters'): its touch area
/// (`minX`..<`maxX`; a row's areas tile it edge to edge) and its face.
struct KeySlot<Key: Equatable>: Equatable {
    let key: Key
    let minX: CGFloat
    let maxX: CGFloat
    let faceMinX: CGFloat
    let faceMaxX: CGFloat

    /// A row from its keys, each with where its touch area starts and its face: one key's area ends exactly where the
    /// next one's starts; the last reaches the right edge.
    static func tiled(_ keys: [(key: Key, start: CGFloat, faceMinX: CGFloat, faceMaxX: CGFloat)],
                      width: CGFloat) -> [KeySlot] {
        keys.indices.map { i in
            KeySlot(key: keys[i].key, minX: keys[i].start, maxX: i + 1 < keys.count ? keys[i + 1].start : width,
                    faceMinX: keys[i].faceMinX, faceMaxX: keys[i].faceMaxX)
        }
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

    /// The keys of row `row` across `width`, faces `gap` apart (half a gap from the screen edges), in key widths of a
    /// tenth of the width: the second row is half a key in (its edge keys reach the edges), Shift and delete take a
    /// key and a half each beside the seven letters of the third.
    static func slots(row: Int, width: CGFloat, gap: CGFloat) -> [KeySlot<ExactKey>] {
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
        return KeySlot.tiled(keys, width: width)
    }

    /// The key of `slots` a touch at `x` belongs to; points past the edges go to the edge keys.
    static func index<Key>(atX x: CGFloat, in slots: [KeySlot<Key>]) -> Int {
        slots.firstIndex { x < $0.maxX } ?? max(0, slots.count - 1)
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

    /// Another key takes over while this one is held (123 with a letter still down): the press ends as a lift, so what
    /// it types goes in first.
    mutating func finish() -> [Step] {
        guard owner != nil else { return [] }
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
