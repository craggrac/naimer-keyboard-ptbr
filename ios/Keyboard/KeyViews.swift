// The keyboard's views. Positions come from KeyboardLayout (tested on Linux); what a key does comes from
// KeyboardSession. Every key is a PressableView: one press from touch down to lift, whatever the finger does between
// (only a held letter of the normal keyboard follows the finger, over its accents).
import UIKit

enum Palette {
    static let background = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.114, green: 0.114, blue: 0.122, alpha: 1)
            : UIColor(red: 0.820, green: 0.835, blue: 0.859, alpha: 1)
    }
    static let key = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.400, alpha: 1) : .white
    }
    static let special = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.260, alpha: 1)
            : UIColor(red: 0.667, green: 0.686, blue: 0.733, alpha: 1)
    }
    /// A pressed key: the whole column lights up.
    static let lit = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.580, green: 0.612, blue: 0.690, alpha: 1)
            : UIColor(red: 0.690, green: 0.745, blue: 0.851, alpha: 1)
    }
    static let shade = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0, alpha: 0.55)
            : UIColor(red: 0.533, green: 0.541, blue: 0.565, alpha: 1)
    }
    /// The band over the keys: the strip, and the digits in its place (quieter than the letters' keys).
    static let strip = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.190, alpha: 1)
            : UIColor(red: 0.906, green: 0.914, blue: 0.929, alpha: 1)
    }
    static let chip = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.330, alpha: 1) : .white
    }
    /// The small letters over and under a whole column's main one: iOS's secondary label, a little firmer so they
    /// still read at a glance on the key.
    static let minorLetter = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.922, green: 0.922, blue: 0.961, alpha: 0.72)
            : UIColor(red: 0.235, green: 0.235, blue: 0.263, alpha: 0.72)
    }
    static let accent = UIColor.systemOrange
    static let accentPressed = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.80, green: 0.47, blue: 0.0, alpha: 1)
            : UIColor(red: 0.86, green: 0.52, blue: 0.0, alpha: 1)
    }
}

/// A key's face: a rounded cap over the one-point shade iOS keys have under them.
final class KeyCap: UIView {
    private let shade = UIView()
    private let face = UIView()

    var color: UIColor = Palette.key {
        didSet { face.backgroundColor = color }
    }
    /// With the shade under it; without, it lies flat on the keyboard.
    var raised = true {
        didSet { shade.isHidden = !raised }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        for part in [shade, face] {
            part.isUserInteractionEnabled = false
            part.layer.cornerRadius = 6.5
            part.layer.cornerCurve = .continuous
            addSubview(part)
        }
        shade.backgroundColor = Palette.shade
        face.backgroundColor = color
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        face.frame = bounds
        shade.frame = bounds.offsetBy(dx: 0, dy: 1)
    }

    /// The color showing now, resolved for the current appearance.
    var shownColor: UIColor { color.resolvedColor(with: traitCollection) }
}

/// A view pressed by touches, one press at a time (PressTracker): a drag is one press, a second finger on it ends the
/// first press and starts its own, a lift that no longer owns it does nothing.
class PressableView: UIView {
    private var tracker = PressTracker()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
    }

    required init?(coder: NSCoder) { nil }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { begin(ObjectIdentifier(touch), at: touch.location(in: self)) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { move(ObjectIdentifier(touch), to: touch.location(in: self)) }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { end(ObjectIdentifier(touch)) }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { run(tracker.cancel(ObjectIdentifier(touch)), at: .zero) }
    }

    /// A touch went down at `point`, in this view's coordinates (what touchesBegan does; the tests call it directly).
    func begin(_ touch: AnyHashable, at point: CGPoint) {
        run(tracker.begin(touch), at: point)
    }

    /// The touch pressing the key moved to `point` (others change nothing).
    func move(_ touch: AnyHashable, to point: CGPoint) {
        if tracker.owns(touch) { moved(to: point) }
    }

    func end(_ touch: AnyHashable) {
        run(tracker.end(touch), at: .zero)
    }

    /// The key is going away (plane change, keyboard hidden): a press under way ends here, not as a lift.
    func cancelPress() {
        run(tracker.cancel(), at: .zero)
    }

    /// Another key takes over (123 with a letter still held): the press ends now, as a lift.
    func finishPress() {
        run(tracker.finish(), at: .zero)
    }

    private func run(_ steps: [PressTracker.Step], at point: CGPoint) {
        for step in steps {
            switch step {
            case .release: released()
            case .cancel: cancelled()
            case .press: pressed(at: point)
            }
        }
    }

    func pressed(at point: CGPoint) {}
    func moved(to point: CGPoint) {}
    func released() {}
    /// A press that ends without a lift: for most keys the same as a lift (the PC is told the key went up).
    func cancelled() { released() }
}

/// One PC key: a column of the QWERTY rows (Q A Z … U J M, and I K, O L and P, shorter, above the ABC key) as a single
/// control with a single face. Whole (the PC or the iPhone reads it), a touch anywhere in it (around its letters, in
/// the gaps around it) lights the whole column and is the column's PC key; its letters are one group in the middle of
/// the face, set as three lines of text: its home-row letter big (A S D F G H J K L, and P), the others small right over
/// and under it (E over D, C under it). When letters type themselves (no PC and no decoder) its letters become separate
/// keys, all one size, one per row, and the touched row picks the letter; P, alone in its two rows, sits optically in
/// the middle of its face.
final class ColumnKeyView: PressableView {
    let column: Int
    let letters: [String]
    /// The letter rows it covers (KeyboardLayout.rows(ofColumn:)).
    let rows: Int
    /// The row touched, and how far across the column from its middle (KeyGrid.offset); nil when its letters are
    /// separate keys, which type themselves wherever they are touched.
    var onPress: (Int, Double?) -> Void = { _, _ in }
    var onRelease: (Int) -> Void = { _ in }

    var grid = KeyGrid(size: .zero, faceTop: 0, faceBottom: 0, columnGap: 6, rowGap: 11) {
        didSet { if grid != oldValue { setNeedsLayout() } }
    }
    var split = false {
        didSet {
            guard split != oldValue else { return }
            syncCaps()
            updateLabels()
        }
    }
    var uppercase = false {
        didSet { if uppercase != oldValue { updateLabels() } }
    }
    /// The letters' size when they are separate keys.
    var fontSize: CGFloat = 24 {
        didSet { if fontSize != oldValue { updateLabels() } }
    }

    private(set) var caps: [KeyCap] = []
    private(set) var labels: [UILabel] = []
    /// The row of the press under way (the touched letter's row when they are separate).
    private(set) var pressedRow: Int?

    init(column: Int, letters: [String]) {
        self.column = column
        self.letters = letters
        rows = KeyboardLayout.rows(ofColumn: column)
        super.init(frame: .zero)
        labels = letters.map { _ in
            let label = UILabel()
            label.textAlignment = .center
            label.textColor = .label
            label.isUserInteractionEnabled = false
            return label
        }
        labels.forEach { addSubview($0) }
        syncCaps()
        updateLabels()
        isAccessibilityElement = true
        accessibilityTraits = .keyboardKey
        accessibilityIdentifier = "column-\(column)"
        accessibilityLabel = letters.joined(separator: " ").uppercased()
    }

    required init?(coder: NSCoder) { nil }

    /// The row a touch at `point` means for this column (its last letter takes the rows below it).
    func row(at point: CGPoint) -> Int {
        min(grid.row(atY: point.y), letters.count - 1)
    }

    /// The center of the ink of `text` set in `font` (capitals from the baseline up to the cap height; lower case
    /// from the x-height down to the descender, as p's), from the middle of a label of that font.
    static func inkOffset(_ text: String, font: UIFont) -> CGFloat {
        let baseline = font.ascender - font.lineHeight / 2
        let ink = text == text.lowercased() ? (-font.descender - font.xHeight) / 2 : -font.capHeight / 2
        return baseline + ink
    }

    private func syncCaps() {
        let wanted = split ? letters.count : 1
        while caps.count > wanted { caps.removeLast().removeFromSuperview() }
        while caps.count < wanted {
            let cap = KeyCap()
            insertSubview(cap, at: 0)
            caps.append(cap)
        }
        paint()
        setNeedsLayout()
    }

    /// Whether label `index` is the column's main letter (the big one while the column is whole).
    func isHome(_ index: Int) -> Bool { index == KeyboardLayout.homeLetter(count: letters.count) }

    private func updateLabels() {
        for (index, (label, letter)) in zip(labels, letters).enumerated() {
            if split {
                label.font = .systemFont(ofSize: fontSize, weight: .regular)
            } else if isHome(index) {
                label.font = .systemFont(ofSize: KeyboardLayout.homeFontSize, weight: .medium)
            } else {
                label.font = .systemFont(ofSize: KeyboardLayout.minorFontSize, weight: .regular)
            }
            label.text = uppercase ? letter.uppercased() : letter
        }
        paint()
        setNeedsLayout()
    }

    private func paint() {
        for (row, cap) in caps.enumerated() {
            let lit = split ? pressedRow == row : pressedRow != nil
            cap.color = lit ? Palette.lit : Palette.key
        }
        for (index, label) in labels.enumerated() {
            // on the lit face the small letters go to full strength, to read as well as on the key at rest
            label.textColor = split || isHome(index) || pressedRow != nil ? .label : Palette.minorLetter
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if split { layoutSeparateLetters() } else { layoutWholeColumn() }
    }

    private func layoutWholeColumn() {
        let face = grid.columnFace(slotWidth: bounds.width, rows: rows)
        caps.first?.frame = face
        let minorLine = UIFont.systemFont(ofSize: KeyboardLayout.minorFontSize, weight: .regular).lineHeight
        let homeLine = UIFont.systemFont(ofSize: KeyboardLayout.homeFontSize, weight: .medium).lineHeight
        let centers = KeyboardLayout.letterCenters(count: letters.count, minorLine: minorLine, homeLine: homeLine,
                                                   middle: face.midY)
        for (index, label) in labels.enumerated() {
            let height = isHome(index) ? homeLine : minorLine
            label.frame = CGRect(x: face.minX, y: centers[index] - height / 2, width: face.width, height: height)
        }
    }

    private func layoutSeparateLetters() {
        for (row, (cap, label)) in zip(caps, labels).enumerated() {
            let face = grid.letterFace(row: row, count: letters.count, slotWidth: bounds.width, rows: rows)
            cap.frame = face
            let font = label.font ?? .systemFont(ofSize: fontSize)
            let height = (font.pointSize * 1.35).rounded(.up)
            // P alone in two rows: its ink, not its line, in the middle of the face; the others' lines, lowercase a
            // point above the middle, as on iOS
            let offset = letters.count == 1 ? -Self.inkOffset(label.text ?? "", font: font) : (uppercase ? 0 : -1)
            label.frame = CGRect(x: face.minX, y: face.midY + offset - height / 2, width: face.width, height: height)
        }
    }

    override func pressed(at point: CGPoint) {
        let row = row(at: point)
        pressedRow = row
        paint()
        onPress(row, split ? nil : KeyGrid.offset(atX: point.x, slotWidth: bounds.width))
    }

    override func released() {
        guard let row = pressedRow else { return }
        pressedRow = nil
        paint()
        onRelease(row)
    }
}

/// The ten columns side by side, edge to edge, and the ABC key under K, L and P: any point of the panel belongs to the
/// key under it (the column's touch area ends halfway into the gap above the ABC key, where the ABC key's begins).
final class ColumnsPanel: UIView {
    let keys: [ColumnKeyView]
    /// Opens the normal keyboard ("Corrigir com teclado normal").
    let abcKey = KeyView(title: "ABC", style: .special, fontSize: 16)
    var grid = KeyGrid(size: .zero, faceTop: 0, faceBottom: 0, columnGap: 6, rowGap: 11) {
        didSet { if grid != oldValue { setNeedsLayout() } }
    }

    override init(frame: CGRect) {
        keys = NaimerColumns.columnLetters.enumerated().map { ColumnKeyView(column: $0.offset, letters: $0.element) }
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        keys.forEach { addSubview($0) }
        abcKey.accessibilityLabel = "Corrigir com teclado normal"
        abcKey.accessibilityHint = "Abre o teclado de 26 letras; 10 colunas volta"
        abcKey.accessibilityIdentifier = "key-abc"
        addSubview(abcKey)
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        for (index, key) in keys.enumerated() {
            key.grid = grid
            let slot = grid.slot(index)
            key.frame = CGRect(x: slot.minX, y: 0, width: slot.width, height: grid.columnHeight(rows: key.rows))
        }
        let area = grid.abcArea
        abcKey.frame = area
        abcKey.faceRect = grid.abcFace.offsetBy(dx: -area.minX, dy: -area.minY)
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, isUserInteractionEnabled, alpha > 0.01, self.point(inside: point, with: event) else { return nil }
        return grid.isABC(point) ? abcKey : keys[grid.index(atX: point.x)]
    }

    func cancelPresses() {
        keys.forEach { $0.cancelPress() }
        abcKey.cancelPress()
    }
}

/// A key of the bottom row, the digit row or the special characters' panels.
final class KeyView: PressableView {
    enum Style {
        case letter
        case special
        /// A digit over the columns: flat, in the band's color.
        case quiet
    }

    let cap = KeyCap()
    let label = UILabel()
    private let icon = UIImageView()
    private var image: UIImage?
    private var litImage: UIImage?
    private var down = false
    let style: Style
    var onPress: () -> Void = {}
    var onRelease: () -> Void = {}
    /// The face, in this view's coordinates (the view itself is the key's whole touch area).
    var faceRect: CGRect = .zero {
        didSet { if faceRect != oldValue { setNeedsLayout() } }
    }
    /// Shift on.
    var lit = false {
        didSet { if lit != oldValue { paint() } }
    }

    init(title: String?, symbol: String? = nil, litSymbol: String? = nil, style: Style, fontSize: CGFloat,
         weight: UIFont.Weight = .regular) {
        self.style = style
        super.init(frame: .zero)
        cap.raised = style != .quiet
        addSubview(cap)
        label.text = title
        label.font = .systemFont(ofSize: fontSize, weight: weight)
        label.textAlignment = .center
        label.textColor = .label
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        label.isUserInteractionEnabled = false
        addSubview(label)
        icon.contentMode = .center
        icon.tintColor = .label
        icon.isUserInteractionEnabled = false
        addSubview(icon)
        if let symbol {
            let config = UIImage.SymbolConfiguration(pointSize: 19, weight: .regular)
            image = UIImage(systemName: symbol, withConfiguration: config)
            litImage = litSymbol.flatMap { UIImage(systemName: $0, withConfiguration: config) }
            label.isHidden = true
        } else {
            icon.isHidden = true
        }
        isAccessibilityElement = true
        accessibilityTraits = .keyboardKey
        paint()
    }

    required init?(coder: NSCoder) { nil }

    func setTitle(_ title: String) {
        label.text = title
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        cap.frame = faceRect
        label.frame = faceRect.insetBy(dx: 3, dy: 0)
        icon.frame = faceRect
    }

    private func paint() {
        switch style {
        case .letter:
            cap.color = down ? Palette.lit : Palette.key
        case .special:
            cap.color = (down || lit) ? Palette.key : Palette.special
        case .quiet:
            cap.color = down ? Palette.lit : Palette.strip
        }
        icon.image = lit ? (litImage ?? image) : image
    }

    override func pressed(at point: CGPoint) {
        down = true
        paint()
        onPress()
    }

    override func released() {
        guard down else { return }
        down = false
        paint()
        onRelease()
    }
}

/// The bottom row: keys side by side by weight, edge to edge.
final class BottomRowView: UIView {
    let row: BottomRow
    let keys: [KeyView]
    var faceTop: CGFloat = 0 { didSet { setNeedsLayout() } }
    var faceHeight: CGFloat = 45 { didSet { setNeedsLayout() } }
    var gap: CGFloat = 6 { didSet { setNeedsLayout() } }

    init(row: BottomRow, makeKey: (BottomKey) -> KeyView) {
        self.row = row
        keys = row.keys.map(makeKey)
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        keys.forEach { addSubview($0) }
    }

    required init?(coder: NSCoder) { nil }

    func key(_ kind: BottomKey) -> KeyView? {
        row.keys.firstIndex(of: kind).map { keys[$0] }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for (slot, key) in zip(row.slots(width: bounds.width, height: bounds.height), keys) {
            key.frame = slot
            key.faceRect = CGRect(x: gap / 2, y: faceTop, width: max(0, slot.width - gap), height: faceHeight)
        }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, isUserInteractionEnabled, self.point(inside: point, with: event), !keys.isEmpty else { return nil }
        return keys[row.index(atX: point.x, width: bounds.width)]
    }

    func cancelPresses() { keys.forEach { $0.cancelPress() } }
}

/// The digit row over the whole columns (DigitRow): 1 to 9 and 0, each in its column's slot, its face as tall as the
/// band's. Every point of the band is the digit over it, out to the screen edges, down to where the columns' areas
/// begin.
final class DigitRowView: UIView {
    let keys: [KeyView]
    var grid = KeyGrid(size: .zero, faceTop: 0, faceBottom: 0, columnGap: 6, rowGap: 11) {
        didSet { if grid != oldValue { setNeedsLayout() } }
    }

    init(makeKey: (TypedKey) -> KeyView) {
        keys = DigitRow.keys.map(makeKey)
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        keys.forEach { addSubview($0) }
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        for (index, key) in keys.enumerated() {
            let slot = grid.slot(index)
            key.frame = slot
            key.faceRect = CGRect(x: grid.columnGap / 2, y: grid.faceTop, width: max(0, slot.width - grid.columnGap),
                                  height: grid.faceHeight)
        }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, isUserInteractionEnabled, self.point(inside: point, with: event), !keys.isEmpty else { return nil }
        return keys[grid.index(atX: point.x, of: keys.count)]
    }

    func cancelPresses() { keys.forEach { $0.cancelPress() } }
}

/// What the word being typed may be, in the digits' place: three slots the whole width of the band, side by side with a
/// thin line between them, as over the iPhone's own keys. The first is the word as it reads now. An option keeps its slot
/// whatever its length, and a touch is for the option under it when it went down: a finger that slides off it takes
/// nothing.
final class SuggestionsView: PressableView {
    /// The finger went down on an option (its place), lifted on it, or slid off.
    var onHold: (Int) -> Void = { _ in }
    var onTake: () -> Void = {}
    var onDrop: () -> Void = {}

    let labels: [UILabel]
    private let lines: [UIView]
    /// Lit under the option pressed.
    let light = UIView()
    /// The option pressed, nil once the finger is off it.
    private(set) var pressedSlot: Int?
    private var slot: Int?
    var layout = KeyboardLayout(width: 0, height: 0, stripShown: false) {
        didSet { setNeedsLayout() }
    }

    override init(frame: CGRect) {
        labels = (0..<TypoCorrector.suggested).map { index in
            let label = UILabel()
            label.font = .systemFont(ofSize: KeyboardLayout.suggestionFontSize)
            label.textAlignment = .center
            label.textColor = .label
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.5
            label.accessibilityTraits = .button
            label.accessibilityIdentifier = "suggestion-\(index)"
            return label
        }
        lines = labels.dropFirst().map { _ in UIView() }
        super.init(frame: frame)
        light.backgroundColor = Palette.key
        light.layer.cornerRadius = 6.5
        light.layer.cornerCurve = .continuous
        light.isHidden = true
        light.isUserInteractionEnabled = false
        addSubview(light)
        lines.forEach {
            $0.backgroundColor = .separator
            $0.isUserInteractionEnabled = false
            addSubview($0)
        }
        labels.forEach { addSubview($0) }
        show([])
    }

    required init?(coder: NSCoder) { nil }

    func show(_ words: [String]) {
        for (index, label) in labels.enumerated() {
            label.text = index < words.count ? words[index] : nil
            label.isAccessibilityElement = index < words.count
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let grid = layout.digitsGrid
        for (index, label) in labels.enumerated() {
            let slot = grid.slot(index, of: labels.count)
            label.frame = CGRect(x: slot.minX + 6, y: grid.faceTop, width: max(0, slot.width - 12), height: grid.faceHeight)
            guard index > 0 else { continue }
            let width = 1 / max(1, traitCollection.displayScale)
            lines[index - 1].frame = CGRect(x: slot.minX - width / 2, y: grid.faceTop + 5, width: width,
                                            height: max(0, grid.faceHeight - 10))
        }
        placeLight()
    }

    private func placeLight() {
        light.isHidden = pressedSlot == nil
        guard let pressedSlot else { return }
        let grid = layout.digitsGrid
        let slot = grid.slot(pressedSlot, of: labels.count)
        light.frame = CGRect(x: slot.minX + layout.columnGap / 2, y: grid.faceTop,
                             width: max(0, slot.width - layout.columnGap), height: grid.faceHeight)
    }

    override func pressed(at point: CGPoint) {
        let index = layout.digitsGrid.index(atX: point.x, of: labels.count)
        guard labels[index].text != nil else { return }
        slot = index
        pressedSlot = index
        placeLight()
        onHold(index)
    }

    override func moved(to point: CGPoint) {
        guard let slot else { return }
        pressedSlot = layout.isOnSuggestion(slot, point) ? slot : nil
        placeLight()
    }

    override func released() { finish(taking: true) }

    override func cancelled() { finish(taking: false) }

    private func finish(taking: Bool) {
        guard slot != nil else { return }
        let on = pressedSlot != nil
        slot = nil
        pressedSlot = nil
        placeLight()
        if taking, on { onTake() } else { onDrop() }
    }
}

/// The accents a held letter of the normal keyboard offers, side by side over the keys: the one under the finger is
/// marked and is typed when it lifts.
final class AccentPopup: UIView {
    /// Left to right as shown (the letter itself at the end nearest the key it came from).
    let variants: [String]
    private(set) var selected: Int
    private(set) var labels: [UILabel] = []
    let cellWidth: CGFloat
    static let inset: CGFloat = 4

    init(variants: [String], selected: Int, uppercase: Bool, cellWidth: CGFloat, height: CGFloat, fontSize: CGFloat) {
        self.variants = variants
        self.selected = selected
        self.cellWidth = cellWidth
        super.init(frame: CGRect(x: 0, y: 0, width: CGFloat(variants.count) * cellWidth + 2 * Self.inset,
                                 height: height))
        isUserInteractionEnabled = false
        backgroundColor = Palette.key
        layer.cornerRadius = 8
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.3
        layer.shadowRadius = 3
        layer.shadowOffset = CGSize(width: 0, height: 1)
        for (i, variant) in variants.enumerated() {
            let label = UILabel(frame: CGRect(x: Self.inset + CGFloat(i) * cellWidth, y: Self.inset,
                                              width: cellWidth, height: max(0, height - 2 * Self.inset)))
            label.text = uppercase ? variant.uppercased() : variant
            label.font = .systemFont(ofSize: fontSize, weight: .regular)
            label.textAlignment = .center
            label.layer.cornerRadius = 6
            label.layer.cornerCurve = .continuous
            label.clipsToBounds = true
            addSubview(label)
            labels.append(label)
        }
        isAccessibilityElement = false
        paint()
    }

    required init?(coder: NSCoder) { nil }

    /// The variant typed if the finger lifts now.
    var chosen: String { variants[selected] }

    /// The finger is at `x` (in the popup's coordinates): the cell under it, the nearest end past the edges.
    func select(atX x: CGFloat) {
        let cell = Int(((x - Self.inset) / cellWidth).rounded(.down))
        let index = min(variants.count - 1, max(0, cell))
        guard index != selected else { return }
        selected = index
        paint()
    }

    private func paint() {
        for (i, label) in labels.enumerated() {
            label.backgroundColor = i == selected ? .systemBlue : .clear
            label.textColor = i == selected ? .white : .label
        }
    }
}

/// A letter of the normal keyboard: a key of its own that types itself when lifted, as on the iPhone's own keyboard.
/// Held, it offers its accents (ExactRows.accents) over the keys; the finger slides to one and lifts to type it.
final class ExactLetterView: PressableView {
    static let holdDelay: TimeInterval = 0.4

    let letter: String
    let cap = KeyCap()
    let label = UILabel()
    var onType: (String) -> Void = { _ in }
    /// The clock of the hold (the tests move it by hand).
    var scheduler: Scheduler = MainScheduler.shared
    /// Where the accents show: the panel, so they reach over the keys around.
    weak var popupHost: UIView?
    var faceRect: CGRect = .zero {
        didSet { if faceRect != oldValue { setNeedsLayout() } }
    }
    var uppercase = false {
        didSet { if uppercase != oldValue { updateLabel() } }
    }
    var fontSize: CGFloat = 24 {
        didSet { if fontSize != oldValue { updateLabel() } }
    }
    private(set) var accents: AccentPopup?
    private var down = false
    private var hold: Scheduled?

    init(letter: String) {
        self.letter = letter
        super.init(frame: .zero)
        addSubview(cap)
        label.textAlignment = .center
        label.textColor = .label
        label.isUserInteractionEnabled = false
        addSubview(label)
        isAccessibilityElement = true
        accessibilityTraits = .keyboardKey
        accessibilityIdentifier = "exact-\(letter)"
        updateLabel()
        paint()
    }

    required init?(coder: NSCoder) { nil }

    private func updateLabel() {
        label.font = .systemFont(ofSize: fontSize, weight: .regular)
        label.text = uppercase ? letter.uppercased() : letter
        accessibilityLabel = label.text
        setNeedsLayout()
    }

    private func paint() {
        cap.color = down ? Palette.lit : Palette.key
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        cap.frame = faceRect
        // lowercase letters sit a point above the face's middle, as on the iOS keys
        label.frame = faceRect.offsetBy(dx: 0, dy: uppercase ? 0 : -1)
    }

    override func pressed(at point: CGPoint) {
        down = true
        paint()
        hold?.cancel()
        hold = nil
        guard let variants = ExactRows.accents[letter] else { return }
        hold = scheduler.after(Self.holdDelay) { [weak self] in self?.showAccents(variants) }
    }

    override func moved(to point: CGPoint) {
        guard let accents else { return }
        accents.select(atX: convert(point, to: accents).x)
    }

    override func released() { finish(typing: true) }

    override func cancelled() { finish(typing: false) }

    private func finish(typing: Bool) {
        guard down else { return }
        down = false
        paint()
        hold?.cancel()
        hold = nil
        let chosen = accents?.chosen ?? letter
        accents?.removeFromSuperview()
        accents = nil
        if typing { onType(chosen) }
    }

    /// The accents over the key: from the key rightwards with the letter itself on the key, or, where that would leave
    /// the keyboard, leftwards with the letter on the key; above the key's row if there is room, else over it.
    private func showAccents(_ variants: [String]) {
        hold = nil
        guard down, accents == nil, let host = popupHost ?? superview else { return }
        let face = convert(faceRect, to: host)
        let total = CGFloat(variants.count) * face.width + 2 * AccentPopup.inset
        let rightwards = face.minX - AccentPopup.inset + total <= host.bounds.maxX - 1
        let shown = rightwards ? variants : variants.reversed()
        let popup = AccentPopup(variants: shown, selected: rightwards ? 0 : shown.count - 1, uppercase: uppercase,
                                cellWidth: face.width, height: face.height + 2 * AccentPopup.inset,
                                fontSize: fontSize)
        let x = rightwards ? face.minX - AccentPopup.inset : face.maxX + AccentPopup.inset - total
        // the keyboard's own top, in the host's coordinates: nothing shows above it
        let top = -host.frame.minY
        let above = face.minY - popup.bounds.height - 4
        let y = above >= top + 1 ? above : face.minY - AccentPopup.inset
        popup.frame.origin = CGPoint(x: max(1, x), y: y)
        host.addSubview(popup)
        accents = popup
    }
}

/// The normal keyboard (ABC): three staggered rows of keys of their own (ExactRows), Shift beside Z and delete beside
/// M. Each key's touch area reaches halfway into the gaps around its face, and the edge keys reach the screen edges.
final class ExactPanel: UIView {
    /// Row by row, in the order of ExactRows.slots: letters, and Shift and delete in the third row.
    let rows: [[PressableView]]
    /// What each key of `rows` is.
    private let kinds: [[ExactKey]]
    var grid = KeyGrid(size: .zero, faceTop: 0, faceBottom: 0, columnGap: 6, rowGap: 11) {
        didSet { if grid != oldValue { setNeedsLayout() } }
    }
    var fontSize: CGFloat = 24 {
        didSet { letters.forEach { $0.fontSize = fontSize } }
    }
    /// Shift on: capitals shown, Shift lit.
    var uppercase = false {
        didSet {
            letters.forEach { $0.uppercase = uppercase }
            (key(.shift) as? KeyView)?.lit = uppercase
        }
    }

    init(makeKey: (ExactKey) -> PressableView) {
        kinds = (0..<3).map { row in ExactRows.slots(row: row, width: 10, gap: 0).map(\.key) }
        rows = kinds.map { $0.map(makeKey) }
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        rows.joined().forEach { addSubview($0) }
        letters.forEach { $0.popupHost = self }
    }

    required init?(coder: NSCoder) { nil }

    var letters: [ExactLetterView] { rows.joined().compactMap { $0 as? ExactLetterView } }

    /// The letter key for `letter`, if there is one.
    func key(_ letter: String) -> ExactLetterView? { key(.letter(letter)) as? ExactLetterView }

    /// The view of `kind`, if the keyboard has one.
    func key(_ kind: ExactKey) -> PressableView? {
        for (r, row) in kinds.enumerated() {
            if let i = row.firstIndex(of: kind) { return rows[r][i] }
        }
        return nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for (r, keys) in rows.enumerated() {
            let band = grid.band(r)
            let slots = ExactRows.slots(row: r, width: bounds.width, gap: grid.columnGap)
            for (slot, key) in zip(slots, keys) {
                key.frame = CGRect(x: slot.minX, y: band.lowerBound, width: slot.maxX - slot.minX,
                                   height: band.upperBound - band.lowerBound)
                let face = CGRect(x: slot.faceMinX - slot.minX, y: grid.rowTop(r) - band.lowerBound,
                                  width: max(0, slot.faceMaxX - slot.faceMinX), height: grid.rowHeight)
                if let letter = key as? ExactLetterView {
                    letter.faceRect = face
                } else if let special = key as? KeyView {
                    special.faceRect = face
                }
            }
        }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, isUserInteractionEnabled, self.point(inside: point, with: event) else { return nil }
        let r = min(rows.count - 1, grid.row(atY: point.y))
        let slots = ExactRows.slots(row: r, width: bounds.width, gap: grid.columnGap)
        let keys = rows[r]
        guard !keys.isEmpty else { return nil }
        return keys[min(keys.count - 1, ExactRows.index(atX: point.x, in: slots))]
    }

    func cancelPresses() { rows.joined().forEach { $0.cancelPress() } }

    /// Ends every press as a lift: a letter still held is typed.
    func finishPresses() { rows.joined().forEach { $0.finishPress() } }
}

/// A word of the strip (an alternative, Redigitar).
final class ChipControl: UIControl {
    let label = UILabel()
    let accent: Bool

    init(title: String, accent: Bool) {
        self.accent = accent
        super.init(frame: .zero)
        label.text = title
        label.font = .systemFont(ofSize: 16, weight: accent ? .semibold : .regular)
        label.textAlignment = .center
        label.textColor = accent ? .white : .label
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.7
        label.isUserInteractionEnabled = false
        addSubview(label)
        layer.cornerRadius = 7
        layer.cornerCurve = .continuous
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = title
        paint()
    }

    required init?(coder: NSCoder) { nil }

    var title: String { label.text ?? "" }

    func setTitle(_ title: String) {
        label.text = title
        accessibilityLabel = title
    }

    var preferredWidth: CGFloat { label.intrinsicContentSize.width.rounded(.up) + 24 }

    override var isHighlighted: Bool {
        didSet { paint() }
    }

    private func paint() {
        if accent {
            backgroundColor = isHighlighted ? Palette.accentPressed : Palette.accent
        } else {
            backgroundColor = isHighlighted ? Palette.lit : Palette.chip
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.insetBy(dx: 8, dy: 0)
    }
}

/// Above the keys, only while a word is selected: its alternatives, and Redigitar on the ten columns (on the normal
/// keyboard the letters typed already replace the word).
final class StripView: UIView {
    var onPick: (String) -> Void = { _ in }
    var onRetype: () -> Void = {}
    var faceRect: CGRect = .zero {
        didSet { if faceRect != oldValue { setNeedsLayout() } }
    }

    /// Around the chips, inside the face.
    private static let inset = CGSize(width: 4, height: 2)
    private let face = UIView()
    private let scroll = UIScrollView()
    let message = UILabel()
    let retypeChip = ChipControl(title: "Redigitar", accent: true)
    private(set) var chips: [ChipControl] = []
    private(set) var candidates: [String] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        face.backgroundColor = Palette.strip
        face.layer.cornerRadius = 9
        face.layer.cornerCurve = .continuous
        addSubview(face)
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceHorizontal = true
        scroll.delaysContentTouches = false
        face.addSubview(scroll)
        message.font = .systemFont(ofSize: 15, weight: .medium)
        message.textColor = .secondaryLabel
        message.adjustsFontSizeToFitWidth = true
        message.minimumScaleFactor = 0.7
        face.addSubview(message)
        retypeChip.accessibilityIdentifier = "alt-literal"
        retypeChip.accessibilityLabel = "Redigitar no teclado normal"
        retypeChip.addAction(UIAction { [weak self] _ in self?.onRetype() }, for: .touchUpInside)
        face.addSubview(retypeChip)
        show(.none)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ strip: KeyboardStrip) {
        chips.forEach { $0.removeFromSuperview() }
        chips = []
        candidates = []
        switch strip {
        case .none:
            message.isHidden = true
            retypeChip.isHidden = true
        case let .alternatives(word, words), let .exact(word, words):
            candidates = words
            for candidate in words {
                let chip = ChipControl(title: SelectionWord.styled(candidate, like: word.token), accent: false)
                chip.accessibilityIdentifier = "alt-\(candidate)"
                chip.addAction(UIAction { [weak self] _ in self?.onPick(candidate) }, for: .touchUpInside)
                scroll.addSubview(chip)
                chips.append(chip)
            }
            if case .exact = strip {
                message.text = "Digite a palavra exata"
                retypeChip.isHidden = true
            } else {
                message.text = "Sem alternativas"
                retypeChip.isHidden = false
            }
            message.isHidden = !words.isEmpty
        }
        scroll.contentOffset = .zero
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        face.frame = faceRect
        let inner = CGRect(origin: .zero, size: faceRect.size).insetBy(dx: Self.inset.width, dy: Self.inset.height)
        let actionWidth = retypeChip.isHidden ? 0 : min(inner.width / 2, retypeChip.preferredWidth)
        retypeChip.frame = CGRect(x: inner.maxX - actionWidth, y: inner.minY, width: actionWidth, height: inner.height)
        let rest = CGRect(x: inner.minX, y: inner.minY, width: max(0, inner.width - actionWidth - 6), height: inner.height)
        scroll.frame = rest
        message.frame = rest.insetBy(dx: 6, dy: 0)
        var x: CGFloat = 0
        for chip in chips {
            let width = chip.preferredWidth
            chip.frame = CGRect(x: x, y: 0, width: width, height: rest.height)
            x += width + 6
        }
        scroll.contentSize = CGSize(width: max(0, x - 6), height: rest.height)
    }

    /// A chip is touched over the whole height of the band, as the digits are, not only on its own face.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard self.point(inside: point, with: event) else { return nil }
        let chipsFace = faceRect.insetBy(dx: 0, dy: Self.inset.height + 0.5)
        guard !chipsFace.isNull else { return nil }
        return super.hitTest(CGPoint(x: point.x, y: min(chipsFace.maxY, max(chipsFace.minY, point.y))), with: event)
    }
}

/// A short message over the bottom row; touches go through it to the keys.
final class ToastView: UIView {
    let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(white: 0.24, alpha: 0.96) : UIColor(white: 0.12, alpha: 0.88)
        }
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.textColor = .white
        label.textAlignment = .center
        label.numberOfLines = 2
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.75
        addSubview(label)
        isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    func fit(in bounds: CGRect, centerY: CGFloat) {
        let maxWidth = max(0, bounds.width - 24)
        let size = label.sizeThatFits(CGSize(width: maxWidth - 24, height: 60))
        let width = min(maxWidth, size.width.rounded(.up) + 24)
        let height = min(60, size.height.rounded(.up) + 12)
        frame = CGRect(x: bounds.midX - width / 2, y: centerY - height / 2, width: width, height: height)
        label.frame = self.bounds.insetBy(dx: 12, dy: 6)
    }
}

/// The whole keyboard: the band (the digits over the whole columns, what the word may be while one is typed, or the strip
/// while a word is selected), the ten
/// columns and the ABC key, the normal keyboard or the special characters, the bottom row, a toast.
final class KeyboardRootView: UIView {
    let strip = StripView()
    let columns = ColumnsPanel()
    let toast = ToastView()
    /// The digits over the whole columns.
    var digits: DigitRowView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let digits { insertSubview(digits, aboveSubview: strip) }
            setNeedsLayout()
        }
    }
    /// In the digits' place while a word is typed.
    let suggestions = SuggestionsView()
    var suggesting = false {
        didSet { if suggesting != oldValue { setNeedsLayout() } }
    }
    /// The columns are whole (the PC or the iPhone reads them): the digits are wanted over them.
    var columnsWhole = false {
        didSet { if columnsWhole != oldValue { setNeedsLayout() } }
    }
    var symbols: SymbolsPanel? {
        didSet {
            oldValue?.removeFromSuperview()
            if let symbols { insertSubview(symbols, aboveSubview: columns) }
            syncPlane()
        }
    }
    /// The normal keyboard the ABC key opens.
    var exactKeys: ExactPanel? {
        didSet {
            oldValue?.removeFromSuperview()
            if let exactKeys { insertSubview(exactKeys, aboveSubview: columns) }
            syncPlane()
        }
    }
    var bottom: BottomRowView? {
        didSet {
            oldValue?.removeFromSuperview()
            if let bottom { insertSubview(bottom, belowSubview: toast) }
            setNeedsLayout()
        }
    }
    var stripShown = false {
        didSet {
            strip.isHidden = !stripShown
            if stripShown != oldValue { setNeedsLayout() }
        }
    }
    var showsSymbols = false {
        didSet { syncPlane() }
    }
    /// The normal keyboard instead of the ten columns.
    var showsExact = false {
        didSet { syncPlane() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = Palette.background
        addSubview(strip)
        addSubview(suggestions)
        addSubview(columns)
        addSubview(toast)
        strip.isHidden = true
        suggestions.isHidden = true
        syncPlane()
    }

    required init?(coder: NSCoder) { nil }

    var layout: KeyboardLayout {
        KeyboardLayout(width: bounds.width, height: bounds.height, stripShown: stripShown,
                       digits: digits != nil && columnsWhole && !columns.isHidden)
    }

    private func syncPlane() {
        let symbolsUp = showsSymbols && symbols != nil
        columns.isHidden = symbolsUp || (showsExact && exactKeys != nil)
        exactKeys?.isHidden = symbolsUp || !showsExact
        symbols?.isHidden = !symbolsUp
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let layout = self.layout
        strip.frame = layout.bandArea
        strip.faceRect = layout.bandFace.offsetBy(dx: 0, dy: -layout.bandArea.minY)
        if let digits {
            // the strip or the suggestions take their place, or the room is short, or the columns are not up: a digit held
            // lets go
            let shown = layout.digitsShown && !suggesting
            if !shown, !digits.isHidden { digits.cancelPresses() }
            digits.isHidden = !shown
            digits.frame = layout.bandArea
            digits.grid = layout.digitsGrid
        }
        let suggested = layout.digitsShown && suggesting
        if !suggested, !suggestions.isHidden { suggestions.cancelPress() }
        suggestions.isHidden = !suggested
        suggestions.frame = layout.bandArea
        suggestions.layout = layout
        columns.frame = layout.keysArea
        columns.grid = layout.keysGrid
        columns.keys.forEach { $0.fontSize = layout.letterFontSize }
        if let symbols {
            symbols.frame = layout.keysArea
            symbols.grid = layout.keysGrid
            symbols.fontSize = layout.letterFontSize
        }
        if let exactKeys {
            exactKeys.frame = layout.keysArea
            exactKeys.grid = layout.keysGrid
            exactKeys.fontSize = layout.letterFontSize
        }
        if let bottom {
            bottom.frame = layout.bottomArea
            bottom.faceTop = layout.bottomFaceTopInArea
            bottom.faceHeight = layout.keyHeight
            bottom.gap = layout.columnGap
        }
        toast.fit(in: bounds, centerY: layout.bottomFaceTop + layout.keyHeight / 2)
    }

    func cancelPresses() {
        digits?.cancelPresses()
        suggestions.cancelPress()
        columns.cancelPresses()
        exactKeys?.cancelPresses()
        symbols?.cancelPresses()
        bottom?.cancelPresses()
    }
}
