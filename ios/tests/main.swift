// Portable tests for the iPhone keyboard's pure-Swift parts (columns, selection, word index, geometry, the typing
// session, the link to the PC) and for its protocol against the real linux/naimer_linux.py (ios/tests/pc_harness.py).
// The UIKit controller itself is tested in the Simulator (ios/KeyboardTests). Build and run (Linux or macOS):
//   ios/tests/run.sh
import Foundation

var failures = 0

func check(_ condition: Bool, _ message: String, file: String = #file, line: Int = #line) {
    if condition { return }
    failures += 1
    print("FAIL \(URL(fileURLWithPath: file).lastPathComponent):\(line): \(message)")
}

func checkEqual<T: Equatable>(_ got: T, _ want: T, _ message: String, file: String = #file, line: Int = #line) {
    if got == want { return }
    failures += 1
    print("FAIL \(URL(fileURLWithPath: file).lastPathComponent):\(line): \(message): got \(got), want \(want)")
}

// ---- ten columns

checkEqual(NaimerColumns.count, 10, "ten logical columns")
checkEqual(NaimerColumns.pcCodes, [0, 1, 2, 3, 5, 4, 38, 40, 37, 41], "PC home-row key codes")
checkEqual(NaimerColumns.homeLetters, ["a", "s", "d", "f", "g", "h", "j", "k", "l", "p"],
           "what a column's key the PC lets through types: its home key's letter, p for the PC's ;")
checkEqual(NaimerColumns.marks, Set(",.;/'<>:?\""), "the marks on the PC's ten keys")
checkEqual(NaimerColumns.letterRows.count, 3, "three QWERTY letter rows")
for row in NaimerColumns.letterRows {
    for pair in row {
        checkEqual(NaimerColumns.column(for: pair.letter.first!), pair.column, "column of \(pair.letter)")
        check(pair.column >= 0 && pair.column < NaimerColumns.count, "column in range for \(pair.letter)")
    }
}
for pair in NaimerColumns.accentedLetters {
    checkEqual(NaimerColumns.column(for: pair.letter.first!), pair.column, "column of accented \(pair.letter)")
}
// ç and d share the same column (viação and viadão use the same keys).
checkEqual(NaimerColumns.column(for: "ç"), NaimerColumns.column(for: "d"), "ç and d share a column")
checkEqual(NaimerColumns.column(for: "ç"), 2, "ç is in column 2")
checkEqual(NaimerColumns.signature(for: "viação"), "370208", "signature of viação")
checkEqual(NaimerColumns.signature(for: "viadão"), "370208", "signature of viadão")
checkEqual(NaimerColumns.signature(for: "VIAÇÃO"), "370208", "signature ignores case")
checkEqual(NaimerColumns.signature(for: "viadão"), NaimerColumns.signature(for: "viação"), "viação/viadão signature")
check(NaimerColumns.signature(for: "viação!") == nil, "non-column punctuation rejects signature")
check(NaimerColumns.signature(for: "") == nil, "empty word has no signature")
check(NaimerColumns.signature(for: "-") == nil, "separator only has no signature")

// ---- selection parsing, punctuation and case

guard let wrapped = SelectionWord.parse("  (Viação), ") else {
    check(false, "parse selection with spaces and punctuation")
    fatalError("cannot continue")
}
checkEqual(wrapped.full, "  (Viação), ", "keeps the selected text")
checkEqual(wrapped.prefix, "  (", "keeps leading spaces and punctuation")
checkEqual(wrapped.token, "Viação", "extracts the word")
checkEqual(wrapped.suffix, "), ", "keeps trailing punctuation and spaces")
checkEqual(wrapped.signature, "370208", "selection signature")
checkEqual(wrapped.prefix + SelectionWord.styled("viadão", like: wrapped.token) + wrapped.suffix,
           "  (Viadão), ", "replacement preserves punctuation and spaces and case")
checkEqual(wrapped.prefix + "v" + wrapped.suffix, "  (v), ", "first retyped letter preserves punctuation")

let plain = SelectionWord.parse("viação!")
checkEqual(plain?.prefix ?? "?", "", "no leading punctuation")
checkEqual(plain?.token ?? "?", "viação", "word before punctuation")
checkEqual(wrapped.replacingToken(with: "c"), "  (c), ", "first literal keeps comma and space suffix")
checkEqual(wrapped.cursorOffsetBeforeSuffix, 3, "cursor moves back over comma and space suffix")
checkEqual(plain?.replacingToken(with: "c") ?? "?", "c!", "first literal keeps suffix")
checkEqual(plain?.cursorOffsetBeforeSuffix ?? -1, 1, "cursor moves back over suffix")
if let emoji = SelectionWord.parse("😀viação, ") {
    checkEqual(emoji.prefix, "😀", "emoji stays in prefix")
    checkEqual(emoji.suffix, ", ", "emoji selection keeps suffix")
    checkEqual(emoji.replacingToken(with: "c"), "😀c, ", "first literal keeps emoji prefix and suffix")
    checkEqual(emoji.cursorOffsetBeforeSuffix, 2, "cursor offset counts UTF-16 of suffix")
    checkEqual(SelectionWord.parse("viação😀")?.suffix, "😀", "emoji suffix kept")
    checkEqual(SelectionWord.parse("viação😀")?.cursorOffsetBeforeSuffix, 2, "emoji suffix offset is UTF-16 units")
} else {
    check(false, "parse selection with emoji prefix")
}
if let noSuffix = SelectionWord.parse("viação") {
    checkEqual(noSuffix.suffix, "", "selection without suffix")
    checkEqual(noSuffix.cursorOffsetBeforeSuffix, 0, "no cursor move without suffix")
    checkEqual(noSuffix.replacingToken(with: "c"), "c", "first literal without suffix")
} else {
    check(false, "parse selection without suffix")
}
checkEqual(plain?.suffix ?? "?", "!", "keeps trailing punctuation")

check(SelectionWord.parse("viação viadão") == nil, "two-word selection has no single-word candidates")
check(SelectionWord.parse("  duas palavras! ") == nil, "spaced two-word selection has no candidates")
check(SelectionWord.parse("...!?  ") == nil, "punctuation-only selection has no candidates")

checkEqual(SelectionWord.styled("viadão", like: "viação"), "viadão", "lowercase stays lowercase")
checkEqual(SelectionWord.styled("viadão", like: "Viação"), "Viadão", "capitalized keeps initial capital")
checkEqual(SelectionWord.styled("viadão", like: "VIAÇÃO"), "VIADÃO", "uppercase stays uppercase")
checkEqual(SelectionWord.styled("viação", like: "VIADÃO"), "VIAÇÃO", "uppercase candidate is uppercased")

func checkClose(_ got: CGFloat, _ want: CGFloat, _ message: String, file: String = #file, line: Int = #line) {
    check(abs(got - want) < 0.001, "\(message): got \(got), want \(want)", file: file, line: line)
}

// ---- real bundled-data index (built from decoder/lang/pt by the same script the build uses)

let testsDir = URL(fileURLWithPath: #filePath).standardizedFileURL.deletingLastPathComponent()
let repoRoot = testsDir.deletingLastPathComponent().deletingLastPathComponent()
let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("naimer-index-test-\(UUID().uuidString)")
let indexURL = tempDir.appendingPathComponent("ptbr-index.bin")
var realIndex: WordIndex?
do {
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["python3", repoRoot.appendingPathComponent("ios/scripts/build_word_index.py").path,
                         "--out", indexURL.path]
    try process.run()
    process.waitUntilExit()
    checkEqual(process.terminationStatus, 0, "build_word_index.py succeeds on real data")
    realIndex = WordIndex(path: indexURL.path)
} catch {
    check(false, "could not build real index: \(error)")
}
if let index = realIndex {
    let fromViacao = index.alternatives(for: "viação", limit: 8)
    check(fromViacao.contains("viadão"), "real index offers viadão as an alternative to viação (got \(fromViacao))")
    check(!fromViacao.contains("viação"), "real index excludes the selected spelling itself")
    let fromViadao = index.alternatives(for: "viadão", limit: 8)
    check(fromViadao.contains("viação"), "real index offers viação as an alternative to viadão (got \(fromViadao))")
    check(index.alternatives(for: "VIAÇÃO", limit: 8).contains("viadão"), "real index lookup ignores case")
    check(index.alternatives(for: "viação viadão", limit: 8).isEmpty, "two-word selection offers no candidates")
} else {
    check(false, "WordIndex opens the real index built from decoder/lang/pt")
}
let sharedCorrector = realIndex.map { TypoCorrector(index: $0) }
let alternatives: (String) -> [String] = { sharedCorrector?.alternatives(for: $0, limit: KeyboardSession.offered) ?? [] }

// ---- the ten columns as ten keys

checkEqual(NaimerColumns.columnLetters, [["q", "a", "z"], ["w", "s", "x"], ["e", "d", "c"], ["r", "f", "v"],
                                         ["t", "g", "b"], ["y", "h", "n"], ["u", "j", "m"], ["i", "k"], ["o", "l"], ["p"]],
           "each column's letters, top row down")

for width in [428, 414, 390, 375, 320, 926, 667] as [CGFloat] {
    for (strip, digits) in [(false, false), (true, false), (false, true), (true, true)] {
        let height = KeyboardLayout.preferredHeight(width: width)
        let layout = KeyboardLayout(width: width, height: height, stripShown: strip, digits: digits)
        let name = "\(Int(width))pt\(strip ? " with strip" : "")\(layout.digitsShown ? " with digits" : "")"
        let grid = layout.keysGrid

        // touch areas tile the keyboard from top to bottom: no dead band between the band, columns and bottom row
        checkClose(layout.bandArea.minY, 0, "\(name): the band from the top edge")
        checkClose(layout.bandArea.maxY, layout.keysArea.minY, "\(name): the band's area meets the columns")
        checkClose(layout.keysArea.maxY, layout.bottomArea.minY, "\(name): columns meet the bottom row")
        checkClose(layout.bottomArea.maxY, height, "\(name): bottom row reaches the bottom")
        if !layout.bandShown { checkClose(layout.keysArea.minY, 0, "\(name): columns reach the top edge") }
        checkClose(layout.keysFaceBottom + layout.rowGap, layout.bottomFaceTop, "\(name): one row gap above the bottom row")
        check(grid.faceTop > 0 && grid.faceBottom < grid.size.height, "\(name): column faces inside their area")
        let minimumRow: CGFloat = layout.landscape ? (layout.bandShown ? 25 : 38) : (layout.bandShown ? 34 : 44)
        check(grid.rowHeight >= minimumRow, "\(name): letters keep key-sized rows (\(grid.rowHeight))")
        if layout.bandShown {
            check(layout.bandFace.minY > 0 && layout.bandFace.maxY < layout.bandArea.maxY,
                  "\(name): the band's face inside its area")
            checkClose(layout.keysFaceTop - layout.bandFace.maxY, layout.rowGap,
                       "\(name): one row gap between the band and the keys, as above the bottom row")
        }

        // the options for the word being typed: three slots the whole width of the band, in the digits' place; a finger
        // that went down on one is on it a little past its edges, not on the middle of the next
        if layout.digitsShown {
            checkClose(layout.digitsGrid.slot(2, of: 3).maxX, width, "\(name): the options reach the right edge")
            for option in 0..<3 {
                let slot = layout.digitsGrid.slot(option, of: 3)
                check(slot.width >= 100, "\(name): an option as wide as a word")
                checkEqual(layout.digitsGrid.index(atX: slot.midX, of: 3), option, "\(name): the middle of option \(option)")
                let y = layout.bandFace.midY
                check(layout.isOnSuggestion(option, CGPoint(x: slot.midX, y: y)), "\(name): on option \(option)")
                check(layout.isOnSuggestion(option, CGPoint(x: slot.maxX + 8, y: y - 20)), "\(name): a little past its edge")
                check(!layout.isOnSuggestion(option, CGPoint(x: slot.maxX + slot.width / 2, y: y)), "\(name): off it")
                check(!layout.isOnSuggestion(option, CGPoint(x: slot.midX, y: layout.keysArea.midY)), "\(name): down on the keys")
            }
        }

        // ten equal slots edge to edge; faces one gap apart, half a gap from the screen edges
        var x: CGFloat = 0
        for column in 0..<10 {
            let slot = grid.slot(column)
            checkClose(slot.minX, x, "\(name): slot \(column) starts where the previous one ends")
            checkClose(slot.width, width / 10, "\(name): slot \(column) is a tenth of the width")
            x = slot.maxX
            let rows = KeyboardLayout.rows(ofColumn: column)
            checkEqual(rows, column >= 7 ? 2 : 3, "\(name): I K, O L and P over two rows, the others over three")
            let face = grid.columnFace(slotWidth: slot.width, rows: rows)
            checkClose(face.minX, layout.columnGap / 2, "\(name): face \(column) half a gap into its slot")
            checkClose(face.width, slot.width - layout.columnGap, "\(name): face \(column) width")
            checkClose(face.minY, grid.faceTop, "\(name): face \(column) top")
            if rows == 3 {
                checkClose(face.height, grid.faceHeight, "\(name): face \(column) is one face the whole height")
                checkClose(grid.columnHeight(rows: rows), grid.size.height, "\(name): column \(column) touched to the bottom")
            } else {
                checkClose(face.maxY, grid.upperFaceBottom, "\(name): face \(column) is one face down to the ABC key's gap")
                checkClose(grid.columnHeight(rows: rows), grid.abcJunction,
                           "\(name): column \(column) touched down to halfway into the gap above the ABC key")
                checkClose(grid.abcFace.minY - face.maxY, grid.abcGap, "\(name): one gap between \(column) and ABC")
            }
        }
        checkClose(x, width, "\(name): slots reach the right edge")

        // every point of every column is that column: slot edges, centers, and the junction with the next column
        for column in 0..<10 {
            let slot = grid.slot(column)
            for px in [slot.minX + 0.01, slot.midX, slot.maxX - 0.01] {
                checkEqual(grid.index(atX: px), column, "\(name): x \(px) is column \(column)")
            }
            if column > 0 { checkEqual(grid.index(atX: slot.minX), column, "\(name): a junction goes to the right column") }
        }
        checkEqual(grid.index(atX: -4), 0, "\(name): left of the screen edge: first column")
        checkEqual(grid.index(atX: width + 4), 9, "\(name): right of the screen edge: last column")

        // the ABC key: one key under K, L and P, its face across the three columns down to Z X C's bottom, its touch
        // area exactly the rest of the keys area there (from halfway into the gap above it, out to the right edge and
        // down to the bottom row): every point is a column or the ABC key, never both, never neither
        let abc = grid.abcArea
        let abcFace = grid.abcFace
        checkClose(abc.minX, grid.slot(7).minX, "\(name): ABC starts where I K starts")
        checkClose(abc.maxX, width, "\(name): ABC reaches the right edge")
        checkClose(abc.minY, grid.abcJunction, "\(name): ABC starts halfway into the gap under K, L and P")
        checkClose(abc.maxY, grid.size.height, "\(name): ABC reaches the bottom row")
        checkClose(abcFace.minX, grid.slot(7).minX + layout.columnGap / 2, "\(name): ABC face lines up with I K")
        checkClose(abcFace.maxX, width - layout.columnGap / 2, "\(name): ABC face lines up with P")
        checkClose(abcFace.minY - abc.minY, grid.abcGap / 2, "\(name): ABC touched from halfway into the gap over its face")
        check(abcFace.height >= grid.rowHeight - 0.001, "\(name): ABC no shorter than a row (\(abcFace.height))")
        if !layout.bandShown { checkClose(abcFace.minY, grid.rowTop(2), "\(name): ABC face in the third row's place") }
        checkClose(abcFace.maxY, grid.faceBottom, "\(name): ABC face down to Z X C V B N M's bottom")
        check(abc.contains(CGPoint(x: abcFace.midX, y: abcFace.midY)) && abcFace.minX >= abc.minX && abcFace.maxY <= abc.maxY,
              "\(name): the ABC face inside its touch area")
        if !layout.landscape {
            check(abc.height >= 44, "\(name): ABC touch area at least 44 points tall in portrait (\(abc.height))")
            if !layout.bandShown { check(abcFace.height >= 44, "\(name): its face too, without the band (\(abcFace.height))") }
        }
        let ys: [CGFloat] = [0, grid.faceTop, grid.rowCenterY(0), grid.junction(below: 0), grid.rowCenterY(1),
                             grid.upperFaceBottom, grid.abcJunction - 0.01, grid.abcJunction,
                             grid.rowTop(2), grid.rowCenterY(2), grid.faceBottom, grid.size.height - 0.01]
        for column in 0..<10 {
            let slot = grid.slot(column)
            for px in [slot.minX, slot.minX + 0.01, slot.midX, slot.maxX - 0.01] {
                for py in ys {
                    let point = CGPoint(x: px, y: py)
                    let wantABC = column >= 7 && py >= grid.abcJunction
                    checkEqual(grid.isABC(point), wantABC, "\(name): (\(px), \(py)) is \(wantABC ? "ABC" : "column \(column)")")
                    checkEqual(abc.contains(point), wantABC, "\(name): (\(px), \(py)) in ABC's area or not")
                    if !wantABC {
                        checkEqual(grid.index(atX: px), column, "\(name): (\(px), \(py)) column \(column)")
                        check(py < grid.columnHeight(rows: KeyboardLayout.rows(ofColumn: column)),
                              "\(name): (\(px), \(py)) inside column \(column)'s area")
                    }
                }
            }
        }

        // rows (for the letter typed literally): centers, edges and the junctions halfway through the gaps
        for row in 0..<3 { checkEqual(grid.row(atY: grid.rowCenterY(row)), row, "\(name): center of row \(row)") }
        checkEqual(grid.row(atY: 0), 0, "\(name): the top edge is the top row")
        checkEqual(grid.row(atY: grid.size.height), 2, "\(name): the bottom edge is the bottom row")
        let junction1 = grid.rowTop(1) - grid.splitGap / 2
        let junction2 = grid.rowTop(2) - grid.splitGap / 2
        checkEqual(grid.row(atY: junction1 - 0.01), 0, "\(name): above the first junction")
        checkEqual(grid.row(atY: junction1), 1, "\(name): at the first junction")
        checkEqual(grid.row(atY: junction2 - 0.01), 1, "\(name): above the second junction")
        checkEqual(grid.row(atY: junction2), 2, "\(name): at the second junction")
        check(grid.faceTop < grid.rowCenterY(0) && grid.rowCenterY(0) < grid.rowCenterY(1)
                && grid.rowCenterY(1) < grid.rowCenterY(2) && grid.rowCenterY(2) < grid.faceBottom,
              "\(name): letters stacked in the rows' places inside the face")

        // letters as separate keys: one gap apart, the column's last letter down to the column's bottom (no hole under
        // I, O and P; K, L and P stop above the ABC key)
        for (column, letters) in NaimerColumns.columnLetters.enumerated() {
            let rows = KeyboardLayout.rows(ofColumn: column)
            var previousBottom: CGFloat?
            for row in 0..<letters.count {
                let face = grid.letterFace(row: row, count: letters.count, slotWidth: width / 10, rows: rows)
                if let previousBottom { checkClose(face.minY - previousBottom, grid.splitGap, "\(name): gap above \(letters[row])") }
                previousBottom = face.maxY
            }
            checkClose(previousBottom ?? 0, rows == 3 ? grid.faceBottom : grid.upperFaceBottom, "\(name): \(letters.joined()) reaches its bottom when split")
            checkClose(previousBottom ?? 0, grid.columnFace(slotWidth: width / 10, rows: rows).maxY,
                       "\(name): \(letters.joined()) split ends where it ends whole")
        }

        // the normal keyboard: Q to P across, A to L half a key in, Shift Z to M delete; touch areas tile each row edge
        // to edge, faces one gap apart inside them, every letter the same width, the middle of each face its key
        checkEqual(ExactRows.letters.joined().joined(), "qwertyuiopasdfghjklzxcvbnm", "the 26 letters, QWERTY order")
        let u = width / 10
        for row in 0..<3 {
            let slots = ExactRows.slots(row: row, width: width, gap: layout.columnGap)
            checkEqual(slots.map(\.key), (row == 2 ? [.shift] : []) + ExactRows.letters[row].map { ExactKey.letter($0) }
                                         + (row == 2 ? [.delete] : []), "\(name): row \(row)'s keys")
            checkClose(slots.first?.minX ?? -1, 0, "\(name): row \(row) from the left edge")
            checkClose(slots.last?.maxX ?? -1, width, "\(name): row \(row) to the right edge")
            for (i, slot) in slots.enumerated() {
                if i > 0 { checkClose(slot.minX, slots[i - 1].maxX, "\(name): row \(row) key \(i) touches the one before") }
                check(slot.minX <= slot.faceMinX && slot.faceMaxX <= slot.maxX, "\(name): row \(row) key \(i) face inside its area")
                checkEqual(ExactRows.index(atX: (slot.faceMinX + slot.faceMaxX) / 2, in: slots), i, "\(name): middle of row \(row) key \(i)")
                checkEqual(ExactRows.index(atX: slot.minX, in: slots), i, "\(name): row \(row): a junction goes to the right key")
                if i > 0, case .letter = slot.key, case .letter = slots[i - 1].key {
                    checkClose(slot.faceMinX - slots[i - 1].faceMaxX, layout.columnGap, "\(name): row \(row) one gap between letters")
                } else if i > 0 {
                    check(slot.faceMinX - slots[i - 1].faceMaxX >= layout.columnGap, "\(name): Shift and delete apart from the letters")
                }
                switch slot.key {
                case .letter:
                    checkClose(slot.faceMaxX - slot.faceMinX, u - layout.columnGap, "\(name): every letter the same width")
                case .shift, .delete:
                    check(slot.faceMaxX - slot.faceMinX >= u, "\(name): \(slot.key) wider than a letter")
                    check(slot.maxX - slot.minX >= 1.5 * u - 0.001, "\(name): \(slot.key) touched a key and a half wide")
                }
            }
            checkEqual(ExactRows.index(atX: -3, in: slots), 0, "\(name): row \(row) left of the edge")
            checkEqual(ExactRows.index(atX: width + 3, in: slots), slots.count - 1, "\(name): row \(row) right of the edge")
            if row == 1 { checkClose(slots[0].faceMinX, u / 2 + layout.columnGap / 2, "\(name): A half a key in") }
            if row == 2 { checkClose(slots[1].faceMinX, 1.5 * u + layout.columnGap / 2, "\(name): Z under S's middle") }
        }

        // the special characters: both panels tile each row edge to edge, faces one gap apart, none narrower than a
        // letter; the third row the same on both, its turning key and delete where Shift and delete are on ABC
        for page in SymbolPage.allCases {
            for row in 0..<3 {
                let what = "\(name): \(page) row \(row)"
                let slots = SymbolPlane.slots(row: row, page: page, width: width, gap: layout.columnGap)
                checkEqual(slots.count, row == 2 ? 7 : 10, "\(what): its keys")
                checkClose(slots.first?.minX ?? -1, 0, "\(what) from the left edge")
                checkClose(slots.last?.maxX ?? -1, width, "\(what) to the right edge")
                for (i, slot) in slots.enumerated() {
                    if i > 0 {
                        checkClose(slot.minX, slots[i - 1].maxX, "\(what): key \(i) touches the one before")
                        check(slot.faceMinX - slots[i - 1].faceMaxX >= layout.columnGap - 0.001, "\(what): key \(i) apart")
                    }
                    check(slot.minX <= slot.faceMinX && slot.faceMaxX <= slot.maxX, "\(what): key \(i)'s face in its area")
                    check(slot.faceMaxX - slot.faceMinX >= u - layout.columnGap - 0.001, "\(what): key \(i) as wide as a letter")
                    for x in [slot.minX, (slot.faceMinX + slot.faceMaxX) / 2, slot.maxX - 0.01] {
                        checkEqual(ExactRows.index(atX: x, in: slots), i, "\(what): x \(x) is key \(i)")
                    }
                }
                checkEqual(ExactRows.index(atX: -3, in: slots), 0, "\(what): left of the edge")
                checkEqual(ExactRows.index(atX: width + 3, in: slots), slots.count - 1, "\(what): right of the edge")
                if row == 2 {
                    let letters = ExactRows.slots(row: 2, width: width, gap: layout.columnGap)
                    checkEqual([slots.first?.key, slots.last?.key], [.turn, .delete], "\(what): #+= and delete at the ends")
                    checkEqual([slots[0].maxX, slots[0].faceMaxX, slots[6].minX, slots[6].faceMinX],
                               [letters[0].maxX, letters[0].faceMaxX, letters[8].minX, letters[8].faceMinX],
                               "\(what): in the places of Shift and delete")
                }
            }
        }

        // the bottom rows: ten columns' worth, edge to edge, every point a key. The ten columns': both Shift keys,
        // delete, 123, space, return; the normal keyboard's: 123, "10 colunas", space, return
        for exact in [false, true] {
            for globe in [false, true] {
                let row = BottomRow(globe: globe, exact: exact)
                checkClose(row.weights.reduce(0, +), 10, "bottom row weighs ten columns")
                checkEqual(row.keys.count, row.weights.count, "a weight per key")
                checkEqual(row.keys.contains(.globe), globe, "globe only when the phone has none")
                if exact {
                    checkEqual(row.keys, globe ? [.plane, .globe, .columns, .space, .enter] : [.plane, .columns, .space, .enter],
                               "the normal keyboard's bottom row, as the iPhone's, with 10 colunas")
                } else {
                    check([.shiftLeft, .shiftRight, .delete, .enter, .space, .plane].allSatisfy(row.keys.contains),
                          "both Shift keys, delete, return, space and 123 in the bottom row")
                    check(!row.keys.contains(.columns), "no 10 colunas on the ten columns")
                }
                let slots = row.slots(width: width, height: layout.bottomArea.height)
                if !exact, !globe {
                    checkClose(slots[3].minX, grid.slot(6).minX, "\(name): right Shift under J")
                    checkClose(slots[4].minX, abc.minX, "\(name): delete from the ABC key's left edge")
                    checkClose(slots[2].width, 3.5 * u, "\(name): space three columns and a half wide")
                }
                checkClose(slots.first?.minX ?? -1, 0, "\(name): bottom row starts at the left edge")
                checkClose(slots.last?.maxX ?? -1, width, "\(name): bottom row reaches the right edge")
                for (i, slot) in slots.enumerated() {
                    checkEqual(row.index(atX: slot.midX, width: width), i, "\(name): middle of \(row.keys[i])")
                    check(slot.width - layout.columnGap >= 26, "\(name): \(row.keys[i]) wide enough (\(slot.width))")
                    if row.keys[i] == .columns {
                        check(slot.width - layout.columnGap >= 60, "\(name): 10 colunas readable (\(slot.width))")
                    }
                }
                checkEqual(row.index(atX: width + 2, width: width), slots.count - 1, "\(name): past the right edge")

                // over it, the special characters': ABC, space, return; ABC over all of 123, so a second tap goes back
                let symbols = BottomRow(globe: globe, exact: exact, symbols: true)
                checkClose(symbols.weights.reduce(0, +), 10, "the special characters' bottom row weighs ten columns")
                checkEqual(symbols.keys, globe ? [.plane, .globe, .space, .enter] : [.plane, .space, .enter],
                           "the special characters' bottom row, as the iPhone's")
                let plane = slots[row.keys.firstIndex(of: .plane)!]
                for x in [plane.minX, plane.midX, plane.maxX - 0.01] {
                    checkEqual(symbols.keys[symbols.index(atX: x, width: width)], .plane, "\(name): ABC over 123 (\(x))")
                }
            }
        }
    }
}
checkEqual(KeyboardLayout.preferredHeight(width: 428), 219, "iPhone 13 Pro Max keyboard height")
checkEqual(KeyboardLayout.preferredHeight(width: 375), 216, "narrow iPhone keyboard height: the iPhone's own")
checkEqual(KeyboardLayout.preferredHeight(width: 926), 196, "sideways: a lower keyboard")

// ---- the whole columns' letters and the digit row over them

var homeLetters = ""
for (column, letters) in NaimerColumns.columnLetters.enumerated() {
    let home = KeyboardLayout.homeLetter(count: letters.count)
    homeLetters += letters[home]
    check(letters.count <= KeyboardLayout.rows(ofColumn: column), "\(letters.joined()): a row for each letter apart")
}
checkEqual(homeLetters, "asdfghjklp", "the big letters: A S D F G H J K L, and P with them")
checkEqual(DigitRow.keys.map { key -> String in
    if case let .symbol(text, code, shift) = key, !shift, let code { return "\(text)\(code)" }
    return "?"
}, ["118", "219", "320", "421", "523", "622", "726", "828", "925", "029"],
           "the digit row: 1 to 0, each on its Mac key code, with no Shift of its own")

// ---- the special characters: the two panels, as on the iPhone's PT-BR keyboard

func characters(_ page: SymbolPage) -> [String] { SymbolPlane.rows(page).map { $0.map(\.text).joined(separator: " ") } }
checkEqual(characters(.numbers), ["1 2 3 4 5 6 7 8 9 0", "- / : ; ( ) R$ & @ \""], "123")
checkEqual(characters(.symbols), ["[ ] { } # % ^ * + =", "_ \\ | ~ < > $ € £ •"], "#+=")
checkEqual(SymbolPlane.marks.map(\.text), [".", ",", "?", "!", "'"], "the third row, on both")
/// Every character of the two panels, once.
let allSymbols: [SymbolKey] = SymbolPage.allCases.flatMap { SymbolPlane.rows($0).joined() } + SymbolPlane.marks
checkEqual(allSymbols.count, 45, "45 characters")
checkEqual(Set(allSymbols.map(\.text)).count, allSymbols.count, "each on one key")
checkEqual(Set(allSymbols.map(\.name)).count, allSymbols.count, "each with a name of its own for VoiceOver")
check(!allSymbols.contains { $0.name.isEmpty }, "none without a name")
check(!allSymbols.contains { $0.text.contains(where: \.isLetter) && $0.text != "R$" }, "no letters: ABC has the accents")
do {
    // the PC's key for a character is the one that types it there (US layout), Shift and all; no two share one
    let coded = allSymbols.filter { $0.code != nil }
    checkEqual(coded.map(\.text).joined(), "1234567890-/()@\".,?!'", "the characters the PC has a key for")
    checkEqual(Set(coded.map { "\($0.code!) \($0.shift)" }).count, coded.count, "each its own PC key")
}

for width in [428, 414, 390, 375, 320, 926, 667] as [CGFloat] {
    let height = KeyboardLayout.preferredHeight(width: width)
    let withDigits = KeyboardLayout(width: width, height: height, stripShown: false, digits: true)
    let withStrip = KeyboardLayout(width: width, height: height, stripShown: true, digits: true)
    let stripOnly = KeyboardLayout(width: width, height: height, stripShown: true)
    let bare = KeyboardLayout(width: width, height: height, stripShown: false)
    let name = "\(Int(width))pt"
    check(!withStrip.digitsShown, "\(name): a selected word's strip takes the digits' place")
    checkEqual(withStrip.keysGrid, stripOnly.keysGrid, "\(name): the strip the same with or without digits wanted")
    check(!bare.digitsShown, "\(name): no digits unless the whole columns are up")
    let shallow = KeyboardLayout(width: width, height: 160, stripShown: false, digits: true)
    check(!shallow.digitsShown, "\(name): no room for the digits: they give it to the letters (123 has them)")
    checkEqual(shallow.keysGrid, KeyboardLayout(width: width, height: 160, stripShown: false).keysGrid,
               "\(name): and the columns are as tall as without digits")
    check(withDigits.digitsShown, "\(name): the digits over the whole columns")
    checkEqual(withDigits.keysGrid, withStrip.keysGrid, "\(name): digits or strip, the columns do not move or shrink")
    checkClose(withDigits.keysFaceTop - bare.keysFaceTop, 30 + withDigits.rowGap, "\(name): the digit row takes its keys and a gap")
    checkEqual(withDigits.bandFace, withStrip.bandFace, "\(name): the strip's face exactly the digits' band")
    let digits = withDigits.digitsGrid
    let columns = withDigits.keysGrid
    check(digits.faceHeight >= 30, "\(name): digit keys tall enough (\(digits.faceHeight))")
    check(digits.size.height >= 42, "\(name): digits touched at least 42 points tall (\(digits.size.height))")
    checkClose(digits.size.height, withDigits.bandArea.height, "\(name): digits touched over the whole band")
    for index in 0..<10 {
        let slot = digits.slot(index)
        checkClose(slot.minX, columns.slot(index).minX, "\(name): digit \(index) over its column")
        checkClose(slot.width, columns.slot(index).width, "\(name): digit \(index) as wide as its column")
        check(slot.width - withDigits.columnGap >= 26, "\(name): digit \(index)'s face wide enough")
        for x in [slot.minX + 0.01, slot.midX, slot.maxX - 0.01] {
            checkEqual(digits.index(atX: x), index, "\(name): x \(x) is digit \(index)")
        }
        if index > 0 { checkEqual(digits.index(atX: slot.minX), index, "\(name): a junction goes to the right digit") }
    }
    checkEqual(digits.index(atX: -3), 0, "\(name): left of the edge: 1")
    checkEqual(digits.index(atX: width + 3), 9, "\(name): right of the edge: 0")

    // the whole columns are no tall tiles: about the first version's 106-point faces, the same with digits or strip
    for layout in [withDigits, withStrip] {
        let whole = layout.keysGrid.columnFace(slotWidth: width / 10)
        check((96...112).contains(whole.height), "\(name): columns 96 to 112 points tall (\(whole.height))")
        checkClose(whole.minY + layout.keysArea.minY, layout.bandFace.maxY + layout.rowGap, "\(name): right under the band")
    }

    // the letters of a whole column, as drawn (San Francisco's lines are 1.193 times its point size): one compact group
    // in the middle of the face, the main letter big, the others small right over and under it, at every width with
    // digits, strip or neither
    checkClose(KeyboardLayout.homeFontSize, 24, "main letters 24 points")
    checkClose(KeyboardLayout.minorFontSize, 13, "the others 13")
    let homeLine = KeyboardLayout.homeFontSize * 1.193
    let minorLine = KeyboardLayout.minorFontSize * 1.193
    for layout in [withDigits, withStrip, bare] {
        let grid = layout.keysGrid
        var upperLines: Set<CGFloat> = []
        for (column, letters) in NaimerColumns.columnLetters.enumerated() {
            let what = "\(name)\(layout.bandShown ? " under the band" : ""): \(letters.joined())"
            let face = grid.columnFace(slotWidth: width / 10, rows: KeyboardLayout.rows(ofColumn: column))
            let centers = KeyboardLayout.letterCenters(count: letters.count, minorLine: minorLine, homeLine: homeLine,
                                                       middle: face.midY)
            checkEqual(centers.count, letters.count, "\(what): a place for each letter")
            let home = KeyboardLayout.homeLetter(count: letters.count)
            for index in letters.indices.dropFirst() {
                check(abs(centers[index] - centers[index - 1] - 22.07) < 0.01,
                      "\(what): \(letters[index]) one line under \(letters[index - 1]) (\(centers[index] - centers[index - 1]))")
            }
            let top = centers[0] - (home == 0 ? homeLine : minorLine) / 2
            let bottom = centers[letters.count - 1] + (home == letters.count - 1 ? homeLine : minorLine) / 2
            if letters.count > 1 {
                checkClose(top - face.minY, face.maxY - bottom, "\(what): the group in the middle of the face")
            }
            check(top - face.minY >= 7 && face.maxY - bottom >= 7, "\(what): clear of the face's edges (\(top), \(bottom))")
            if letters.count == 3 {
                checkClose(centers[home], face.midY, "\(what): the main letter in the very middle")
            } else {
                upperLines.insert(centers[home])
            }
        }
        checkEqual(upperLines.count, 1, "\(name): K, L and P on one line")
    }
}

// ---- one press per touch

var tracker = PressTracker()
checkEqual(tracker.begin("one"), [.press], "a touch presses")
checkEqual(tracker.begin("two"), [.release, .press], "a second finger on the same key ends the first press first")
checkEqual(tracker.end("one"), [], "the first finger lifting later changes nothing")
checkEqual(tracker.end("two"), [.release], "the owner lifting releases")
checkEqual(tracker.end("two"), [], "released once")
checkEqual(tracker.cancel(), [], "nothing to cancel")
_ = tracker.begin("three")
checkEqual(tracker.cancel(), [.cancel], "a key going away ends its press without a lift")
_ = tracker.begin("four")
check(tracker.owns("four") && !tracker.owns("five"), "the touch pressing the key owns it")
checkEqual(tracker.cancel("five"), [], "the system taking another touch changes nothing")
checkEqual(tracker.cancel("four"), [.cancel], "taking the one pressing cancels the press")
checkEqual(tracker.end("four"), [], "and its lift later changes nothing")
_ = tracker.begin("six")
checkEqual(tracker.finish(), [.release], "another key taking over ends the press as a lift")
checkEqual(tracker.end("six"), [], "and the finger lifting later changes nothing")
checkEqual(tracker.finish(), [], "nothing to finish")
checkEqual(Set(ExactRows.accents.keys), ["a", "e", "i", "o", "u", "c", "n"], "letters with accents held")
checkEqual(ExactRows.accents["c"], ["c", "ç"], "c held gives ç")
checkEqual(ExactRows.accents["a"]?.contains("ã"), true, "a held gives ã")
check(ExactRows.accents.allSatisfy { $0.value.first == $0.key }, "each offers the letter itself first")

// ---- the link: greeting, keys, split lines, stalls, drops

do {
    let scheduler = ManualScheduler()
    let pc = FakePC()
    let link = Link(scheduler: scheduler, makeTransport: pc.makeTransport)
    var states: [Link.State] = []
    var messages: [[String: Any]] = []
    link.onState = { states.append($0) }
    link.onMessage = { messages.append($0) }
    link.start()
    checkEqual(states, [.failed("sem o endereço do PC (abra o app Naimer)")], "no PC address: nothing dialled")
    checkEqual(pc.connections.count, 0, "no PC address: no connection")
    link.host = "pc"
    link.stop()
    link.start()
    checkEqual(states.last, .connecting, "dialling")
    pc.current?.open()
    checkEqual(pc.current?.sent("hello").count, 1, "hello once connected")
    pc.current?.receive(["ready": true])
    check(!link.isReady, "the PC's greeting alone does not say its ten keys are on")
    pc.current?.receive(["ready": true, "keys": 10])
    check(link.isReady, "the answer to hello does")
    pc.current?.receive(["ready": false, "keys": 26])
    check(!link.isReady && link.pcKeys26, "the PC on 26 keys: not for the phone")
    pc.current?.receive(["ready": true, "keys": 10])
    messages.removeAll()
    pc.current?.receiveRaw("{\"po")
    pc.current?.receiveRaw("st\":[1,\"a\"]}\n{\"pong\":0}\n{\"id\"")
    checkEqual(messages.count, 2, "whole lines only")
    pc.current?.receiveRaw(":5,\"way\":\"pass\"}\nnot json\n")
    checkEqual(messages.compactMap { $0.keys.sorted().first }, ["post", "pong", "id"], "lines split anywhere, in order")

    link.probe()
    check(link.stalled && !link.isReady, "an unanswered key: stalled")
    checkEqual(states.last, .stalled, "stalled is told")
    pc.current?.receive(["pong": 0])
    check(!link.stalled && link.isReady, "heard again: ready again")
    checkEqual(states.last, .ready(true), "ready is told again")

    let generation = link.generation
    link.probe()
    scheduler.advance(Link.probeWait + 0.01)
    check(!link.connected, "stalled and silent: dropped")
    checkEqual(states.last, .failed("o PC parou de responder"), "the drop is told")
    scheduler.advance(Link.retryAfter)
    checkEqual(pc.connections.count, 2, "dialled again")
    pc.connect()
    check(link.isReady && link.generation == generation + 1, "a new connection, a new generation")

    scheduler.advance(Link.pingEvery + 0.01)
    check((pc.current?.sent("ping").count ?? 0) >= 1, "pings while connected")
    scheduler.advance(Link.silenceLimit + Link.pingEvery)
    check(!link.connected, "a PC silent for long is dropped")
    let gone = pc.connections[1]
    gone.receive(["ready": true, "keys": 10])
    check(!link.connected, "a closed connection's late lines change nothing")

    scheduler.advance(Link.retryAfter)
    pc.connect()
    check(link.isReady, "connected a third time")
    pc.current?.drop()
    check(!link.connected && !link.isReady, "a dropped connection")
    link.stop()
    scheduler.advance(30)
    checkEqual(pc.connections.count, 3, "stopped: no more dialling")
}

// ---- the typing session against a fake PC and a fake field

final class Rig {
    let scheduler = ManualScheduler()
    let pc = FakePC()
    let host = FakeTextHost()
    let link: Link
    let session: KeyboardSession
    let corrector: TypoCorrector?
    var toasts: [String] = []

    init(text: String = "", online: Bool = true, fullAccess: Bool = true, local: LocalEngine? = nil,
         mode: KeyboardMode = .auto, profile: LocalProfile = LocalProfile(), corrects: Bool = true,
         corrector: TypoCorrector? = sharedCorrector) {
        link = Link(scheduler: scheduler, makeTransport: pc.makeTransport)
        link.host = "pc"
        self.corrector = corrects ? corrector : nil
        session = KeyboardSession(host: host, link: link, scheduler: scheduler, local: local, profile: profile,
                                  corrector: self.corrector,
                                  alternatives: { corrector?.alternatives(for: $0, limit: KeyboardSession.offered) ?? [] })
        host.set(text)
        session.fullAccess = fullAccess
        session.mode = mode
        session.onToast = { [unowned self] text, _ in self.toasts.append(text) }
        session.appear()
        if online { pc.connect() }
    }

    var sent: [[String: Any]] { pc.current?.sent ?? [] }
    var kinds: [String] { sent.compactMap { $0["t"] as? String } }
    func sent(_ t: String) -> [[String: Any]] { pc.current?.sent(t) ?? [] }
    var lastKey: [String: Any] { pc.keys.last ?? [:] }

    func tap(_ key: TypedKey) {
        session.press(key)
        session.release(key)
    }

    func type(_ letters: [(String, Int)]) {
        for (letter, column) in letters { tap(.letter(letter, column: column)) }
    }

    /// Touches the keys of lower-case QWERTY letters and spaces.
    func typeLetters(_ text: String) {
        for character in text {
            if character == " " {
                tap(.space)
            } else {
                tap(.letter(String(character), column: NaimerColumns.column(for: character)!))
            }
        }
    }

    func select(_ part: String) {
        check(host.select(part), "select \(part)")
        session.hostChanged()
    }
}

do {
    let rig = Rig()
    check(!rig.session.typesLiterally, "online: ten whole columns")
    checkEqual(rig.kinds, ["hello", "break", "above"], "connected: hello, then the PC's line starts from the field")
    rig.type([("q", 0), ("a", 0), ("z", 0)])
    checkEqual(rig.pc.keys.map { JSONValue.int($0["code"]) ?? -1 }, [0, 0, 0], "Q, A and Z are one PC key")
    checkEqual(rig.sent("up").count, 3, "each key goes up")
    checkEqual(rig.host.text, "", "nothing typed before the PC answers")
    let keys = rig.pc.keys
    rig.pc.answer(keys[0], way: "edit", text: "a")
    rig.pc.answer(keys[1], way: "edit", d: 1, text: "as")
    rig.pc.answer(keys[2], way: "pass")
    checkEqual(rig.host.text, "asa", "edits retype the run; pass types the PC key's own character")
    checkEqual(rig.session.pendingCount, 0, "all answered")

    rig.tap(.letter("w", column: 1))
    rig.pc.answer(rig.lastKey, way: "edit", d: 4, text: "x")
    checkEqual(rig.host.text, "asa", "an edit reaching before the PC's run is refused")
    checkEqual(Array(rig.kinds.suffix(2)), ["break", "above"], "and the PC reads the field again")

    rig.pc.current?.receive(["id": -7, "way": "edit", "d": 0, "text": "zzz"])
    rig.pc.answer(keys[0], way: "edit", text: "again")
    checkEqual(rig.host.text, "asa", "answers to no key, or answered already, change nothing")
}

do {
    let rig = Rig()
    rig.type([("v", 3), ("i", 7)])
    rig.scheduler.advance(KeyboardSession.answerWait + 0.01)
    checkEqual(rig.host.text, "vi", "keys the PC leaves unanswered are typed as touched")
    check(rig.link.stalled && rig.session.typesLiterally, "the PC counts as stalled: letters type themselves")
    let sentKeys = rig.pc.keys.count
    rig.tap(.letter("a", column: 0))
    checkEqual(rig.host.text, "via", "while stalled a key types at once")
    checkEqual(rig.pc.keys.count, sentKeys, "and does not wait for the PC")
    rig.pc.answer(rig.pc.keys[0], way: "edit", text: "XX")
    checkEqual(rig.host.text, "via", "the late answer is not applied")
    check(!rig.session.typesLiterally, "the PC heard again: online")
    checkEqual(rig.sent("above").last?["before"] as? String, "via", "and it starts from what is typed")
}

do {
    let rig = Rig(text: "olá")
    rig.tap(.letter("q", column: 0))
    rig.scheduler.advance(0.2)
    rig.host.set("olá mundo")
    rig.session.hostChanged()
    checkEqual(rig.session.pendingCount, 0, "the field changed under the keyboard: pending answers dropped")
    rig.pc.answer(rig.lastKey, way: "edit", text: "a")
    checkEqual(rig.host.text, "olá mundo", "an answer from before the change is not applied")
    checkEqual(rig.sent("above").last?["before"] as? String, "olá mundo", "the PC reads the field again")
}

do {
    let rig = Rig(text: "a viação, ok")
    rig.select("viação")
    guard case let .alternatives(word, candidates) = rig.session.strip else {
        fatalError("selecting a word shows its alternatives (got \(rig.session.strip))")
    }
    checkEqual(word.token, "viação", "the selected word")
    check(candidates.contains("viadão"), "viadão is offered for viação (got \(candidates))")
    checkEqual(rig.sent("break").last?["why"] as? String, "mouse", "selecting ends the PC's line")
    check(!rig.session.typesLiterally, "alternatives keep the ten columns")
    rig.session.pick("viadão")
    checkEqual(rig.host.text, "a viadão, ok", "picking replaces just the selected word")
    checkEqual(rig.session.strip, .none, "the strip goes away")
    checkEqual(rig.sent("above").last?["before"] as? String, "a viadão", "the PC starts after the correction")
    rig.scheduler.advance(0.2)
    rig.pc.current?.receive(["post": [6, "viação"]])
    rig.pc.current?.receive(["post": [0, "!"]])
    checkEqual(rig.host.text, "a viadão, ok", "a late change from the PC never undoes the correction")

    rig.host.placeCursor(12)
    rig.session.hostChanged()
    rig.tap(.space)
    rig.pc.answer(rig.lastKey, way: "pass")
    checkEqual(rig.host.text, "a viadão, ok ", "typing goes on")
    rig.pc.current?.receive(["post": [1, "!"]])
    checkEqual(rig.host.text, "a viadão, ok!", "the PC's changes within its new run apply")

    rig.select("viadão, ok")
    checkEqual(rig.session.strip, .none, "two words selected: no alternatives")
}

// ---- the normal keyboard (ABC, Redigitar): every key types itself, nothing goes to the PC or the decoder, until
// "10 colunas"

extension Rig {
    /// Types `text` on the normal keyboard: each character its own key (an accent as held on its letter), spaces on
    /// the space bar, newlines on return.
    func typeExact(_ text: String) {
        for character in text {
            switch character {
            case " ": tap(.space)
            case "\n": tap(.enter)
            default: tap(.exact(String(character)))
            }
        }
    }
}

// Redigitar: the normal keyboard comes up with the word still selected and nothing deleted; the first letter replaces
// only the word (the comma selected with it stays, the cursor before it); 10 colunas: the PC reads the field again and
// takes the first key
do {
    let profile = LocalProfile()
    let rig = Rig(text: "a viação, ok", profile: profile)
    rig.select("viação,")
    rig.session.retype()
    check(rig.session.typesExactly, "Redigitar: the normal keyboard comes up")
    check(rig.session.typesLiterally, "its letters type themselves")
    checkEqual(rig.host.text, "a viação, ok", "nothing is deleted before a letter")
    checkEqual(rig.host.selected, "viação,", "the word stays selected")
    guard case let .exact(word, candidates) = rig.session.strip else {
        fatalError("Redigitar keeps the selected word's alternatives (got \(rig.session.strip))")
    }
    checkEqual(word.token, "viação", "the selected word")
    check(candidates.contains("viadão"), "and its alternatives (got \(candidates))")
    checkEqual(rig.sent("break").last?["why"] as? String, "key", "the PC's line ends")
    let keysBefore = rig.pc.keys.count
    rig.typeExact("viad")
    checkEqual(rig.host.text, "a viad, ok", "the first letter replaced only the word, the comma kept")
    checkEqual(rig.session.strip, .none, "the selection gone, the strip goes")
    rig.typeExact("ão")
    checkEqual(rig.host.text, "a viadão, ok", "the letters exactly as typed, ã held on a")
    checkEqual(rig.host.cursor, 8, "the cursor stays before the comma")
    checkEqual(rig.pc.keys.count, keysBefore, "nothing goes to the PC")
    rig.pc.current?.receive(["post": [6, "viação"]])
    checkEqual(rig.host.text, "a viadão, ok", "a late change from the PC changes nothing")
    rig.session.leaveExact()
    check(!rig.session.typesExactly && !rig.session.typesLiterally, "10 colunas: the ten columns, online")
    checkEqual(profile.phrases, ["viadão"], "the word typed over the selection is kept for the decoder")
    checkEqual(Array(rig.kinds.suffix(2)), ["break", "above"], "the PC reads the field again")
    checkEqual(rig.sent("above").last?["before"] as? String, "a viadão", "from the cursor")
    checkEqual(rig.sent("above").last?["after"] as? String, ", ok", "with what is after it")
    rig.pc.current?.receive(["post": [6, "viação"]])
    checkEqual(rig.host.text, "a viadão, ok", "a change from the PC before a key of its new line is not taken")
    rig.tap(.letter("q", column: 0))
    checkEqual(JSONValue.int(rig.lastKey["code"]), 0, "the first touch on the columns is the PC's key")
    rig.pc.answer(rig.lastKey, way: "edit", text: "s")
    checkEqual(rig.host.text, "a viadãos, ok", "and its answer applies")

    // 10 colunas before a letter: the word still selected, its alternatives back, nothing changed
    rig.select("viadãos")
    rig.session.retype()
    rig.session.leaveExact()
    guard case .alternatives = rig.session.strip else { fatalError("10 colunas brings the alternatives back") }
    checkEqual(rig.host.text, "a viadãos, ok", "nothing changed")
    checkEqual(rig.host.selected, "viadãos", "still selected")
    // on the normal keyboard any other key over the selection replaces it whole, as on any keyboard
    rig.session.retype()
    rig.tap(.symbol("-", code: 27, shift: false))
    checkEqual(rig.host.text, "a -, ok", "a mark replaces the selection")
    checkEqual(rig.pc.keys.count, 1, "still nothing to the PC")
}

// ABC with no selection, in the middle of a line: keys typed at the cursor, Shift, spaces, return, the 123 plane and
// a held delete, all at once and never to the PC; the PC's late changes are not taken; 10 colunas starts the PC there
do {
    let rig = Rig(text: "bom dia")
    rig.host.placeCursor(3)
    rig.scheduler.advance(0.2)
    rig.session.hostChanged()
    checkEqual(rig.sent("above").last?["before"] as? String, "bom", "the PC's line starts at the cursor")
    rig.session.enterExact()
    check(rig.session.typesExactly, "ABC: the normal keyboard")
    checkEqual(rig.session.strip, .none, "no strip without a selection")
    checkEqual(rig.sent.last?["t"] as? String, "break", "the PC's line ends")
    checkEqual(rig.sent.last?["why"] as? String, "key", "as for a key it has no name for")
    rig.typeExact(" ")
    rig.session.shiftDown(PCKey.leftShift)
    rig.session.shiftUp(PCKey.leftShift)
    check(rig.session.shiftLit, "Shift tapped: the next letter is a capital")
    rig.typeExact("ana")
    check(!rig.session.shiftLit, "used once")
    rig.tap(.symbol(",", code: 43, shift: false))
    rig.typeExact(" ")
    rig.tap(.letter("é", column: 2))
    rig.typeExact(" ")
    rig.session.shiftDown(PCKey.leftShift)
    rig.typeExact("ok")
    rig.session.shiftUp(PCKey.leftShift)
    rig.typeExact("\n")
    checkEqual(rig.host.text, "bom Ana, é OK\n dia", "every key typed at the cursor, exactly")
    check(rig.session.typesExactly, "spaces and return keep the normal keyboard")
    rig.session.press(.delete)
    rig.scheduler.advance(KeyboardSession.repeatDelay + 2 * KeyboardSession.repeatEvery + 0.001)
    rig.session.release(.delete)
    rig.scheduler.advance(1)
    checkEqual(rig.host.text, "bom Ana, é dia", "a held delete repeats, and stops when lifted")
    checkEqual(rig.pc.keys.count, 0, "no key went to the PC")
    check(rig.sent("shift").isEmpty, "not even Shift")
    rig.pc.current?.receive(["post": [3, "xyz"]])
    checkEqual(rig.host.text, "bom Ana, é dia", "the PC's late change is not taken")
    rig.session.leaveExact()
    checkEqual(rig.sent("above").last?["before"] as? String, "bom Ana, é", "10 colunas: the PC starts at the cursor")
    checkEqual(rig.sent("above").last?["after"] as? String, " dia", "with the rest of the line after it")
    rig.type([("w", 1), ("d", 2)])
    rig.pc.answer(rig.pc.keys[0], way: "edit", text: " s")
    rig.pc.answer(rig.pc.keys[1], way: "edit", d: 1, text: "se")
    checkEqual(rig.host.text, "bom Ana, é se dia", "the PC types for the columns again")
}

// ABC while the PC has not answered the columns' last keys: its answers still apply, and the keys typed on the normal
// keyboard meanwhile come after them, in order; once they are typed nothing the PC says reaches the field
do {
    let rig = Rig()
    rig.type([("q", 0), ("w", 1)])
    let keys = rig.pc.keys
    rig.session.enterExact()
    check(rig.session.typesExactly, "the normal keyboard comes up at once")
    rig.typeExact("x")
    checkEqual(rig.host.text, "", "its key waits for the columns' keys before it")
    checkEqual(rig.session.exactWaiting, 1, "one key waiting")
    rig.pc.answer(keys[0], way: "edit", text: "a")
    checkEqual(rig.host.text, "a", "the PC's answer to a key from before applies")
    rig.typeExact("y")
    rig.pc.answer(keys[1], way: "edit", d: 1, text: "as")
    checkEqual(rig.host.text, "asxy", "then the normal keyboard's keys, in order")
    checkEqual(rig.session.exactWaiting, 0, "none waiting")
    checkEqual(rig.sent("break").last?["why"] as? String, "key", "and the PC's line ends there")
    rig.pc.current?.receive(["post": [2, "XY"]])
    rig.pc.answer(keys[1], way: "edit", d: 2, text: "zz")
    checkEqual(rig.host.text, "asxy", "nothing the PC says later is taken")
    rig.typeExact("z")
    checkEqual(rig.host.text, "asxyz", "the next key types at once")
}

// the PC silent: after the wait its keys are typed as touched, then the normal keyboard's
do {
    let rig = Rig()
    rig.type([("v", 3), ("i", 7)])
    rig.session.enterExact()
    rig.typeExact(" ok")
    checkEqual(rig.host.text, "", "waiting for the PC")
    rig.scheduler.advance(KeyboardSession.answerWait + 0.01)
    checkEqual(rig.host.text, "vi ok", "the PC silent: its keys as touched, then the normal keyboard's")
    rig.pc.answer(rig.pc.keys[0], way: "edit", text: "XX")
    checkEqual(rig.host.text, "vi ok", "the late answer is not applied")
    check(rig.session.typesExactly, "the PC heard again: the normal keyboard stays up")
}

// 10 colunas while keys wait: none is lost, in order
do {
    let rig = Rig()
    rig.type([("q", 0)])
    rig.session.enterExact()
    rig.typeExact("x")
    rig.session.leaveExact()
    checkEqual(rig.host.text, "qx", "the column's key as touched, then the normal keyboard's")
    check(!rig.session.typesExactly, "the ten columns")
    checkEqual(rig.sent("above").last?["before"] as? String, "qx", "the PC reads the field after them")
    rig.pc.answer(rig.pc.keys[0], way: "edit", text: "a")
    checkEqual(rig.host.text, "qx", "the late answer is not applied")
}

// the PC drops and comes back while the normal keyboard is up: no word about it, no line for it, no key to it; in a
// new field the normal keyboard is still up and types its first key there, until 10 colunas
do {
    let rig = Rig(text: "oi")
    rig.session.enterExact()
    rig.pc.current?.drop()
    check(!rig.toasts.contains { $0.hasPrefix("Sem PC") }, "the normal keyboard: no word about who reads the columns")
    rig.typeExact(" tudo")
    checkEqual(rig.host.text, "oi tudo", "typed while the PC is gone")
    rig.scheduler.advance(Link.retryAfter)
    rig.pc.connect()
    check(rig.session.typesExactly, "the PC back: the normal keyboard stays up")
    checkEqual(rig.kinds, ["hello", "break"], "the PC is told the line is over, and gets no line")
    rig.typeExact(" bem")
    checkEqual(rig.host.text, "oi tudo bem", "typed at once")
    checkEqual(rig.pc.keys.count, 0, "no key to the PC")

    rig.session.disappear()
    rig.host.set("novo")
    rig.host.document = UUID()
    rig.session.appear()
    check(rig.session.typesExactly, "a new field: still the normal keyboard, until 10 colunas")
    rig.typeExact("s")
    checkEqual(rig.host.text, "novos", "its first key types there")
    rig.pc.connect()
    checkEqual(rig.kinds, ["hello", "break"], "the PC gets no line in the new field either")
    rig.session.leaveExact()
    checkEqual(rig.sent("above").last?["before"] as? String, "novos", "10 colunas: the PC reads the new field")
    rig.tap(.letter("z", column: 0))
    rig.pc.answer(rig.lastKey, way: "edit", text: "a")
    checkEqual(rig.host.text, "novosa", "the first key there is the PC's")
}

// a word selected on the normal keyboard: its alternatives, a pick that keeps the normal keyboard; a selection of
// two words replaced whole by a letter; delete on a selection deletes only it; ABC on a selected word is Redigitar
do {
    let rig = Rig(text: "a viação, ok")
    rig.session.enterExact()
    rig.select("viação")
    guard case let .exact(_, candidates) = rig.session.strip else { fatalError("a word selected on the normal keyboard") }
    check(candidates.contains("viadão"), "its alternatives (got \(candidates))")
    rig.session.pick("viadão")
    checkEqual(rig.host.text, "a viadão, ok", "the alternative replaces the word")
    check(rig.session.typesExactly, "and the normal keyboard stays up")
    rig.select("viadão, ok")
    checkEqual(rig.session.strip, .none, "two words: no alternatives")
    rig.typeExact("x")
    checkEqual(rig.host.text, "a x", "a letter replaces a selection of two words whole")
    rig.typeExact(" yz")
    rig.select("x")
    rig.session.press(.delete)
    rig.scheduler.advance(1)
    rig.session.release(.delete)
    checkEqual(rig.host.text, "a  yz", "delete on a selection deletes only it, without repeating")

    let other = Rig(text: "uma casa")
    other.select("casa")
    other.session.enterExact()
    checkEqual(other.host.selected, "casa", "ABC on a selected word: nothing deleted")
    guard case .exact = other.session.strip else { fatalError("ABC on a selected word keeps its alternatives") }
    other.typeExact("coisa")
    checkEqual(other.host.text, "uma coisa", "the letters replace the word")
}

// no PC, no Full Access: the normal keyboard and back to the letters that type themselves
do {
    let rig = Rig(online: false, fullAccess: false)
    check(rig.session.typesLiterally && !rig.session.typesExactly, "the ten columns, letters typing themselves")
    rig.session.enterExact()
    rig.typeExact("ok")
    checkEqual(rig.host.text, "ok", "the normal keyboard types")
    rig.session.leaveExact()
    check(rig.session.typesLiterally && !rig.session.typesExactly, "10 colunas: the ten columns again")
    rig.tap(.letter("p", column: 9))
    checkEqual(rig.host.text, "okp", "typing on")
    checkEqual(rig.pc.connections.count, 0, "never the PC")
}

do {
    let rig = Rig(text: "uma casa")
    rig.select("casa")
    rig.tap(.letter("q", column: 0))
    checkEqual(rig.host.text, "uma ", "typing over a selection removes it first")
    checkEqual(JSONValue.int(rig.lastKey["code"]), 0, "then the key goes to the PC")
    rig.pc.answer(rig.lastKey, way: "edit", text: "a")
    checkEqual(rig.host.text, "uma a", "and its answer applies")
    rig.select("uma")
    let keysBefore = rig.pc.keys.count
    rig.session.press(.delete)
    rig.scheduler.advance(1)
    rig.session.release(.delete)
    checkEqual(rig.host.text, " a", "delete on a selection deletes the selection only")
    checkEqual(rig.pc.keys.count, keysBefore, "and does not repeat into the text")
}

do {
    let rig = Rig(text: "abc")
    rig.session.press(.delete)
    rig.scheduler.advance(KeyboardSession.repeatDelay + 2 * KeyboardSession.repeatEvery + 0.001)
    let deletes = rig.pc.keys.filter { JSONValue.int($0["code"]) == 51 }
    checkEqual(deletes.map { JSONValue.bool($0["rep"]) ?? false }, [false, true, true, true], "held delete repeats")
    rig.session.release(.delete)
    for key in deletes { rig.pc.answer(key, way: "pass") }
    checkEqual(rig.host.text, "", "each repeat deletes")
    checkEqual(rig.sent("up").filter { JSONValue.int($0["code"]) == 51 }.count, 1, "one release")
    rig.scheduler.advance(1)
    checkEqual(rig.pc.keys.count, deletes.count, "released: no more repeats")
}

do {
    let rig = Rig()
    rig.session.press(.letter("q", column: 0))
    rig.session.press(.letter("w", column: 1))
    rig.session.release(.letter("q", column: 0))
    rig.session.release(.letter("w", column: 1))
    let events = rig.sent.compactMap { m -> String? in
        guard let t = m["t"] as? String, t == "key" || t == "up" else { return nil }
        return "\(t)\(JSONValue.int(m["code"]) ?? -1)"
    }
    checkEqual(events, ["key0", "key1", "up0", "up1"], "overlapping presses on two columns keep their order")
}

do {
    let rig = Rig()
    rig.session.press(.letter("p", column: 9))
    let dropped = rig.pc.current!
    dropped.drop()
    checkEqual(rig.host.text, "p", "a key in flight when the PC drops is typed as touched")
    check(rig.session.typesLiterally, "offline: separate letters")
    rig.session.release(.letter("p", column: 9))
    checkEqual(dropped.sent("up").count, 0, "no release told to a connection that is gone")
    rig.tap(.letter("l", column: 8))
    checkEqual(rig.host.text, "pl", "offline every key types its letter")
    rig.scheduler.advance(Link.retryAfter)
    rig.pc.connect()
    check(!rig.session.typesLiterally, "dialled again: online")
    checkEqual(rig.sent("above").last?["before"] as? String, "pl", "the PC starts from the field")
    checkEqual(rig.toasts.filter { $0 == "PC conectado" }.count, 2, "connected is said again after a drop")
}

do {
    let rig = Rig()
    rig.pc.current?.receive(["ready": false, "keys": 26])
    check(rig.session.typesLiterally, "the PC on 26 keys: letters type themselves")
    check(rig.toasts.contains { $0.contains("26 teclas") }, "and the person is told how to switch back")
    rig.tap(.letter("z", column: 0))
    checkEqual(rig.host.text, "z", "typed here")
    checkEqual(rig.pc.keys.count, 0, "not sent")
    rig.pc.current?.receive(["ready": true, "keys": 10])
    check(!rig.session.typesLiterally, "ten keys again: online")
}

do {
    let rig = Rig(online: false)
    rig.pc.current?.open()
    rig.pc.current?.receive(["ready": true])
    check(rig.session.typesLiterally, "the greeting alone keeps the letters literal")
    rig.tap(.letter("q", column: 0))
    checkEqual(rig.host.text, "q", "typed here")
    checkEqual(rig.pc.keys.count, 0, "no key sent before the PC answered hello")
}

do {
    let rig = Rig()
    rig.session.shiftDown(PCKey.leftShift)
    rig.session.shiftUp(PCKey.leftShift)
    check(rig.session.shiftLit, "a lone Shift tap: the next letter is a capital")
    rig.tap(.letter("q", column: 0))
    checkEqual(JSONValue.int(rig.lastKey["mods"]), 1, "sent with Shift")
    check(!rig.session.shiftLit, "used once")
    rig.pc.answer(rig.lastKey, way: "pass")
    checkEqual(rig.host.text, "A", "the PC key's own character, shifted")
    checkEqual(rig.sent("shift").count, 2, "the PC sees Shift go down and up")
}

do {
    let rig = Rig()
    rig.session.press(.letter("q", column: 0))
    rig.session.shiftDown(PCKey.rightShift)
    let transport = rig.pc.current!
    rig.session.disappear()
    checkEqual(transport.sent("up").count, 1, "hidden with a key down: the PC is told it went up")
    checkEqual(transport.sent("shift").filter { JSONValue.bool($0["down"]) == false }.count, 1, "and Shift too")
    check(transport.cancelled, "the connection is closed")
}

do {
    let rig = Rig()
    rig.tap(.letter("q", column: 0))
    rig.tap(.symbol(":", code: nil, shift: false))
    checkEqual(rig.host.text, "", "':' waits for the key before it")
    rig.pc.answer(rig.lastKey, way: "edit", text: "a")
    checkEqual(rig.host.text, "a:", "then it comes after it")
    checkEqual(rig.sent("above").last?["before"] as? String, "a:", "and the PC starts after it")
}

// letters only online: the columns type letters, a mark goes in only from the 123 plane. The p column's own ; and :
// are p and P; an answer or a later change with a mark nobody typed is not taken: the keys are typed as touched and
// the PC reads the field again
do {
    let rig = Rig()
    rig.tap(.letter("p", column: 9))
    rig.pc.answer(rig.lastKey, way: "pass")
    checkEqual(rig.host.text, "p", "the PC lets the p column's key through: p, not its ;")
    rig.session.shiftDown(PCKey.leftShift)
    rig.session.shiftUp(PCKey.leftShift)
    rig.tap(.letter("p", column: 9))
    rig.pc.answer(rig.lastKey, way: "pass")
    checkEqual(rig.host.text, "pP", "with Shift: P, not :")
    rig.tap(.letter("q", column: 0))
    rig.pc.answer(rig.lastKey, way: "edit", d: 2, text: ";:a")
    checkEqual(rig.host.text, "pPa", "the PC's own ; and : in an edit are p and P")
    let aboves = rig.sent("above").count
    rig.tap(.letter("l", column: 8))
    rig.pc.answer(rig.lastKey, way: "edit", d: 3, text: "pPa.")
    checkEqual(rig.host.text, "pPal", "a mark where none was typed: not taken, the letter touched instead")
    checkEqual(Array(rig.kinds.suffix(2)), ["break", "above"], "and the PC reads the field again")
    checkEqual(rig.sent("above").count, aboves + 1, "once")
    checkEqual(rig.sent("above").last?["before"] as? String, "pPal", "from what is typed")
    rig.tap(.letter("k", column: 7))
    rig.tap(.letter("o", column: 8))
    let waiting = rig.pc.keys.suffix(2)
    rig.pc.answer(waiting.first!, way: "edit", text: ",")
    checkEqual(rig.host.text, "pPalko", "refused with a key still waiting: both typed as touched, in order")
    checkEqual(rig.session.pendingCount, 0, "none left waiting")
    rig.pc.answer(waiting.last!, way: "edit", d: 1, text: "?")
    checkEqual(rig.host.text, "pPalko", "the later answer is not taken either")
    rig.pc.current?.receive(["post": [2, "k."]])
    checkEqual(rig.host.text, "pPalko", "nor a later change before a key of the new line")
}

do {
    let rig = Rig()
    rig.tap(.letter("q", column: 0))
    rig.pc.answer(rig.lastKey, way: "edit", text: "a")
    rig.tap(.symbol(",", code: 43, shift: false))
    checkEqual(JSONValue.int(rig.lastKey["code"]), 43, "a mark of the 123 plane goes to the PC as its key")
    rig.pc.answer(rig.lastKey, way: "edit", d: 1, text: "o,")
    checkEqual(rig.host.text, "o,", "the PC's edit with the mark typed is taken")
    rig.tap(.symbol("?", code: 44, shift: true))
    rig.pc.answer(rig.lastKey, way: "pass")
    rig.tap(.letter("w", column: 1))
    rig.pc.answer(rig.lastKey, way: "edit", text: "s")
    checkEqual(rig.host.text, "o,?s", "pass types the mark itself")
    rig.pc.current?.receive(["post": [4, "a,?w"]])
    checkEqual(rig.host.text, "a,?w", "a later change keeping the marks typed is taken")
    rig.pc.current?.receive(["post": [4, "a.?w"]])
    checkEqual(rig.host.text, "a,?w", "one turning the , into . is not")
    checkEqual(Array(rig.kinds.suffix(2)), ["break", "above"], "the PC reads the field again")
    checkEqual(rig.sent("above").last?["before"] as? String, "a,?w", "as it is")
}

// an accented letter of the 123 plane online: the PC has no key that types it exactly, so it is typed here once the
// keys before it are, ending the PC's line
do {
    let rig = Rig()
    rig.tap(.letter("q", column: 0))
    rig.tap(.letter("é", column: 2))
    checkEqual(rig.pc.keys.count, 1, "é does not go to the PC as its column's key")
    checkEqual(rig.host.text, "", "and waits for the key before it")
    rig.pc.answer(rig.lastKey, way: "edit", text: "a")
    checkEqual(rig.host.text, "aé", "then comes after it, exactly")
    checkEqual(rig.sent("above").last?["before"] as? String, "aé", "and the PC starts after it")
    rig.session.shiftDown(PCKey.leftShift)
    rig.session.shiftUp(PCKey.leftShift)
    rig.tap(.letter("ç", column: 2))
    checkEqual(rig.host.text, "aéÇ", "Shift: its capital")
    checkEqual(rig.pc.keys.count, 1, "still nothing to the PC")
}

do {
    let rig = Rig(text: "oi")
    rig.session.appear()
    check(!rig.session.typesLiterally, "shown again on a live connection: still online")
    checkEqual(Array(rig.kinds.suffix(2)), ["break", "above"], "and the PC starts from the field again")
    checkEqual(rig.pc.connections.count, 1, "without dialling again")
}

do {
    let rig = Rig(online: false, fullAccess: false)
    checkEqual(rig.pc.connections.count, 0, "no Full Access: the PC is not dialled")
    check(rig.toasts.contains { $0.contains("Acesso Total") }, "and the person is told why")
    rig.type([("z", 0), ("k", 7), ("p", 9)])
    checkEqual(rig.host.text, "zkp", "every key types its own letter")
}

do {
    let first = Rig()
    let second = Rig()
    first.tap(.letter("q", column: 0))
    second.tap(.letter("q", column: 0))
    check(JSONValue.int(first.lastKey["id"]) != JSONValue.int(second.lastKey["id"]),
          "ids start at random: an answer meant for another keyboard is not taken for this one's key")
}

// ---- the iPhone's decoder: a fake one on a worker run by hand

checkEqual(String(LocalRun.columnKeys), "asetgynioh", "the decoder's keys, one per column (cols.py KEYS)")
checkEqual(String("Venda sem? 3, é: çá".map { LocalRun.key(for: $0) ?? $0 }), "Teyea sen? 3, e: ea",
           "the keys of touched letters as cols.py writes them, capitals upper case; marks and digits as they are")

func localEngine(_ words: [String] = [], failing: Bool = false) -> (ManualWorker, FakeDecoder, LocalEngine) {
    let worker = ManualWorker()
    let decoder = FakeDecoder(words: words)
    let engine = LocalEngine(worker: worker) {
        if failing { throw CocoaError(.fileReadCorruptFile) }
        return decoder
    }
    return (worker, decoder, engine)
}

do {
    let (worker, decoder, engine) = localEngine(["venda", "sem"])
    let rig = Rig(online: false, fullAccess: false, local: engine)
    checkEqual(rig.pc.connections.count, 0, "local: no Full Access, the PC is not dialled")
    check(rig.session.isLocal, "no PC, the weights bundled: the iPhone reads the columns")
    check(!rig.session.typesLiterally, "local: ten whole columns")
    check(rig.toasts.contains { $0.contains("Acesso Total") && $0.contains("iPhone") }, "and the person is told so")
    checkEqual(engine.state, .idle, "the keyboard showing loads nothing")
    checkEqual(worker.waiting, 0, "not even on the worker")
    rig.typeLetters("f")
    checkEqual(engine.state, .loading, "the first key to decode loads the weights")
    rig.typeLetters("dhcq")
    checkEqual(rig.host.text, "fdhcq", "each key shows the letter touched at once")
    checkEqual(worker.waiting, 2, "the load, then one decode: keys typed meanwhile wait for its answer")
    check(!rig.session.localSettled, "not decoded yet")
    worker.runAll()
    checkEqual(engine.state, .ready, "loaded")
    checkEqual(decoder.calls.map(\.keys), ["t", "teyea"], "keys typed during a decode are coalesced into the next one")
    checkEqual(rig.host.text, "venda", "the decoder's reading replaces the run")
    check(rig.session.localSettled, "settled")
    rig.typeLetters(" wdm")
    checkEqual(rig.host.text, "venda wdm", "typed at once")
    worker.runAll()
    checkEqual(decoder.calls.map(\.keys), ["t", "teyea", "teyea ", "teyea sen"], "one decode per answer, the last with every key")
    checkEqual(rig.host.text, "venda sem", "the whole line read again")
    checkEqual(rig.host.inserts.last, "sem", "only what changed is rewritten")
    check(decoder.calls.allSatisfy { $0.context.isEmpty && $0.personal.isEmpty }, "an empty field: no context, nothing personal")
    rig.tap(.delete)
    checkEqual(rig.host.text, "venda se", "delete takes the last character at once")
    worker.runAll()
    checkEqual(decoder.calls.last?.keys, "teyea se", "and the shorter run is read again")
    for _ in 0..<5 { rig.tap(.delete) }
    checkEqual(rig.host.text, "ven", "each delete takes a character at once")
    worker.runAll()
    checkEqual(decoder.calls.last?.keys, "tey", "the run is read again once, as it is now")
    checkEqual(rig.sent.count, 0, "nothing ever goes to a PC")
}

do {
    var loads = 0
    let worker = ManualWorker()
    let decoder = FakeDecoder(words: ["venda", "sem"])
    let engine = LocalEngine(worker: worker) {
        loads += 1
        return decoder
    }
    let rig = Rig(online: false, fullAccess: false, local: engine)
    rig.typeLetters("fdhcq")
    worker.runAll()
    checkEqual(rig.host.text, "venda", "decoded")
    rig.typeLetters(" ")
    engine.unload()
    checkEqual(engine.state, .idle, "a memory warning lets the weights go")
    worker.runAll()
    checkEqual(decoder.calls.last?.keys, "teyea ", "a decode asked before it still runs")
    checkEqual(loads, 1, "with the weights it had")
    rig.typeLetters("w")
    checkEqual(engine.state, .loading, "the next key loads them again")
    rig.typeLetters("dm")
    worker.runAll()
    checkEqual(loads, 2, "once")
    checkEqual(engine.state, .ready, "ready again")
    checkEqual(rig.host.text, "venda sem", "and the run is decoded as before")
    engine.unload()
    worker.runAll()
    engine.unload()
    checkEqual(worker.waiting, 0, "nothing to let go twice")
    rig.typeLetters(" ")
    rig.typeLetters("q")
    engine.unload()
    worker.runAll()
    checkEqual(loads, 4, "unloaded while loading: that load's answer is dropped, the next decode loads again")
    checkEqual(engine.state, .ready, "and ends ready")
    checkEqual(rig.host.text, "venda sem q", "no key lost")
}

do {
    let (worker, decoder, engine) = localEngine(["venda", "sem"])
    let rig = Rig(text: "olá, tudo bem? ", online: false, fullAccess: false, local: engine)
    rig.typeLetters("wdm")
    rig.tap(.enter)
    checkEqual(rig.host.text, "olá, tudo bem? wdm", "return waits for its run to be decoded")
    rig.typeLetters("fd")
    checkEqual(rig.host.text, "olá, tudo bem? wdm", "keys after a waiting return wait behind it, in order")
    check(!rig.session.localSettled, "waiting")
    worker.runAll()
    checkEqual(rig.host.text, "olá, tudo bem? sem\nre", "the run decoded, then return, then the keys after it")
    checkEqual(decoder.calls.first?.context, "olá, tudo bem? ", "the text before the run is the context")
    checkEqual(decoder.calls.last?.context, "olá, tudo bem? sem\n", "a return ends the run: what is before is context")
    check(rig.session.localSettled, "settled")

    let long = String(repeating: "a", count: 300)
    rig.host.set(long)
    rig.scheduler.advance(0.2)
    rig.session.hostChanged()
    rig.typeLetters("q")
    worker.runAll()
    checkEqual(decoder.calls.last?.context.count, KeyboardSession.contextLimit, "the context is the last 128 characters")
}

do {
    let (worker, _, engine) = localEngine()
    let rig = Rig(online: false, fullAccess: false, local: engine)
    rig.typeLetters("lk")
    rig.tap(.enter)
    rig.typeLetters("p")
    rig.scheduler.advance(KeyboardSession.answerWait + 0.01)
    checkEqual(rig.host.text, "lk\np", "a decoder too slow: return and the keys after it go as they stand")
    rig.typeLetters("l")
    worker.runAll()
    checkEqual(rig.host.text, "lk\npo", "a late answer never reaches into the next run; that one is decoded")
}

do {
    let (worker, decoder, engine) = localEngine(["venda"])
    let rig = Rig(online: false, fullAccess: false, local: engine)
    rig.session.shiftDown(PCKey.leftShift)
    rig.session.shiftUp(PCKey.leftShift)
    rig.typeLetters("fdhcq ")
    rig.tap(.symbol("!", code: 18, shift: true))
    rig.tap(.symbol("7", code: 26, shift: false))
    rig.tap(.letter("é", column: 2))
    rig.tap(.symbol(",", code: 43, shift: false))
    rig.tap(.symbol("?", code: 44, shift: true))
    checkEqual(rig.host.text, "Fdhcq !7é,?", "shown as typed")
    worker.runAll()
    checkEqual(decoder.calls.last?.keys, "Teyea !7é,?",
               "a capital is its column in upper case; the 123 plane's characters go to the decoder as they are")
    checkEqual(rig.host.text, "Venda !7é,?", "the capital kept whatever the decoder says; the 123 plane's characters too")
}

// letters only on the iPhone too: a decoder that reads a column as a mark (or a letter of another column) leaves the
// letter touched there
do {
    final class MarkDecoder: SentenceDecoder {
        func decode(_ keys: String, context: String, personal: [String]) -> String {
            keys == "gneo genH" ? "tud. bxm?" : String(keys.map { _ in Character("#") })
        }
    }
    let worker = ManualWorker()
    let rig = Rig(online: false, fullAccess: false, local: LocalEngine(worker: worker) { MarkDecoder() })
    rig.typeLetters("gjel tem")
    rig.session.shiftDown(PCKey.leftShift)
    rig.session.shiftUp(PCKey.leftShift)
    rig.typeLetters("p")
    worker.runAll()
    checkEqual(rig.host.text, "tudl bemP", "its letters taken; no mark, no other column's letter: the letters touched stay")
}

do {
    let (worker, decoder, engine) = localEngine(["sem"])
    let rig = Rig(online: false, fullAccess: false, local: engine)
    for _ in 0..<30 {
        rig.typeLetters("wdm ")
        worker.runAll()
    }
    checkEqual(rig.host.text, String(repeating: "sem ", count: 30), "a long line, decoded")
    let longest = decoder.calls.map(\.keys.count).max() ?? 0
    check(longest <= LocalRun.window, "a decode reads at most the window's keys (read \(longest))")
    check(decoder.calls.last?.context.hasSuffix("sem sem ") == true, "older words are context")

    rig.typeLetters(String(repeating: "q", count: 140))
    checkEqual(worker.waiting, 1, "one decode at a time")
    worker.runAll()
    check(decoder.calls.last.map { $0.keys.count <= LocalRun.window } == true,
          "a run the decoder fell behind on is cut at twice the window (read \(decoder.calls.last?.keys.count ?? -1))")
    checkEqual(rig.host.text.count, 120 + 140, "no key lost")
}

do {
    let (worker, decoder, engine) = localEngine(["sem"])
    decoder.broken = true
    let rig = Rig(online: false, fullAccess: false, local: engine)
    rig.typeLetters("wdm")
    worker.runAll()
    checkEqual(rig.host.text, "wdm", "an answer of the wrong length changes nothing")
    check(rig.session.localSettled && worker.waiting == 0, "and is not asked again and again")
    checkEqual(decoder.calls.count, 2, "two decodes")
}

do {
    let (worker, _, engine) = localEngine(failing: true)
    let rig = Rig(online: false, fullAccess: false, local: engine)
    check(!rig.session.typesLiterally, "loading: whole columns")
    rig.typeLetters("ab")
    rig.tap(.enter)
    worker.runAll()
    checkEqual(engine.state, .failed, "weights that do not load")
    check(rig.session.typesLiterally, "the keyboard falls back to letters that type themselves")
    check(rig.toasts.contains { $0.contains("não carregou") }, "and says so")
    checkEqual(rig.host.text, "ab\n", "the keys typed meanwhile stay as touched, return after them")
    rig.typeLetters("c")
    checkEqual(rig.host.text, "ab\nc", "then literal")
}

do {
    let (_, _, engine) = localEngine()
    let rig = Rig(online: false, fullAccess: false, local: engine, mode: .pc)
    checkEqual(engine.state, .idle, "Anterior: the weights are not even loaded")
    check(rig.session.typesLiterally, "the keyboard as before: letters type themselves")
    check(rig.toasts.contains("Sem Acesso Total: modo literal, sem PC"), "and says so as before")
    rig.typeLetters("zk")
    checkEqual(rig.host.text, "zk", "literal")

    let (_, _, onlyPhone) = localEngine()
    let phone = Rig(online: false, local: onlyPhone, mode: .local)
    checkEqual(phone.pc.connections.count, 0, "Só no iPhone: the PC is never dialled, even with Full Access")
    check(phone.session.isLocal && !phone.session.typesLiterally, "the iPhone reads the columns")
    check(phone.toasts.contains { $0.hasPrefix("Só no iPhone") }, "and says so")

    let missing = Rig(online: false, mode: .local)
    checkEqual(missing.pc.connections.count, 1, "Só no iPhone without the weights: the keyboard as before, dialling the PC")
    check(missing.session.typesLiterally && !missing.session.isLocal, "literal until the PC answers")
}

do {
    let (worker, decoder, engine) = localEngine(["vi"])
    let rig = Rig(local: engine)
    worker.runAll()
    check(!rig.session.isLocal && !rig.session.typesLiterally, "automático: the PC answers, it reads the columns")
    checkEqual(engine.state, .idle, "and the iPhone's weights stay on disk")
    rig.typeLetters("fk")
    checkEqual(rig.host.text, "", "nothing before the PC answers")
    rig.scheduler.advance(KeyboardSession.answerWait + 0.01)
    check(rig.session.isLocal, "the PC stalled: the iPhone reads the columns")
    check(rig.toasts.contains { $0.contains("o iPhone decide") }, "and says so")
    checkEqual(rig.host.text, "fk", "the keys the PC left unanswered go to the iPhone's decoder, in order")
    worker.runAll()
    checkEqual(rig.host.text, "vi", "and are decoded")
    checkEqual(decoder.calls.last?.keys, "ti", "both keys")
    rig.pc.answer(rig.pc.keys[0], way: "edit", text: "XX")
    check(!rig.session.isLocal, "the PC heard again: it reads the columns again")
    checkEqual(rig.host.text, "vi", "its late answer is not applied")
    checkEqual(rig.sent("above").last?["before"] as? String, "vi", "it starts from the iPhone's text")

    rig.typeLetters("q")
    rig.pc.current?.drop()
    checkEqual(rig.host.text, "viq", "a key in flight when the PC drops goes to the iPhone")
    worker.runAll()
    check(rig.toasts.last == "Sem PC: o iPhone decide as palavras", "the PC gone: the iPhone decides")
}

do {
    let (worker, decoder, engine) = localEngine(["venda"])
    let rig = Rig(online: false, fullAccess: false, local: engine)
    rig.typeLetters("fdhcq")
    rig.scheduler.advance(0.2)
    rig.host.set("outro texto")
    rig.session.hostChanged()
    worker.runAll()
    checkEqual(rig.host.text, "outro texto", "the field changed under the keyboard: a late answer is not applied")
    rig.typeLetters(" fdhcq")
    rig.host.set("mudou sem aviso")
    worker.runAll()
    checkEqual(rig.host.text, "mudou sem aviso", "nor when the host has not said so yet")
    rig.typeLetters("q")
    rig.session.disappear()
    let calls = decoder.calls.count
    worker.runAll()
    checkEqual(rig.host.text, "mudou sem avisoq", "hidden: an answer is not applied")
    checkEqual(decoder.calls.count, calls + 1, "and nothing more is decoded")
}

do {
    let (worker, decoder, engine) = localEngine(["sem"])
    let profile = LocalProfile()
    let rig = Rig(text: "a viação ", online: false, fullAccess: false, local: engine, profile: profile)
    worker.runAll()
    rig.typeLetters("wdm")
    rig.select("viação")
    guard case .alternatives = rig.session.strip else { fatalError("alternatives in local mode") }
    rig.session.pick("viadão")
    worker.runAll()
    checkEqual(rig.host.text, "a viadão wdm", "a correction while a decode runs: its answer is dropped, nothing rewritten")
    checkEqual(profile.phrases, ["viadão"], "the word picked is kept for the decoder, in memory")
    rig.host.placeCursor(rig.host.text.count)
    rig.scheduler.advance(0.2)
    rig.session.hostChanged()
    rig.typeLetters(" fkqdqo")
    worker.runAll()
    checkEqual(decoder.calls.last?.personal, ["viadão"], "the decoder gets the words corrected by hand")
    checkEqual(decoder.calls.last?.context, "a viadão wdm", "and the field before the run, the correction included")
    checkEqual(rig.host.text, "a viadão wdm viadão", "a corrected word comes back for the same keys")

    rig.select("wdm")
    rig.session.retype()
    rig.typeLetters("sem")
    rig.session.leaveExact()
    checkEqual(rig.host.text, "a viadão sem viadão", "retyped exactly")
    checkEqual(profile.phrases, ["viadão", "sem"], "a retyped word is kept too")
    check(rig.session.isLocal, "and the iPhone reads the columns again")
    for word in (0..<80).map({ "w\($0)" }) { profile.learn(word) }
    checkEqual(profile.phrases.count, LocalProfile.limit, "the profile keeps only the latest corrections")
}

// ABC while the iPhone's decoder still reads the run: the keys typed on the normal keyboard wait for its reading (a
// return waiting for it too), then follow it in order; the decoder never reads them; 10 colunas starts a new run
do {
    let (worker, decoder, engine) = localEngine(["venda", "sem"])
    let rig = Rig(online: false, fullAccess: false, local: engine)
    rig.typeLetters("fdhcq")
    rig.session.enterExact()
    check(rig.session.typesExactly && !rig.session.isLocal, "the normal keyboard comes up at once")
    rig.typeExact(" X")
    checkEqual(rig.host.text, "fdhcq", "its keys wait for the decoder's reading")
    worker.runAll()
    checkEqual(rig.host.text, "venda X", "the decoder's reading, then the normal keyboard's keys")
    let calls = decoder.calls.count
    rig.typeExact("yz")
    worker.runAll()
    checkEqual(rig.host.text, "venda Xyz", "typed at once")
    checkEqual(decoder.calls.count, calls, "the decoder never reads the normal keyboard's keys")
    rig.session.leaveExact()
    check(rig.session.isLocal && !rig.session.typesExactly, "10 colunas: the iPhone reads the columns again")
    rig.typeLetters(" wdm")
    worker.runAll()
    checkEqual(rig.host.text, "venda Xyz sem", "a new run, decoded")
    checkEqual(decoder.calls.last?.context, "venda Xyz", "with the normal keyboard's text as context")

    rig.typeLetters(" wdm")
    rig.tap(.enter)
    rig.session.enterExact()
    rig.typeExact("ok")
    checkEqual(rig.host.text, "venda Xyz sem wdm", "a return waiting for the decoder: the normal keyboard's keys wait behind it")
    worker.runAll()
    checkEqual(rig.host.text, "venda Xyz sem sem\nok", "the run decoded, return, then the normal keyboard's keys")
}

do {
    let (worker, _, engine) = localEngine(["venda"])
    let rig = Rig(online: false, fullAccess: false, local: engine)
    rig.typeLetters("fdhcq")
    rig.session.enterExact()
    rig.typeExact("!")
    rig.scheduler.advance(KeyboardSession.answerWait + 0.01)
    checkEqual(rig.host.text, "fdhcq!", "a decoder too slow: its run stays as touched, the normal keyboard's keys follow")
    worker.runAll()
    checkEqual(rig.host.text, "fdhcq!", "its late reading changes nothing")
    check(!rig.toasts.contains { $0.contains("não carregou") }, "and nothing is said about it")
}

// keys that reach the decoder together (the PC's unanswered keys, the keys behind a return once its run is read) are
// asked for once, as one run: never a decode of the first key alone that the next answer throws away; typing key by
// key decodes as before, and no key is lost or moved
do {
    // typing: one decode in flight, the keys typed meanwhile in the next; key by key, one decode per key
    let (worker, decoder, engine) = localEngine(["venda", "sem"])
    let rig = Rig(online: false, fullAccess: false, local: engine)
    rig.typeLetters("fdhcq wdm")
    worker.runAll()
    checkEqual(decoder.calls.map(\.keys), ["t", "teyea sen"], "a burst while loading: the first key, then the rest")
    for character in " fdhcq" {
        rig.typeLetters(String(character))
        worker.runAll()
    }
    checkEqual(decoder.calls.count, 8, "key by key: one decode each")
    checkEqual(rig.host.text, "venda sem venda", "decoded")
}

do {
    // the PC silent: its unanswered keys are one run for the iPhone, the weights loaded first
    let (worker, decoder, engine) = localEngine(["venda", "sem"])
    let rig = Rig(local: engine)
    rig.typeLetters("fdhcq wdm")
    rig.scheduler.advance(KeyboardSession.answerWait + 0.01)
    checkEqual(rig.host.text, "fdhcq wdm", "the PC's unanswered keys, as touched")
    worker.runAll()
    checkEqual(decoder.calls.map(\.keys), ["teyea sen"], "PC timeout: one decode for every key it left")
    checkEqual(rig.host.text, "venda sem", "decoded")
    check(rig.session.localSettled, "settled")
}

do {
    // the PC silent over a return: the run before it, then return, then the run after it, each read once
    let (worker, decoder, engine) = localEngine(["venda", "sem"])
    let rig = Rig(local: engine)
    rig.typeLetters("fdhcq")
    rig.tap(.enter)
    rig.typeLetters("wdm")
    rig.scheduler.advance(KeyboardSession.answerWait + 0.01)
    checkEqual(rig.host.text, "fdhcq", "return waits for the run before it")
    worker.runAll()
    checkEqual(decoder.calls.map(\.keys), ["teyea", "sen"], "PC timeout over a return: each run read once")
    checkEqual(rig.host.text, "venda\nsem", "in order")
    check(rig.session.localSettled, "settled")
}

do {
    // keys behind a waiting return: read once that run is, as one run
    let (worker, decoder, engine) = localEngine(["venda", "sem"])
    let rig = Rig(online: false, fullAccess: false, local: engine)
    rig.typeLetters("wdm")
    rig.tap(.enter)
    rig.typeLetters("fdhcq wdm")
    worker.runAll()
    checkEqual(decoder.calls.map(\.keys), ["s", "sen", "teyea sen"], "backlog after return: one decode for the keys behind it")
    checkEqual(rig.host.text, "sem\nvenda sem", "in order")
}

do {
    // ABC while two returns wait: the runs read once each, then return, then the normal keyboard's keys
    let (worker, decoder, engine) = localEngine(["venda", "sem"])
    let rig = Rig(online: false, fullAccess: false, local: engine)
    rig.typeLetters("fdhcq")
    rig.tap(.enter)
    rig.typeLetters("wdm")
    rig.tap(.enter)
    rig.session.enterExact()
    rig.typeExact("ok")
    checkEqual(rig.session.exactWaiting, 2, "the normal keyboard's keys wait")
    worker.runAll()
    checkEqual(decoder.calls.map(\.keys), ["t", "teyea", "sen"], "ABC pending: the run behind the first return read once")
    checkEqual(rig.host.text, "venda\nsem\nok", "in order")
    checkEqual(rig.session.exactWaiting, 0, "none left waiting")
}

do {
    // the PC heard again while a return waits on the iPhone: return and the keys behind it go as touched, the PC
    // reads the field from there, and nothing the decoder says later reaches it
    let (worker, decoder, engine) = localEngine(["venda", "sem"])
    let rig = Rig(local: engine)
    rig.typeLetters("fdhcq")
    rig.scheduler.advance(KeyboardSession.answerWait + 0.01)
    rig.tap(.enter)
    rig.typeLetters("wdm")
    rig.pc.answer(rig.pc.keys[0], way: "pass")
    check(!rig.session.isLocal, "reconnected: the PC reads the columns")
    checkEqual(rig.host.text, "fdhcq\nwdm", "the keys behind return typed as touched, in order")
    checkEqual(rig.sent("above").last?["before"] as? String, "fdhcq\nwdm", "the PC starts from there")
    worker.runAll()
    checkEqual(decoder.calls.map(\.keys), ["teyea"], "reconnection: only the decode asked before it")
    checkEqual(rig.host.text, "fdhcq\nwdm", "its answer is dropped")
}

// ---- the real decoder (tiny/*.swift) with weights, when this PC has them (tiny/naimer.bin or NAIMER_TINY_MODEL, never
// in git): a person typing with no PC, a correction by hand, the PC and the decoder timing out, latency and memory

/// Resident memory of this process in MB, Linux only (zeros elsewhere): anonymous (what an iPhone counts against the
/// extension's limit) and file-backed (the mapped weights, clean pages the system can drop and read again).
func residentMB() -> (anon: Double, file: Double) {
    guard let status = try? String(contentsOfFile: "/proc/self/status", encoding: .utf8) else { return (0, 0) }
    func field(_ name: String) -> Double {
        guard let line = status.split(separator: "\n").first(where: { $0.hasPrefix(name + ":") }),
              let kb = Double(line.split(separator: " ").dropFirst().first ?? "") else { return 0 }
        return kb / 1024
    }
    return (field("RssAnon"), field("RssFile"))
}

/// Runs the main queue (where QueueWorker answers) until `done`, at most `seconds`.
func spin(_ seconds: TimeInterval = 20, until done: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while !done() {
        guard Date() < end else { return false }
        RunLoop.main.run(until: Date().addingTimeInterval(0.002))
    }
    return true
}

// the digit row: each digit exactly as touched, whoever reads the columns, with Shift too; never read as a letter
do {
    let rig = Rig()
    for key in DigitRow.keys {
        rig.tap(key)
        rig.pc.answer(rig.lastKey, way: "pass")
    }
    checkEqual(rig.host.text, "1234567890", "online: each digit the PC lets through, as touched")
    checkEqual(rig.pc.keys.map { JSONValue.int($0["code"]) ?? -1 }, [18, 19, 20, 21, 23, 22, 26, 28, 25, 29],
               "online: each digit its own PC key, as on the 123 plane")
    checkEqual(rig.pc.keys.map { JSONValue.int($0["mods"]) ?? -1 }, Array(repeating: 0, count: 10), "with no Shift")
    rig.session.shiftDown(PCKey.leftShift)
    rig.tap(DigitRow.keys[0])
    rig.pc.answer(rig.lastKey, way: "pass")
    rig.session.shiftUp(PCKey.leftShift)
    checkEqual(rig.host.text, "12345678901", "Shift held: 1 is still 1, not !")
    rig.tap(DigitRow.keys[1])
    rig.scheduler.advance(KeyboardSession.answerWait + 0.01)
    checkEqual(rig.host.text, "123456789012", "a PC that never answers: the digit typed as touched")
}
do {
    let (worker, decoder, engine) = localEngine(["venda"])
    let rig = Rig(online: false, fullAccess: false, local: engine)
    rig.typeLetters("fdhcq ")
    for key in DigitRow.keys.prefix(2) { rig.tap(key) }
    rig.session.shiftDown(PCKey.leftShift)
    rig.session.shiftUp(PCKey.leftShift)
    rig.tap(DigitRow.keys[2])
    rig.tap(DigitRow.keys[9])
    checkEqual(rig.host.text, "fdhcq 1230", "on the iPhone: the digits at once, as touched, Shift or not")
    worker.runAll()
    check(decoder.calls.last?.keys.hasSuffix(" 1230") == true, "the decoder reads the digits as themselves")
    checkEqual(rig.host.text, "venda 1230", "the decoder reads the letters; the digits stay exactly")
}
do {
    let rig = Rig(online: false, fullAccess: false)
    check(rig.session.typesLiterally, "no PC, no decoder: literal")
    for key in DigitRow.keys { rig.tap(key) }
    checkEqual(rig.host.text, "1234567890", "literally: each digit as touched")
}

// every character of the special characters' panels, exactly as touched and in its place among the keys around it,
// whoever reads the columns; Shift, tapped or held, changes none and is used up by it
extension Rig {
    /// The PC answers every key waiting, and those sent as it does: a column with its letter of `letters`, any other
    /// key let through.
    func answerAll(from first: Int = 0, _ letters: [Int: String]) {
        var next = first
        while next < pc.keys.count {
            let key = pc.keys[next]
            next += 1
            if let letter = letters[JSONValue.int(key["code"]) ?? -1] {
                pc.answer(key, way: "edit", text: letter)
            } else {
                pc.answer(key, way: "pass")
            }
        }
    }
}
for symbol in allSymbols {
    let name = "\(symbol.text)"

    // online, typed between letters the PC has not answered yet: in order, nothing lost
    let online = Rig()
    online.type([("z", 0)])
    online.tap(symbol.typed)
    online.type([("x", 1)])
    online.tap(symbol.typed)
    online.tap(.space)
    online.type([("e", 2)])
    checkEqual(online.host.text, "", "\(name): waits for the key before it")
    online.answerAll([0: "a", 1: "s", 2: "d"])
    checkEqual(online.host.text, "a\(symbol.text)s\(symbol.text) d", "\(name) online: exactly, among the keys as typed")
    checkEqual(online.session.pendingCount, 0, "\(name): no key left waiting")
    checkEqual(online.sent("key").count, online.sent("up").count, "\(name): every key the PC saw go down went up")
    checkEqual(online.pc.keys.compactMap { JSONValue.int($0["code"]) }.filter { ![0, 1, 2, 49].contains($0) },
               symbol.code.map { [Int($0), Int($0)] } ?? [], "\(name): the PC's own key for it, or none")

    // Shift: tapped, held; the PC is told the character's own Shift only
    let shifted = Rig()
    shifted.session.shiftDown(PCKey.leftShift)
    shifted.session.shiftUp(PCKey.leftShift)
    shifted.tap(symbol.typed)
    check(!shifted.session.shiftLit, "\(name): a Shift tapped is used up")
    shifted.session.shiftDown(PCKey.rightShift)
    shifted.tap(symbol.typed)
    shifted.session.shiftUp(PCKey.rightShift)
    check(!shifted.session.shiftLit, "\(name): nor is a Shift held kept for the next letter")
    shifted.type([("z", 0)])
    checkEqual(JSONValue.int(shifted.lastKey["mods"]), 0, "\(name): the letter after it is lower case")
    if symbol.code != nil {
        checkEqual(shifted.pc.keys.prefix(2).map { JSONValue.int($0["mods"]) ?? -1 }, Array(repeating: symbol.shift ? 1 : 0, count: 2),
                   "\(name): only its own Shift")
    }
    shifted.answerAll([0: "a"])
    checkEqual(shifted.host.text, "\(symbol.text)\(symbol.text)a", "\(name) with Shift: itself")

    // the PC not answering: typed here, in order
    let stalled = Rig()
    stalled.type([("z", 0)])
    stalled.tap(symbol.typed)
    stalled.type([("x", 1)])
    stalled.scheduler.advance(KeyboardSession.answerWait + 0.01)
    checkEqual(stalled.host.text, "z\(symbol.text)x", "\(name): the PC silent: typed here, in order")

    // ABC over the columns' last keys: the character, then the normal keyboard's letters
    let exact = Rig()
    exact.type([("z", 0)])
    exact.tap(symbol.typed)
    exact.session.enterExact()
    exact.tap(symbol.typed)
    exact.typeExact("k")
    exact.answerAll([0: "a"])
    checkEqual(exact.host.text, "a\(symbol.text)\(symbol.text)k", "\(name) on ABC: exactly, after the columns' keys")
    exact.tap(symbol.typed)
    check(exact.session.typesExactly, "\(name): the normal keyboard stays up")
    checkEqual(exact.host.text, "a\(symbol.text)\(symbol.text)k\(symbol.text)", "\(name) on ABC: at once")

    // no PC and no decoder; the iPhone's decoder, which reads only the letters around it
    let literal = Rig(online: false, fullAccess: false)
    literal.type([("z", 0)])
    literal.tap(symbol.typed)
    literal.type([("x", 1)])
    checkEqual(literal.host.text, "z\(symbol.text)x", "\(name) literally")
    let (worker, _, engine) = localEngine(["venda", "sem"])
    let local = Rig(online: false, fullAccess: false, local: engine)
    local.typeLetters("fdhcq ")
    local.tap(symbol.typed)
    local.typeLetters(" wdm")
    worker.runAll()
    checkEqual(local.host.text, "venda \(symbol.text) sem", "\(name) with the iPhone's decoder: exactly, the words around it read")

    // over a selection: it replaces it, as on any keyboard
    let selected = Rig(text: "a viação, ok")
    selected.select("viação")
    selected.tap(symbol.typed)
    selected.answerAll([:])
    checkEqual(selected.host.text, "a \(symbol.text), ok", "\(name) over a selected word")
}
// delete, return and a held delete behind a character that still waits for the PC: in order too, with one release
do {
    let rig = Rig()
    rig.type([("z", 0)])
    rig.tap(.symbol("€", code: nil, shift: false))
    rig.tap(.symbol("#", code: nil, shift: false))
    rig.tap(.delete)
    rig.tap(.enter)
    rig.session.press(.letter("x", column: 1))
    rig.answerAll([0: "a", 1: "s"])
    checkEqual(rig.host.text, "a€\ns", "delete and return after the characters they were typed after")
    let ups = rig.sent("up").count
    rig.session.release(.letter("x", column: 1))
    checkEqual(rig.sent("up").count, ups, "the finger lifting after its key was told as lifted: not told twice")
    checkEqual(ups, rig.pc.keys.count, "and every key told went up once")
}
// a change of the PC not taken, with a character and a letter waiting: the letter goes to the PC's new line
do {
    let rig = Rig()
    rig.type([("z", 0)])
    rig.tap(.symbol("%", code: nil, shift: false))
    rig.type([("x", 1)])
    rig.pc.answer(rig.lastKey, way: "edit", text: ".")
    checkEqual(rig.host.text, "z%", "the key refused typed as touched, then the character")
    rig.answerAll(from: 1, [1: "s"])
    checkEqual(rig.host.text, "z%s", "then the letter, as the PC reads it")
}

// ---- slips of the thumb (ios/tests/TypoTests.swift)

// only measuring the person's own counts (ios/tests/personal_eval.py)
if let job = ProcessInfo.processInfo.environment["NAIMER_PERSONAL_JOB"] {
    if job.isEmpty {
        let environment = ProcessInfo.processInfo.environment
        try measurePersonal(model: environment["NAIMER_TINY_MODEL"] ?? "", counts: environment["NAIMER_PERSONAL_COUNTS"])
    } else {
        try evaluatePersonal(job: job, out: job + ".out")
    }
    try? FileManager.default.removeItem(at: tempDir)
    exit(failures > 0 ? 1 : 0)
}

if let sharedCorrector { testTypos(corrector: sharedCorrector) }
let testCounts = ProcessInfo.processInfo.environment["NAIMER_TEST_COUNTS"].map(URL.init(fileURLWithPath:))
if let testCounts, let realIndex { testPersonalWords(counts: testCounts, index: realIndex) }

// ---- the options while a word is typed (ios/tests/SuggestionTests.swift)

if let sharedCorrector { testSuggestions(corrector: sharedCorrector) }

// ---- where across its column each key was touched (ios/tests/TouchTests.swift)

if let sharedCorrector { testTouches(corrector: sharedCorrector) }

/// A person's thumb, the same every run: splitmix64 from a seed.
struct Hand {
    var seed: UInt64

    mutating func next() -> Double {
        seed &+= 0x9E37_79B9_7F4A_7C15
        var z = seed
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((z ^ (z >> 31)) >> 11) / Double(UInt64(1) << 53)
    }
}

extension Rig {
    /// Types `text` as a person does on the 390-point keyboard, accents left to the decoder: the left Shift before a
    /// capital, then a touch anywhere in the letter's column (rarely its middle, at any height of the face: the letter
    /// under the thumb is what the field shows at first), space on the space bar, , and ? on the 123 plane. `after`
    /// runs after each touch (the decoder catching up, or not). Returns what the touches showed.
    @discardableResult
    func touch(_ text: String, hand: inout Hand, after: () -> Void = {}) -> String {
        let width: CGFloat = 390
        let grid = KeyboardLayout(width: width, height: KeyboardLayout.preferredHeight(width: width), stripShown: false,
                                  digits: true).keysGrid
        var shown = ""
        for character in text {
            switch character {
            case " ":
                tap(.space)
                shown.append(" ")
            case "0"..."9":
                // the digit row: 1 to 9, then 0
                tap(DigitRow.keys[(Int(String(character))! + 9) % 10])
                shown.append(character)
            case ",":
                tap(.symbol(",", code: 43, shift: false))
                shown.append(",")
            case "?":
                tap(.symbol("?", code: 44, shift: true))
                shown.append("?")
            default:
                let plain = Character(String(character).folding(options: .diacriticInsensitive, locale: nil).lowercased())
                guard let column = NaimerColumns.column(for: plain) else {
                    check(false, "touch: no column for \(character)")
                    continue
                }
                let slot = grid.slot(column)
                let x = slot.minX + slot.width * (0.1 + 0.8 * hand.next())
                let y = grid.faceTop + (grid.faceBottom - grid.faceTop) * hand.next()
                checkEqual(grid.index(atX: x), column, "touch: \(character) lands in its column")
                let letters = NaimerColumns.columnLetters[column]
                let letter = letters[min(grid.row(atY: y), letters.count - 1)]
                if character.isUppercase {
                    session.shiftDown(PCKey.leftShift)
                    session.shiftUp(PCKey.leftShift)
                }
                tap(.letter(letter, column: column))
                shown += character.isUppercase ? letter.uppercased() : letter
            }
            after()
        }
        return shown
    }
}

let modelPath = ProcessInfo.processInfo.environment["NAIMER_TINY_MODEL"] ?? ""
// NAIMER_CORRECTOR_ALONGSIDE=0/1: whether the typo corrector also looks at the words a decoder that reads slips left
// (the default: yes), for the validation
if let alongside = ProcessInfo.processInfo.environment["NAIMER_CORRECTOR_ALONGSIDE"] {
    KeyboardSession.correctorAlongside = alongside == "1"
}
if !modelPath.isEmpty, FileManager.default.fileExists(atPath: modelPath) {
    let modelURL = URL(fileURLWithPath: modelPath)
    var loads = 0
    func realEngine(_ worker: DecodeWorker) -> LocalEngine {
        LocalEngine(worker: worker, loadContext: { try TinyWordContext(modelURL: modelURL) }, load: {
            loads += 1
            return try LocalEngine.decoder(at: modelURL)
        })
    }

    // latency and memory, first (before any other decoder of this process): public sentences typed key by key, each
    // key reading the run again (the keyboard's worst case)
    let sentences = ["Oi, tudo bem com você?", "Amanhã a gente se vê na escola.", "Preciso comprar pão e leite.",
                     "Você viu o jogo ontem à noite?", "Vou chegar um pouco atrasado hoje."]
    let memoryBefore = residentMB()
    let start = Date()
    do {
        let decoder = try LocalEngine.decoder(at: modelURL)
        let loadMs = Date().timeIntervalSince(start) * 1000
        var times: [Double] = []
        var exact = 0
        for sentence in sentences {
            let keys = sentence.map { LocalRun.key(for: $0) ?? $0 }
            var output = ""
            for n in 1...keys.count {
                let t0 = Date()
                output = decoder.decode(String(keys[..<n]), context: "", personal: [])
                times.append(Date().timeIntervalSince(t0) * 1000)
                checkEqual(output.count, n, "tiny: one character per key")
            }
            if output == sentence { exact += 1 }
        }
        let memory = residentMB()
        times.sort()
        let mean = times.reduce(0, +) / Double(times.count)
        let p95 = times[min(times.count - 1, Int(Double(times.count) * 0.95))]
        print("tiny \(modelURL.lastPathComponent): " + String(
            format: "load %.0f ms, %d keys, %.1f ms/key mean, %.1f p95, %.1f max; +%.1f MB anonymous (%d MB of it "
                + "the decoder's own weights and buffers), +%.1f MB mapped of a %d MB file; %d/%d sentences exact",
            loadMs, times.count, mean, p95, times.last ?? 0, memory.anon - memoryBefore.anon, decoder.residentBytes >> 20,
            memory.file - memoryBefore.file, decoder.fileBytes >> 20, exact, sentences.count))
        if memory.anon > 0 {
            check(memory.anon - memoryBefore.anon < 60, "tiny: the decoder fits a keyboard extension's memory")
        }
    } catch {
        check(false, "tiny: the weights at \(modelPath) do not load: \(error)")
    }

    // letters only: keys the model alone reads with marks (a word on o/l, Shift on p) read letters; a mark typed on the
    // 123 plane stays where it was, the words read around it
    do {
        let decoder = try LocalEngine.decoder(at: modelURL)
        let free = decoder.decode("Gneo genH", context: "", personal: [])
        check(free.hasPrefix("Tudo bem") && free.last == "P" && !free.contains { NaimerColumns.marks.contains($0) },
              "tiny: letters only, Shift on p is P (\(free))")
        let ended = decoder.decode("gneo gen gneo", context: "Oi, ", personal: [])
        check(ended.allSatisfy { $0.isLetter || $0 == " " }, "tiny: no mark at the end of a line (\(ended))")
        checkEqual(decoder.decode("Gneo gen?", context: "", personal: []), "Tudo bem?", "tiny: the ? typed exactly stays")
        checkEqual(decoder.decode("Ii, ", context: "", personal: []).dropFirst(2), ", ", "tiny: the , typed exactly stays")
    } catch {
        check(false, "tiny: letters only: \(error)")
    }

    // a person with no PC and no network (Só no iPhone, no Full Access), on the decoder's own background queue: lines
    // of public PT-BR (written for this test) touched anywhere in their columns, each sent with return
    do {
        let engine = realEngine(QueueWorker())
        let rig = Rig(online: false, fullAccess: false, local: engine, mode: .local)
        checkEqual(engine.state, .idle, "tiny: the keyboard showing does not load the weights")
        let lines = ["você não está", "obrigado pela ajuda", "Até amanhã", "olá, você está bem?"]
        var hand = Hand(seed: 0x5EED)
        var pace = Hand(seed: 0x9ACE)
        var touched: [String] = []
        for line in lines {
            touched.append(rig.touch(line, hand: &hand) {
                // the decoder sometimes keeps up with the thumb, sometimes not
                RunLoop.main.run(until: Date().addingTimeInterval(0.004 * pace.next()))
            })
            rig.tap(.enter)
            check(spin { rig.session.localSettled }, "tiny: \(line) decoded and sent")
        }
        checkEqual(loads, 1, "tiny: the weights loaded once, with the first key")
        checkEqual(engine.state, .ready, "tiny: loaded")
        check(touched != lines, "tiny: the touches alone do not spell the lines (\(touched))")
        checkEqual(rig.host.text, lines.joined(separator: "\n") + "\n", "tiny: each line read back in PT-BR, accents included")
        checkEqual(rig.sent.count, 0, "tiny: nothing went to a PC")
    }

    // digits in a line of letters, from the digit row: each exactly where it was touched; no letter becomes a digit
    do {
        let worker = ManualWorker()
        let rig = Rig(online: false, fullAccess: false, local: realEngine(worker))
        var hand = Hand(seed: 0xD161)
        let line = "chego 19h30 com 2 amigos"
        rig.touch(line, hand: &hand)
        worker.runAll()
        let typed = Array(rig.host.text)
        checkEqual(typed.count, line.count, "tiny: one character per key, digits included (\(rig.host.text))")
        for (index, (got, want)) in zip(typed, line).enumerated() where got.isNumber || want.isNumber {
            checkEqual(got, want, "tiny: character \(index) of \(rig.host.text): digits exactly, letters never digits")
        }
    }

    // every special character after a word the decoder reads: exactly as touched, the word read around it
    do {
        let worker = ManualWorker()
        let engine = realEngine(worker)
        for symbol in allSymbols {
            let rig = Rig(online: false, fullAccess: false, local: engine)
            rig.typeLetters("lbrkgqcl ")
            rig.tap(symbol.typed)
            rig.typeLetters(" wdm")
            worker.runAll()
            // the last word has the keys of sem and seu: which one is the model's choice
            check(["sem", "seu"].contains { rig.host.text == "obrigado \(symbol.text) \($0)" },
                  "tiny: \(symbol.text) exactly, the words around it read (\(rig.host.text))")
        }
    }

    // a correction by hand: an alternative picked for a word the decoder read otherwise comes back for the same keys
    do {
        let worker = ManualWorker()
        let profile = LocalProfile()
        let rig = Rig(online: false, fullAccess: false, local: realEngine(worker), profile: profile)
        var hand = Hand(seed: 0xC0FFEE)
        rig.touch("a viacao", hand: &hand)
        worker.runAll()
        let first = rig.host.text
        check(first.hasPrefix("a ") && first.count == 8, "tiny: one character per key (\(first))")
        let read = String(first.dropFirst(2))
        check(read != "viadão", "tiny: by itself the decoder does not read viadão")
        rig.select(read)
        guard case let .alternatives(_, candidates) = rig.session.strip else { fatalError("tiny: no alternatives for \(read)") }
        check(candidates.contains("viadão"), "tiny: viadão among the alternatives to \(read) (\(candidates))")
        rig.session.pick("viadão")
        checkEqual(rig.host.text, "a viadão", "tiny: the alternative replaces the word")
        checkEqual(profile.phrases, ["viadão"], "tiny: and is kept for the decoder")
        rig.host.placeCursor(rig.host.text.count)
        rig.scheduler.advance(0.2)
        rig.session.hostChanged()
        rig.tap(.enter)
        rig.touch("a viacao", hand: &hand)
        worker.runAll()
        checkEqual(rig.host.text, "a viadão\na viadão", "tiny: the same keys now read as the word picked")
    }

    // a word retyped on the normal keyboard (Redigitar): nothing deleted before its first letter, the letters exactly
    // as typed, never read by the decoder; then the same keys read as the word retyped
    do {
        let worker = ManualWorker()
        let profile = LocalProfile()
        let rig = Rig(online: false, fullAccess: false, local: realEngine(worker), profile: profile)
        var hand = Hand(seed: 0xAB0C)
        rig.touch("a viacao", hand: &hand)
        worker.runAll()
        let read = String(rig.host.text.dropFirst(2))
        check(read != "viadão", "tiny: by itself the decoder does not read viadão")
        rig.select(read)
        rig.session.retype()
        checkEqual(rig.host.selected, read, "tiny: Redigitar deletes nothing")
        rig.typeExact("viad")
        worker.runAll()
        rig.typeExact("ão")
        worker.runAll()
        checkEqual(rig.host.text, "a viadão", "tiny: the letters typed on the normal keyboard stay exactly")
        rig.session.leaveExact()
        checkEqual(profile.phrases, ["viadão"], "tiny: and the word is kept for the decoder")
        rig.tap(.enter)
        rig.touch("a viacao", hand: &hand)
        worker.runAll()
        checkEqual(rig.host.text, "a viadão\na viadão", "tiny: the same keys now read as the word retyped")
    }

    // Automático, the PC stalls: after the wait, the keys it never answered are read on the iPhone
    do {
        let worker = ManualWorker()
        let engine = realEngine(worker)
        let rig = Rig(local: engine)
        var hand = Hand(seed: 0xBEEF)
        rig.touch("nao sei", hand: &hand)
        checkEqual(rig.host.text, "", "tiny: the PC up, nothing typed before it answers")
        checkEqual(engine.state, .idle, "tiny: and the weights stay on disk")
        rig.scheduler.advance(KeyboardSession.answerWait + 0.01)
        check(rig.session.isLocal, "tiny: the PC stalled: the iPhone reads the columns")
        checkEqual(engine.state, .loading, "tiny: the weights load now")
        worker.runAll()
        checkEqual(rig.host.text, "não sei", "tiny: the keys the PC left read in PT-BR on the iPhone")
        rig.pc.answer(rig.pc.keys[0], way: "edit", text: "XX")
        checkEqual(rig.host.text, "não sei", "tiny: the PC's late answer changes nothing")
    }

    // keys reaching the decoder together, with the real weights: the decodes asked and their time on the worker
    final class TimedDecoder: SentenceDecoder {
        let inner: SentenceDecoder
        private(set) var calls: [(keys: Int, ms: Double)] = []
        init(_ inner: SentenceDecoder) { self.inner = inner }
        func decode(_ keys: String, context: String, personal: [String]) -> String {
            let t0 = Date()
            let out = inner.decode(keys, context: context, personal: personal)
            calls.append((keys.count, Date().timeIntervalSince(t0) * 1000))
            return out
        }
    }
    do {
        let shared = TimedDecoder(try TinyDecoder(modelURL: modelURL))
        func burst(_ name: String, online: Bool, wanted: Int, _ steps: (Rig, inout Hand) -> Void) {
            let worker = ManualWorker()
            let rig = Rig(online: online, fullAccess: online, local: LocalEngine(worker: worker) { shared }, mode: .auto)
            var hand = Hand(seed: 0xB0857)
            let before = shared.calls.count
            steps(rig, &hand)
            worker.runAll()
            check(rig.session.localSettled, "tiny \(name): settled")
            let calls = shared.calls[before...]
            print("tiny \(name): " + String(format: "%d decodes (keys %@), %.1f ms on the worker", calls.count,
                                            calls.map { String($0.keys) }.joined(separator: "+"),
                                            calls.map(\.ms).reduce(0, +)))
            checkEqual(calls.count, wanted, "tiny \(name): decodes")
        }
        burst("PC timeout", online: true, wanted: 1) { rig, hand in
            rig.touch("voce viu o jogo ontem", hand: &hand)
            rig.scheduler.advance(KeyboardSession.answerWait + 0.01)
        }
        burst("PC timeout over return", online: true, wanted: 2) { rig, hand in
            rig.touch("obrigado", hand: &hand)
            rig.tap(.enter)
            rig.touch("ate amanha", hand: &hand)
            rig.scheduler.advance(KeyboardSession.answerWait + 0.01)
        }
        burst("backlog after return", online: false, wanted: 3) { rig, hand in
            rig.touch("oi", hand: &hand)
            rig.tap(.enter)
            rig.touch("tudo bem com voce", hand: &hand)
        }
    } catch {
        check(false, "tiny: the weights at \(modelPath) do not load: \(error)")
    }

    // a decoder too slow for return: after the wait, return goes with the letters as touched, and the line after it is
    // read on its own
    do {
        let worker = ManualWorker()
        let rig = Rig(online: false, fullAccess: false, local: realEngine(worker))
        var hand = Hand(seed: 0xD00D)
        let touched = rig.touch("voce", hand: &hand)
        rig.tap(.enter)
        rig.touch("ja", hand: &hand)
        checkEqual(rig.host.text, touched, "tiny: return and the keys after it wait for the decoder")
        rig.scheduler.advance(KeyboardSession.answerWait + 0.01)
        check(rig.host.text.hasPrefix(touched + "\n"), "tiny: the wait over, return goes after the letters as touched")
        worker.runAll()
        checkEqual(rig.host.text, touched + "\njá", "tiny: the late answer stays out of the line sent; the next one is read")
        check(rig.session.localSettled, "tiny: settled")
    }

    testTyposWithTheModel(engine: realEngine)
    testSuggestionsWithTheModel(engine: realEngine)
    testReportedSlips(engine: realEngine)
    testTouchesWithTheModel(engine: realEngine)
    if let testCounts { testPersonalWordsWithTheModel(counts: testCounts, model: modelURL) }

    // the PC reading the columns: the trigram alone weighs a correction, the weights stay on disk
    do {
        let worker = ManualWorker()
        let engine = realEngine(worker)
        let rig = Rig(local: engine)
        let before = residentMB()
        rig.tap(.letter("o", column: 8))
        rig.pc.answer(rig.lastKey, way: "edit", text: "o")
        worker.runAll()
        check(engine.context != nil && engine.state == .idle, "tiny typos, PC: the trigram without the weights")
        rig.typeLetters("brugado")
        for (count, key) in rig.pc.keys.dropFirst().enumerated() {
            rig.pc.answer(key, way: "edit", d: count + 1, text: String("obrugado".prefix(count + 2)))
        }
        rig.tap(.space)
        rig.pc.answer(rig.lastKey, way: "pass")
        checkEqual(rig.host.text, "obrigado ", "tiny typos, PC: corrected")
        print("tiny typos, PC: " + String(format: "+%.1f MB anonymous for the trigram", residentMB().anon - before.anon))
        engine.unload()
        check(engine.context == nil, "tiny typos, PC: a memory warning lets it go")
    }
} else {
    print("tiny: no weights at \(modelPath.isEmpty ? "(unset)" : modelPath): the real decoder is not typed with")
}

// ---- the protocol against the real PC side: linux/naimer_linux.py and linux/phone.py (ios/tests/pc_harness.py)

/// The harness process: the phone's bytes go to its stdin, the PC's lines come back on its stdout.
final class HarnessPC {
    let transport = PipeTransport()
    private(set) var core: [[String: Any]] = []
    private(set) var linesToPhone: [[String: Any]] = []
    /// Called after each line the PC sent was handed to the phone.
    var afterLine: ([String: Any]) -> Void = { _ in }
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let lock = NSLock()
    private var incoming = Data()
    private var partial = Data()

    init?(arguments: [String] = []) {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", testsDir.appendingPathComponent("pc_harness.py").path] + arguments
        process.standardInput = input
        process.standardOutput = output
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            guard let self else { return }
            self.lock.lock()
            self.incoming.append(data)
            self.lock.unlock()
        }
        do { try process.run() } catch { return nil }
        transport.write = { [weak self] data in self?.input.fileHandleForWriting.write(data) }
    }

    func control(_ line: String) {
        input.fileHandleForWriting.write(Data((line + "\n").utf8))
    }

    private func pump() {
        lock.lock()
        partial.append(incoming)
        incoming = Data()
        lock.unlock()
        while let newline = partial.firstIndex(of: 10) {
            let line = String(decoding: partial[partial.startIndex..<newline], as: UTF8.self)
            partial.removeSubrange(partial.startIndex...newline)
            if line.hasPrefix("P ") {
                let json = String(line.dropFirst(2))
                let message = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
                linesToPhone.append(message)
                transport.onData(Data((json + "\n").utf8))
                afterLine(message)
            } else if line.hasPrefix("#core ") {
                let json = Data(line.dropFirst(6).utf8)
                core.append((try? JSONSerialization.jsonObject(with: json)) as? [String: Any] ?? [:])
            } else if line == "#closed" {
                transport.onClose("o PC fechou a conexão")
            }
        }
    }

    @discardableResult
    func wait(_ what: String, timeout: TimeInterval = 5, until condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        repeat {
            pump()
            if condition() { return true }
            usleep(2_000)
        } while Date() < end
        check(false, "protocol: \(what) (timed out)")
        return false
    }

    func core(_ t: String) -> [[String: Any]] { core.filter { $0["t"] as? String == t } }

    func stop() {
        try? input.fileHandleForWriting.close()
        process.waitUntilExit()
    }
}

/// The phone's end of the harness: the pipe is open as soon as it starts.
final class PipeTransport: LinkTransport {
    var onReady: () -> Void = {}
    var onData: (Data) -> Void = { _ in }
    var onClose: (String) -> Void = { _ in }
    var write: (Data) -> Void = { _ in }
    func start() { onReady() }
    func send(_ data: Data) { write(data) }
    func cancel() {}
}

if let pc = HarnessPC() {
    let scheduler = ManualScheduler()
    let host = FakeTextHost()
    let link = Link(scheduler: scheduler) { _, _ in pc.transport }
    let session = KeyboardSession(host: host, link: link, scheduler: scheduler, corrector: sharedCorrector, alternatives: alternatives)
    var readyAfterLine: [Bool] = []
    pc.afterLine = { _ in readyAfterLine.append(link.isReady) }
    link.host = "127.0.0.1"
    session.appear()
    pc.wait("the phone goes online") { link.isReady }
    checkEqual(readyAfterLine.first, false, "protocol: naimer_linux's greeting {\"ready\":true} alone keeps the phone literal")
    pc.wait("naimer-core is told the phone's field") { !pc.core("above").isEmpty }
    checkEqual(pc.core("front").first?["app"] as? String, "iphone", "protocol: naimer-core types for the phone")

    func press(_ letter: String, _ column: Int) {
        session.press(.letter(letter, column: column))
        session.release(.letter(letter, column: column))
        pc.wait("the answer to \(letter)") { session.pendingCount == 0 }
    }
    for (letter, column) in [("v", 3), ("i", 7), ("a", 0), ("c", 2), ("a", 0), ("o", 8)] { press(letter, column) }
    checkEqual(host.text, "riaeao", "protocol: each column's key answered with an edit of the word so far")
    session.press(.space)
    session.release(.space)
    pc.wait("the answer to space") { session.pendingCount == 0 }
    checkEqual(host.text, "viação ", "protocol: space retypes the word with its accents and lets the space through")
    checkEqual(pc.core("key").map { JSONValue.int($0["code"]) ?? -1 },
               [3, 7, 0, 2, 0, 8].map { Int(NaimerColumns.pcCodes[$0]) } + [Int(PCKey.space)],
               "protocol: naimer-core got the columns' PC keys and space")
    pc.wait("every release reaches naimer-core") { pc.core("up").count == 7 }

    host.select("viação")
    session.hostChanged()
    if case let .alternatives(_, candidates) = session.strip {
        check(candidates.contains("viadão"), "protocol: selecting viação offers viadão")
    } else {
        check(false, "protocol: selecting a word shows alternatives")
    }
    session.pick("viadão")
    checkEqual(host.text, "viadão ", "protocol: the alternative replaces the selection")
    pc.wait("naimer-core reads the corrected field") { pc.core("above").last?["before"] as? String == "viadão" }
    let linesBefore = pc.linesToPhone.count
    pc.control("#post 6 viação")
    pc.control("#post 0 !")
    pc.wait("the late changes reach the phone") { pc.linesToPhone.count >= linesBefore + 2 }
    checkEqual(host.text, "viadão ", "protocol: naimer-core's late change does not undo the correction")

    pc.control("#keys 26")
    pc.wait("the PC on 26 keys") { !link.isReady }
    let keysSent = pc.core("key").count
    host.placeCursor(7)
    scheduler.advance(0.2)
    session.hostChanged()
    session.press(.letter("q", column: 0))
    session.release(.letter("q", column: 0))
    checkEqual(host.text, "viadão q", "protocol: with the PC on 26 keys the phone types the letter itself")
    pc.control("#keys 10")
    pc.wait("ten keys again") { link.isReady }
    pc.wait("naimer-core reads the field again") { pc.core("above").last?["before"] as? String == "viadão q" }
    checkEqual(pc.core("key").count, keysSent, "protocol: no key reached naimer-core meanwhile")

    // the normal keyboard: naimer-core's line ends, none of its keys reach naimer-core, and after 10 colunas it reads
    // the field again and answers the first column touched
    let breaks = pc.core("break").count
    session.enterExact()
    pc.wait("naimer-core's line ends") { pc.core("break").count > breaks && session.typesExactly }
    for letter in ["o", "k", "!"] {
        session.press(.exact(letter))
        session.release(.exact(letter))
    }
    checkEqual(host.text, "viadão qok!", "protocol: the normal keyboard types its keys itself")
    session.leaveExact()
    pc.wait("naimer-core reads the field after 10 colunas") { pc.core("above").last?["before"] as? String == "viadão qok!" }
    checkEqual(pc.core("key").count, keysSent, "protocol: none of the normal keyboard's keys reached naimer-core")
    press("v", 3)
    checkEqual(pc.core("key").count, keysSent + 1, "protocol: the first column touched after 10 colunas reaches it")
    checkEqual(host.text.count, "viadão qok!".count + 1, "protocol: and its answer is typed (\(host.text))")
    check(host.text.hasPrefix("viadão qok!"), "protocol: after the normal keyboard's text")
    let beforeDigits = host.text
    for key in DigitRow.keys.prefix(2) {
        session.press(key)
        session.release(key)
        pc.wait("the answer to a digit") { session.pendingCount == 0 }
    }
    checkEqual(host.text, beforeDigits + "12", "protocol: the digit row's keys typed exactly through naimer_linux.py")
    checkEqual(pc.core("key").suffix(2).map { JSONValue.int($0["code"]) ?? -1 }, [18, 19],
               "protocol: naimer-core got the digits' keys")

    // every character of the special characters' panels through the real PC side, a letter after each: exactly, in order
    for symbol in allSymbols {
        let before = host.text
        session.press(symbol.typed)
        session.release(symbol.typed)
        session.press(.letter("a", column: 0))
        session.release(.letter("a", column: 0))
        pc.wait("the answers to \(symbol.text)") { session.pendingCount == 0 }
        checkEqual(host.text, before + symbol.text + "a", "protocol: \(symbol.text) typed exactly, then the letter")
    }

    // letters only through the real PC side: a mark of the 123 plane reaches naimer-core as its own key and is typed
    // exactly; a later change with a mark nobody typed is not taken, and naimer-core reads the field again
    let typedSoFar = host.text
    session.press(.symbol(",", code: 43, shift: false))
    session.release(.symbol(",", code: 43, shift: false))
    pc.wait("the answer to ,") { session.pendingCount == 0 }
    checkEqual(JSONValue.int(pc.core("key").last?["code"]), 43, "protocol: , reaches naimer-core as the PC's , key")
    checkEqual(host.text, typedSoFar + ",", "protocol: , typed exactly")
    let breaksBefore = pc.core("break").count
    pc.control("#post 2 a.")
    pc.wait("naimer-core reads the field after a change refused") {
        pc.core("break").count > breaksBefore && pc.core("above").last?["before"] as? String == typedSoFar + ","
    }
    checkEqual(host.text, typedSoFar + ",", "protocol: a later change putting a mark nobody typed is not taken")

    // a slip of the thumb closed by a space: corrected on the phone with the keys as naimer-core knows them; backspace
    // takes it back without a word to naimer-core
    session.press(.space)
    session.release(.space)
    pc.wait("the answer to a space") { session.pendingCount == 0 }
    let beforeSlip = host.text
    for character in "obirgado" { press(String(character), NaimerColumns.column(for: character)!) }
    let slip = String(host.text.dropFirst(beforeSlip.count))
    session.press(.space)
    session.release(.space)
    pc.wait("the answer to the space after a slip") { session.pendingCount == 0 }
    checkEqual(host.text, beforeSlip + "obrigado ", "protocol: a slip corrected as the space is typed")
    let keysBeforeUndo = pc.core("key").count
    session.press(.delete)
    session.release(.delete)
    checkEqual(host.text, beforeSlip + slip + " ", "protocol: backspace puts it back as naimer-core typed it")
    press("a", 0)
    checkEqual(host.text.count, beforeSlip.count + slip.count + 2, "protocol: and naimer-core goes on (\(host.text))")
    checkEqual(pc.core("key").count, keysBeforeUndo + 1, "protocol: with the next letter alone")
    let beforeDrop = host.text

    session.press(.letter("p", column: 9))
    pc.control("#close")
    pc.wait("the PC drops the phone") { !link.connected }
    session.release(.letter("p", column: 9))
    checkEqual(host.text, beforeDrop + "p", "protocol: a key pressed as the PC drops is typed once")
    check(session.typesLiterally, "protocol: offline the letters type themselves")
    pc.stop()
} else {
    check(false, "protocol: could not start ios/tests/pc_harness.py")
}

try? FileManager.default.removeItem(at: tempDir)

if failures > 0 {
    print("\(failures) test(s) failed")
    exit(1)
}
print("OK: columns, selection, real index, geometry and hit areas, presses, link, typing session, local decoder, typos, suggestions, touches, "
      + "protocol with naimer_linux.py")
