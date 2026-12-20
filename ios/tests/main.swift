// Portable Linux tests for the pure-Swift parts shared by the iPhone keyboard (outside the Xcode targets).
// Build and run:
//   SWIFT=$(ls ~/.local/share/swift/*/usr/bin/swiftc | head -1)
//   $SWIFT -O ios/Shared/Columns.swift ios/Shared/SelectionWord.swift ios/Shared/WordIndex.swift ios/tests/main.swift -o /tmp/naimer-tests
//   LD_LIBRARY_PATH=$HOME/.local/share/swift/compat /tmp/naimer-tests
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
checkEqual(NaimerColumns.homeChars, ["a", "s", "d", "f", "g", "h", "j", "k", "l", ";"], "PC home-row characters")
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

// ---- real bundled-data index (built from decoder/lang/pt by the same script the build uses)

let testFile = URL(fileURLWithPath: #filePath).standardizedFileURL
let repoRoot = testFile.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let script = repoRoot.appendingPathComponent("ios/scripts/build_word_index.py")
let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("naimer-index-test-\(UUID().uuidString)")
let indexURL = tempDir.appendingPathComponent("ptbr-index.bin")
do {
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["python3", script.path, "--out", indexURL.path]
    try process.run()
    process.waitUntilExit()
    checkEqual(process.terminationStatus, 0, "build_word_index.py succeeds on real data")
    if let index = WordIndex(path: indexURL.path) {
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
} catch {
    check(false, "could not build real index: \(error)")
}
try? FileManager.default.removeItem(at: tempDir)

if failures > 0 {
    fatalError("\(failures) test(s) failed")
}
print("OK: columns, selection, case, punctuation and real index")
