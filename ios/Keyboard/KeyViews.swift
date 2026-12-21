// The keyboard's views. Positions come from KeyboardLayout (tested on Linux); what a key does comes from
// KeyboardSession. Every key is a PressableView: one press from touch down to lift, whatever the finger does between.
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
    static let strip = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.190, alpha: 1)
            : UIColor(red: 0.906, green: 0.914, blue: 0.929, alpha: 1)
    }
    static let chip = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.330, alpha: 1) : .white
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

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {}

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { end(ObjectIdentifier(touch)) }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { end(ObjectIdentifier(touch)) }
    }

    /// A touch went down at `point`, in this view's coordinates (what touchesBegan does; the tests call it directly).
    func begin(_ touch: AnyHashable, at point: CGPoint) {
        for step in tracker.begin(touch) {
            switch step {
            case .release: released()
            case .press: pressed(at: point)
            }
        }
    }

    func end(_ touch: AnyHashable) {
        for _ in tracker.end(touch) { released() }
    }

    /// The key is going away (plane change, keyboard hidden): a press under way ends here.
    func cancelPress() {
        for _ in tracker.cancel() { released() }
    }

    func pressed(at point: CGPoint) {}
    func released() {}
}

/// One PC key: a column of the QWERTY rows (Q A Z … P) as a single control with a single face. While the PC or the
/// iPhone's decoder reads the columns, a touch anywhere in it (between its letters, in the gaps around it) lights the
/// whole column and is the column's key, and the empty places under K, L and P show the marks the PC has on those keys
/// (, . ; and / ' side by side; with Shift < > : ? "): the column reads them like its letters, with no preference. When
/// letters type themselves (no PC and no decoder, retyping a word) its letters become separate keys in the same places,
/// the touched row picks the letter, and no mark shows: K, L and P reach the bottom.
final class ColumnKeyView: PressableView {
    let column: Int
    let letters: [String]
    /// The PC's marks of this column, one label each in `markLabels`.
    let marks: [NaimerColumns.Mark]
    /// What the touch shows and types if nothing reads the column (KeyGrid.reading); the column is what counts.
    var onPress: (String) -> Void = { _ in }
    var onRelease: (String) -> Void = { _ in }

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
    var fontSize: CGFloat = 24 {
        didSet { if fontSize != oldValue { updateLabels() } }
    }

    private(set) var caps: [KeyCap] = []
    private(set) var labels: [UILabel] = []
    private(set) var markLabels: [UILabel] = []
    /// The row of the press under way (the touched letter's row when they are separate).
    private(set) var pressedRow: Int?
    /// What the press under way showed.
    private(set) var pressedReading: String?

    /// What VoiceOver says for each mark.
    static let spokenMarks: [Character: String] = [
        ",": "vírgula", "<": "menor que", ".": "ponto", ">": "maior que", ";": "ponto e vírgula", ":": "dois-pontos",
        "/": "barra", "?": "interrogação", "'": "apóstrofo", "\"": "aspas",
    ]

    init(column: Int, letters: [String]) {
        self.column = column
        self.letters = letters
        marks = NaimerColumns.marks.filter { $0.column == column }
        super.init(frame: .zero)
        let makeLabel = { () -> UILabel in
            let label = UILabel()
            label.textAlignment = .center
            label.textColor = .label
            label.isUserInteractionEnabled = false
            return label
        }
        labels = letters.map { _ in makeLabel() }
        markLabels = marks.map { _ in makeLabel() }
        (labels + markLabels).forEach { addSubview($0) }
        syncCaps()
        isAccessibilityElement = true
        accessibilityTraits = .keyboardKey
        accessibilityIdentifier = "column-\(column)"
        updateLabels()
    }

    required init?(coder: NSCoder) { nil }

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

    private func updateLabels() {
        let font = UIFont.systemFont(ofSize: fontSize, weight: .regular)
        for (label, letter) in zip(labels, letters) {
            label.font = font
            label.text = uppercase ? letter.uppercased() : letter
        }
        for (label, mark) in zip(markLabels, marks) {
            label.font = font
            label.text = String(uppercase ? mark.shifted : mark.plain)
            label.isHidden = split
        }
        let spoken = letters.joined(separator: " ").uppercased()
        if split || marks.isEmpty {
            accessibilityLabel = spoken
        } else {
            let names = marks.map { Self.spokenMarks[uppercase ? $0.shifted : $0.plain] ?? String($0.plain) }
            accessibilityLabel = ([spoken] + names).joined(separator: ", ")
        }
        accessibilityHint = split ? nil
            : (marks.isEmpty ? "Uma tecla só: o modelo escolhe a letra"
                             : "Uma tecla só: o modelo escolhe entre as letras e os sinais")
        setNeedsLayout()
    }

    private func paint() {
        for (row, cap) in caps.enumerated() {
            let lit = split ? pressedRow == row : pressedRow != nil
            cap.color = lit ? Palette.lit : Palette.key
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        if split {
            for (row, cap) in caps.enumerated() {
                cap.frame = grid.letterFace(row: row, count: letters.count, slotWidth: width)
            }
        } else if let cap = caps.first {
            cap.frame = grid.columnFace(slotWidth: width)
        }
        let height = (fontSize * 1.35).rounded(.up)
        // lowercase letters sit a point above the row's middle, as on the iOS keys
        let lift: CGFloat = uppercase ? 0 : 1
        for (row, label) in labels.enumerated() {
            label.frame = CGRect(x: grid.columnGap / 2, y: grid.rowCenterY(row) - height / 2 - lift,
                                 width: max(0, width - grid.columnGap), height: height)
        }
        // a mark sits on the baseline of the letters of its row (like the iOS 123 keys) and is centered on its ink's
        // advance; two in one place are centered on the halves of the face a touch tells apart, close enough to read
        // as one key and never past its edges
        let face = grid.columnFace(slotWidth: width)
        for row in Set(marks.map(\.row)) {
            let indices = marks.indices.filter { marks[$0].row == row }
            let widths = indices.map { markLabels[$0].intrinsicContentSize.width.rounded(.up) }
            let widest = widths.max() ?? 0
            let spread = indices.count > 1
                ? min((widest + fontSize * 0.2) / 2, max(0, face.width / 2 - widest / 2 - 1)) : 0
            for (k, index) in indices.enumerated() {
                let center = face.midX + (indices.count > 1 ? (k == 0 ? -spread : spread) : 0)
                markLabels[index].frame = CGRect(x: center - widths[k] / 2, y: grid.rowCenterY(row) - height / 2 - lift,
                                                 width: widths[k], height: height)
            }
        }
    }

    override func pressed(at point: CGPoint) {
        let reading = grid.reading(column: column, at: point, slotWidth: bounds.width, whole: !split)
        pressedRow = min(grid.row(atY: point.y), letters.count - 1)
        pressedReading = reading
        paint()
        onPress(reading)
    }

    override func released() {
        guard let reading = pressedReading else { return }
        pressedRow = nil
        pressedReading = nil
        paint()
        onRelease(reading)
    }
}

/// The ten columns side by side, edge to edge: any point of the panel belongs to the column under it.
final class ColumnsPanel: UIView {
    let keys: [ColumnKeyView]
    var grid = KeyGrid(size: .zero, faceTop: 0, faceBottom: 0, columnGap: 6, rowGap: 11) {
        didSet { if grid != oldValue { setNeedsLayout() } }
    }

    override init(frame: CGRect) {
        keys = NaimerColumns.columnLetters.enumerated().map { ColumnKeyView(column: $0.offset, letters: $0.element) }
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        keys.forEach { addSubview($0) }
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        for (index, key) in keys.enumerated() {
            key.grid = grid
            key.frame = grid.slot(index)
        }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, isUserInteractionEnabled, alpha > 0.01, self.point(inside: point, with: event) else { return nil }
        return keys[grid.index(atX: point.x)]
    }

    func cancelPresses() { keys.forEach { $0.cancelPress() } }
}

/// A key of the bottom row or of the 123 plane.
final class KeyView: PressableView {
    enum Style {
        case letter
        case special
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

    init(title: String?, symbol: String? = nil, litSymbol: String? = nil, style: Style, fontSize: CGFloat) {
        self.style = style
        super.init(frame: .zero)
        addSubview(cap)
        label.text = title
        label.font = .systemFont(ofSize: fontSize, weight: .regular)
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

/// The 123 plane: digits, punctuation and accented letters, three rows of separate keys in the letter rows' places.
final class SymbolsPanel: UIView {
    let rows: [[KeyView]]
    var grid = KeyGrid(size: .zero, faceTop: 0, faceBottom: 0, columnGap: 6, rowGap: 11) {
        didSet { if grid != oldValue { setNeedsLayout() } }
    }

    init(keys: [[TypedKey]], makeKey: (TypedKey) -> KeyView) {
        rows = keys.map { $0.map(makeKey) }
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        rows.joined().forEach { addSubview($0) }
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        for (r, keys) in rows.enumerated() {
            let band = grid.band(r)
            let gap = keys.count > 10 ? min(grid.columnGap, 4) : grid.columnGap
            for (i, key) in keys.enumerated() {
                let slot = grid.slot(i, of: keys.count)
                key.frame = CGRect(x: slot.minX, y: band.lowerBound, width: slot.width,
                                   height: band.upperBound - band.lowerBound)
                key.faceRect = CGRect(x: gap / 2, y: grid.rowTop(r) - band.lowerBound, width: max(0, slot.width - gap),
                                      height: grid.rowHeight)
            }
        }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, isUserInteractionEnabled, self.point(inside: point, with: event) else { return nil }
        let keys = rows[min(rows.count - 1, grid.row(atY: point.y))]
        guard !keys.isEmpty else { return nil }
        return keys[grid.index(atX: point.x, of: keys.count)]
    }

    func cancelPresses() { rows.joined().forEach { $0.cancelPress() } }
}

/// A word of the strip (an alternative, Redigitar, Cancelar, Concluir).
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

/// Above the keys, only while a word is selected: its alternatives and Redigitar; while it is retyped, what to do and
/// a way out.
final class StripView: UIView {
    var onPick: (String) -> Void = { _ in }
    var onRetype: () -> Void = {}
    var onEnd: () -> Void = {}
    var faceRect: CGRect = .zero {
        didSet { if faceRect != oldValue { setNeedsLayout() } }
    }

    private let face = UIView()
    private let scroll = UIScrollView()
    let message = UILabel()
    let retypeChip = ChipControl(title: "Redigitar", accent: true)
    let endChip = ChipControl(title: "Cancelar", accent: true)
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
        retypeChip.accessibilityLabel = "Redigitar literalmente"
        retypeChip.addAction(UIAction { [weak self] _ in self?.onRetype() }, for: .touchUpInside)
        face.addSubview(retypeChip)
        endChip.accessibilityIdentifier = "literal-end"
        endChip.addAction(UIAction { [weak self] _ in self?.onEnd() }, for: .touchUpInside)
        face.addSubview(endChip)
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
            endChip.isHidden = true
        case let .alternatives(word, words):
            candidates = words
            for candidate in words {
                let chip = ChipControl(title: SelectionWord.styled(candidate, like: word.token), accent: false)
                chip.accessibilityIdentifier = "alt-\(candidate)"
                chip.addAction(UIAction { [weak self] _ in self?.onPick(candidate) }, for: .touchUpInside)
                scroll.addSubview(chip)
                chips.append(chip)
            }
            message.text = "Sem alternativas"
            message.isHidden = !words.isEmpty
            retypeChip.isHidden = false
            endChip.isHidden = true
        case let .retyping(armed):
            message.text = armed ? "Digite a palavra exata" : "Letras exatas: espaço conclui"
            message.isHidden = false
            retypeChip.isHidden = true
            endChip.setTitle(armed ? "Cancelar" : "Concluir")
            endChip.isHidden = false
        }
        scroll.contentOffset = .zero
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        face.frame = faceRect
        let inner = CGRect(origin: .zero, size: faceRect.size).insetBy(dx: 4, dy: 4)
        let action = retypeChip.isHidden ? endChip : retypeChip
        let actionWidth = action.isHidden ? 0 : min(inner.width / 2, action.preferredWidth)
        let actionFrame = CGRect(x: inner.maxX - actionWidth, y: inner.minY, width: actionWidth, height: inner.height)
        retypeChip.frame = actionFrame
        endChip.frame = actionFrame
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

/// The whole keyboard: strip (while a word is selected), the ten columns or the 123 plane, the bottom row, a toast.
final class KeyboardRootView: UIView {
    let strip = StripView()
    let columns = ColumnsPanel()
    let toast = ToastView()
    var symbols: SymbolsPanel? {
        didSet {
            oldValue?.removeFromSuperview()
            if let symbols { insertSubview(symbols, aboveSubview: columns) }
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

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = Palette.background
        addSubview(strip)
        addSubview(columns)
        addSubview(toast)
        strip.isHidden = true
        syncPlane()
    }

    required init?(coder: NSCoder) { nil }

    var layout: KeyboardLayout {
        KeyboardLayout(width: bounds.width, height: bounds.height, stripShown: stripShown)
    }

    private func syncPlane() {
        columns.isHidden = showsSymbols && symbols != nil
        symbols?.isHidden = !showsSymbols
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let layout = self.layout
        strip.frame = layout.stripArea
        strip.faceRect = layout.stripFace.offsetBy(dx: 0, dy: -layout.stripArea.minY)
        columns.frame = layout.keysArea
        columns.grid = layout.keysGrid
        for key in columns.keys { key.fontSize = layout.letterFontSize }
        symbols?.frame = layout.keysArea
        symbols?.grid = layout.keysGrid
        if let bottom {
            bottom.frame = layout.bottomArea
            bottom.faceTop = layout.bottomFaceTopInArea
            bottom.faceHeight = layout.keyHeight
            bottom.gap = layout.columnGap
        }
        toast.fit(in: bounds, centerY: layout.bottomFaceTop + layout.keyHeight / 2)
    }

    func cancelPresses() {
        columns.cancelPresses()
        symbols?.cancelPresses()
        bottom?.cancelPresses()
    }
}
