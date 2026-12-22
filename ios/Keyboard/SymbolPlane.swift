// The two panels of special characters, as on the iPhone's PT-BR keyboard, without UIKit (the Linux tests check them):
// 123 opens the numbers (digits; - / : ; ( ) R$ & @ "), #+= turns to the symbols (brackets, # % ^ * + =; _ \ | ~ < >
// $ € £ •) and 123 turns back. The third row is the same on both: the key that turns, . , ? ! ' and delete. Every key
// types its own character, exactly. The accented letters are not here: ABC has them, held on their letters.
import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// A character of the panels: `name` is what VoiceOver says; `code` the PC key that types it (nil: it is typed here,
/// ending the PC's line), `shift` part of it.
struct SymbolKey: Equatable {
    let text: String
    let name: String
    let code: UInt16?
    let shift: Bool

    init(_ text: String, _ name: String, code: UInt16? = nil, shift: Bool = false) {
        self.text = text
        self.name = name
        self.code = code
        self.shift = shift
    }

    var typed: TypedKey { .symbol(text, code: code, shift: shift) }
}

enum SymbolPage: CaseIterable {
    case numbers, symbols

    var other: SymbolPage { self == .numbers ? .symbols : .numbers }
}

/// A key of the panels: a character, the key that turns to the other panel, or delete.
enum SymbolPanelKey: Equatable {
    case symbol(SymbolKey)
    case turn
    case delete
}

enum SymbolPlane {
    static let digits: [SymbolKey] = [
        SymbolKey("1", "1", code: 18), SymbolKey("2", "2", code: 19), SymbolKey("3", "3", code: 20),
        SymbolKey("4", "4", code: 21), SymbolKey("5", "5", code: 23), SymbolKey("6", "6", code: 22),
        SymbolKey("7", "7", code: 26), SymbolKey("8", "8", code: 28), SymbolKey("9", "9", code: 25),
        SymbolKey("0", "0", code: 29),
    ]

    /// The third row's characters, on both panels.
    static let marks: [SymbolKey] = [
        SymbolKey(".", "ponto", code: 47), SymbolKey(",", "vírgula", code: 43),
        SymbolKey("?", "ponto de interrogação", code: 44, shift: true),
        SymbolKey("!", "ponto de exclamação", code: 18, shift: true), SymbolKey("'", "apóstrofo", code: 39),
    ]

    /// The first two rows of `page`, ten characters each.
    static func rows(_ page: SymbolPage) -> [[SymbolKey]] {
        switch page {
        case .numbers:
            return [digits, [
                SymbolKey("-", "hífen", code: 27), SymbolKey("/", "barra", code: 44), SymbolKey(":", "dois-pontos"),
                SymbolKey(";", "ponto e vírgula"), SymbolKey("(", "abre parênteses", code: 25, shift: true),
                SymbolKey(")", "fecha parênteses", code: 29, shift: true), SymbolKey("R$", "real"),
                SymbolKey("&", "e comercial"), SymbolKey("@", "arroba", code: 19, shift: true),
                SymbolKey("\"", "aspas", code: 39, shift: true),
            ]]
        case .symbols:
            return [[
                SymbolKey("[", "abre colchete"), SymbolKey("]", "fecha colchete"), SymbolKey("{", "abre chave"),
                SymbolKey("}", "fecha chave"), SymbolKey("#", "cerquilha"), SymbolKey("%", "por cento"),
                SymbolKey("^", "circunflexo"), SymbolKey("*", "asterisco"), SymbolKey("+", "mais"),
                SymbolKey("=", "igual"),
            ], [
                SymbolKey("_", "sublinhado"), SymbolKey("\\", "barra invertida"), SymbolKey("|", "barra vertical"),
                SymbolKey("~", "til"), SymbolKey("<", "menor que"), SymbolKey(">", "maior que"),
                SymbolKey("$", "cifrão"), SymbolKey("€", "euro"), SymbolKey("£", "libra"), SymbolKey("•", "marcador"),
            ]]
        }
    }

    /// The keys of row `row` of `page` across `width`, faces `gap` apart: ten in the first two rows, over the letters'
    /// places; in the third the turning key and delete as wide as Shift and delete beside Z and M, and the five marks
    /// sharing the seven letters' place.
    static func slots(row: Int, page: SymbolPage, width: CGFloat, gap: CGFloat) -> [KeySlot<SymbolPanelKey>] {
        let u = width / 10
        if row < 2 {
            return KeySlot.tiled(rows(page)[max(0, row)].enumerated().map { i, symbol in
                let x = CGFloat(i) * u
                return (key: .symbol(symbol), start: x, faceMinX: x + gap / 2, faceMaxX: x + u - gap / 2)
            }, width: width)
        }
        let w = 7 * u / CGFloat(marks.count)
        let middle = marks.enumerated().map { i, symbol -> (key: SymbolPanelKey, start: CGFloat, faceMinX: CGFloat, faceMaxX: CGFloat) in
            let x = 1.5 * u + CGFloat(i) * w
            return (key: .symbol(symbol), start: x, faceMinX: x + gap / 2, faceMaxX: x + w - gap / 2)
        }
        return KeySlot.tiled([(key: .turn, start: 0, faceMinX: gap / 2, faceMaxX: 1.25 * u)] + middle
                             + [(key: .delete, start: 8.5 * u, faceMinX: 8.75 * u, faceMaxX: width - gap / 2)],
                             width: width)
    }
}
