// Who reads the ten columns: chosen in the app, saved in the app group. Without Full Access the keyboard may not read
// the app group; it then keeps the default, automático.
import Foundation

enum KeyboardMode: String, CaseIterable {
    /// The PC when it answers (Full Access, Tailscale); otherwise the decoder on the iPhone.
    case auto
    /// Only the decoder on the iPhone: the PC is never dialled.
    case local
    /// The keyboard as it was before the iPhone had a decoder: the PC, or each letter as touched.
    case pc

    static let key = "mode"

    static var saved: KeyboardMode {
        KeyboardMode(rawValue: Shared.defaults.string(forKey: key) ?? "") ?? .auto
    }

    var title: String {
        switch self {
        case .auto: return "Automático"
        case .local: return "Só no iPhone"
        case .pc: return "Anterior: PC ou literal"
        }
    }
}
