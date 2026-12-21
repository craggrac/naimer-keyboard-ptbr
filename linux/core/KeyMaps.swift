// The keys as naimer-core reads them on Linux: the Mac app's own maps (app/Sources/Core/Keys.swift), but with all 26 keys
// in Portuguese each letter's key also reads its accented forms (lang.py's ACCENTED, as decoder/homerow/hands.py gives
// them to the language model), so "nao" typed with the 26 keys reads "não". Built into naimer-core and naimer-tiny
// (linux/tiny/build.sh) alike, so both read every key the same way.
import Foundation

extension KeyMap {
    /// the keys for a setting of the support folder's file "keys" ("all" for 26, "left", "right"; nil: the ten keys)
    static func linux(hand setting: String?) -> KeyMap {
        guard Hand(setting: setting) == .all, !Keys.accented.isEmpty else {
            return chosen(hand: setting, layout: Keys.layoutName)
        }
        let g = grid(Keys.layoutName, hand: .all)
        let columns = g.columns.mapValues { chars in chars + chars.compactMap { Keys.accented[$0] }.joined() }
        return KeyMap(hand: .all, home: g.home, columns: columns, own: g.own)
    }
}
