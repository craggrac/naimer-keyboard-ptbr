// The iPhone keyboard: a familiar three-row QWERTY layout whose letters are the PC's ten logical columns
// (QAZ, WSX, EDC, RFV, TGB, YHN, UJM, IK, OL, P). Online, every letter of a column sends the same PC key event, with
// no preference among the letters; the PC model chooses the word and its accents. Offline (or in the explicit literal
// mode) the same keys type their own letters literally. Selecting a word in any host app shows real PT-BR words with
// the same column signature (from the local index built from decoder/lang/pt), only while the selection lasts;
// tapping one replaces only the selection. Pending PC answers and late posts are cancelled and the PC is resynchronised
// with break + above whenever the host text moves or another field/selection takes over.
import UIKit

private let leftShift: UInt16 = 56
private let rightShift: UInt16 = 60
private let spaceCode: UInt16 = 49
private let returnCode: UInt16 = 36
private let deleteCode: UInt16 = 51

private let digitKeys: [(title: String, code: UInt16)] = [
    ("1", 18), ("2", 19), ("3", 20), ("4", 21), ("5", 23),
    ("6", 22), ("7", 26), ("8", 28), ("9", 25), ("0", 29),
]

// character, Mac key code (nil: typed here and ends the PC line), whether Shift is part of the character
private let symbolKeys: [(title: String, code: UInt16?, shift: Bool)] = [
    (",", 43, false), (".", 47, false), ("?", 44, true), ("!", 18, true),
    ("-", 27, false), ("/", 44, false), (":", nil, false), (";", nil, false),
    ("(", 25, true), (")", 29, true), ("@", 19, true), ("\"", 39, true), ("'", 39, false),
]

private enum KeyboardPalette {
    static let background = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1)
            : UIColor(red: 0.82, green: 0.835, blue: 0.86, alpha: 1)
    }
    static let overlay = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.16, green: 0.16, blue: 0.17, alpha: 0.98)
            : UIColor(red: 0.93, green: 0.94, blue: 0.96, alpha: 0.98)
    }
}

final class KeyView: UIView {
    var onDown: () -> Void = {}
    var onUp: () -> Void = {}
    let label = UILabel()
    private let icon = UIImageView()
    private let face = UIView()
    private var pressed = false
    var dark = false { didSet { paint() } }
    var lit = false { didSet { paint() } }

    init(_ text: String, size: CGFloat = 22, weight: UIFont.Weight = .regular, dark: Bool = false, symbol: String? = nil) {
        super.init(frame: .zero)
        self.dark = dark
        isMultipleTouchEnabled = true
        face.isUserInteractionEnabled = false
        face.layer.cornerRadius = 5.5
        face.layer.cornerCurve = .continuous
        face.layer.shadowColor = UIColor.black.cgColor
        face.layer.shadowOpacity = 0.28
        face.layer.shadowRadius = 0
        face.layer.shadowOffset = CGSize(width: 0, height: 1)
        face.translatesAutoresizingMaskIntoConstraints = false
        addSubview(face)
        label.font = .systemFont(ofSize: size, weight: weight)
        label.text = text
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.55
        label.isUserInteractionEnabled = false
        label.translatesAutoresizingMaskIntoConstraints = false
        face.addSubview(label)
        icon.contentMode = .scaleAspectFit
        icon.isUserInteractionEnabled = false
        icon.tintColor = .label
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.isHidden = true
        face.addSubview(icon)
        if let symbol,
           let image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .medium)) {
            icon.image = image.withRenderingMode(.alwaysTemplate)
            icon.isHidden = false
            label.isHidden = true
        }
        NSLayoutConstraint.activate([
            face.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2.5),
            face.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2.5),
            face.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            face.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
            label.centerXAnchor.constraint(equalTo: face.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: face.centerYAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: face.leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(lessThanOrEqualTo: face.trailingAnchor, constant: -2),
            icon.centerXAnchor.constraint(equalTo: face.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: face.centerYAnchor),
            icon.widthAnchor.constraint(lessThanOrEqualToConstant: 26),
            icon.heightAnchor.constraint(lessThanOrEqualToConstant: 24),
        ])
        paint()
    }

    required init?(coder: NSCoder) { nil }

    private func paint() {
        let on = pressed || lit
        let special = dark
        face.backgroundColor = UIColor { traits in
            let night = traits.userInterfaceStyle == .dark
            if night {
                if special { return on ? UIColor(white: 0.45, alpha: 1) : UIColor(white: 0.26, alpha: 1) }
                return on ? UIColor(white: 0.50, alpha: 1) : UIColor(white: 0.37, alpha: 1)
            }
            if special { return on ? UIColor(white: 0.62, alpha: 1) : UIColor(white: 0.69, alpha: 1) }
            return on ? UIColor(white: 0.78, alpha: 1) : UIColor.white
        }
        label.textColor = on ? UIColor.white : UIColor.label
        icon.tintColor = on ? UIColor.white : UIColor.label
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard !pressed else { return }
        pressed = true
        paint()
        onDown()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { release() }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { release() }

    private func release() {
        guard pressed else { return }
        pressed = false
        paint()
        onUp()
    }
}

final class KeyRowView: UIView {
    struct Item {
        let view: UIView
        let weight: CGFloat
    }

    private var items: [Item] = []
    private let gap: CGFloat
    private let leftFraction: CGFloat
    private let rightFraction: CGFloat

    init(items: [Item], leftFraction: CGFloat = 0, rightFraction: CGFloat = 0, gap: CGFloat = 4) {
        self.items = items
        self.leftFraction = leftFraction
        self.rightFraction = rightFraction
        self.gap = gap
        super.init(frame: .zero)
        for item in items {
            item.view.translatesAutoresizingMaskIntoConstraints = true
            addSubview(item.view)
        }
    }

    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        let height = bounds.height
        guard width > 0, !items.isEmpty else { return }
        let left = width * leftFraction
        let right = width * rightFraction
        let totalGap = gap * CGFloat(max(0, items.count - 1))
        let usable = max(0, width - left - right - totalGap)
        let totalWeight = items.reduce(CGFloat(0)) { $0 + max(0, $1.weight) }
        guard totalWeight > 0 else { return }
        let scale = usable / totalWeight
        var x = left
        for item in items {
            let w = max(0, item.weight) * scale
            item.view.frame = CGRect(x: x, y: 0, width: w, height: height)
            x += w + gap
        }
    }
}

final class KeyboardViewController: UIInputViewController {
    private enum Own {
        case text(String)
        case delete
    }

    private struct Pending {
        let own: Own
        let literal: Own
        let timeout: DispatchWorkItem
        let epoch: Int
        let document: UUID?
    }

    private struct ShownSelection {
        let full: String
        let word: SelectionWord
    }

    private struct ArmedLiteral {
        let shown: ShownSelection
        let document: UUID?
        let before: String?
        let after: String?
    }

    private let link = Link()
    private lazy var wordIndex: WordIndex? = WordIndex.bundled()

    private let rowsStack = UIStackView()
    private let bottomContainer = UIView()
    private var bottomRow: KeyRowView?
    private let altOverlay = UIView()
    private let altScroll = UIScrollView()
    private let altStack = UIStackView()
    private let retypeButton = UIButton(type: .system)
    private let literalBadge = UIButton(type: .system)
    private var rowsBottomDefault: NSLayoutConstraint?
    private var rowsBottomWithStrip: NSLayoutConstraint?
    private let toastView = UIView()
    private let toastLabel = UILabel()

    private var shiftKeys: [UInt16: KeyView] = [:]
    private var symbols = false
    private var nextID = 0
    private var pending: [Int: Pending] = [:]
    private var shiftsHeld: Set<UInt16> = []
    private var shiftAlone = false
    private var oneShot = false
    private var pcShiftSent: Set<UInt16> = []
    private var pcDown: [UInt16: Int] = [:]
    private var repeatTimer: Timer?
    private var toastWork: DispatchWorkItem?
    private var toastText: String = ""
    private var lastFailureToast = false
    private var wasReady = false

    private var selectionPresent = false
    private var selectionFull = ""
    private var selectionContext: ShownSelection?
    private var armedSelection: ArmedLiteral?
    private var literalMode = false
    private var literalPCBroken = false
    private var stateEpoch = 0
    private var expectedBefore: String?
    private var expectedAfter: String?
    private var expectedDocument: UUID?
    private var compositionBaseBefore: String?
    private var lastLocalEdit: TimeInterval = 0
    private var applying = false
    private var acceptPosts = false

    private var proxy: UITextDocumentProxy { textDocumentProxy }
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private var onlineReady: Bool { link.connected && link.modelReady }
    private var shiftActive: Bool { !shiftsHeld.isEmpty || oneShot }

    // ---- layout

    override func viewDidLoad() {
        super.viewDidLoad()
        view.isMultipleTouchEnabled = true
        view.backgroundColor = KeyboardPalette.background

        let h = view.heightAnchor.constraint(equalToConstant: 252)
        h.priority = UILayoutPriority(999)
        h.isActive = true

        rowsStack.axis = .vertical
        rowsStack.distribution = .fillEqually
        rowsStack.spacing = 5
        rowsStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(rowsStack)

        bottomContainer.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bottomContainer)

        rowsBottomDefault = rowsStack.bottomAnchor.constraint(equalTo: bottomContainer.topAnchor, constant: -6)
        NSLayoutConstraint.activate([
            rowsStack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 3),
            rowsStack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -3),
            rowsStack.topAnchor.constraint(equalTo: view.topAnchor, constant: 4),
            bottomContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 3),
            bottomContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -3),
            bottomContainer.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -4),
            bottomContainer.heightAnchor.constraint(equalToConstant: 44),
            rowsBottomDefault!,
        ])

        setupAlternativesOverlay()
        rowsBottomWithStrip = rowsStack.bottomAnchor.constraint(equalTo: altOverlay.topAnchor, constant: -4)
        setupLiteralBadge()
        setupToast()
        updateKeyboardStrip()
        rebuildKeys()

        link.onState = { [weak self] state in self?.linkChanged(state) }
        link.onMessage = { [weak self] message in self?.message(message) }
    }

    private func makeRow(_ items: [KeyRowView.Item], left: CGFloat = 0, right: CGFloat = 0, gap: CGFloat = 4) -> KeyRowView {
        KeyRowView(items: items, leftFraction: left, rightFraction: right, gap: gap)
    }

    private func makeShiftKey(_ code: UInt16, accessibility: String) -> KeyView {
        let key = KeyView("⇧", size: 21, weight: .medium, dark: true, symbol: "shift")
        key.accessibilityLabel = accessibility
        key.accessibilityIdentifier = code == leftShift ? "key-shift-left" : "key-shift-right"
        key.onDown = { [weak self] in self?.shiftDown(code) }
        key.onUp = { [weak self] in self?.shiftUp(code) }
        shiftKeys[code] = key
        return key
    }

    private func makeBackspaceKey() -> KeyView {
        let back = KeyView("⌫", size: 21, weight: .medium, dark: true, symbol: "delete.left")
        back.accessibilityLabel = "Apagar"
        back.accessibilityIdentifier = "key-delete"
        back.onDown = { [weak self] in self?.backDown() }
        back.onUp = { [weak self] in self?.backUp() }
        return back
    }

    private func makeLetterKey(_ letter: String, column: Int) -> KeyView {
        let key = KeyView(letter, size: 23, weight: .regular)
        key.accessibilityIdentifier = "key-\(letter)"
        key.accessibilityLabel = letter.uppercased()
        key.onDown = { [weak self] in self?.letterDown(letter, column: column) }
        key.onUp = { [weak self] in self?.handleUp(NaimerColumns.pcCodes[column]) }
        return key
    }

    private func buildLetterRows() -> [KeyRowView] {
        shiftKeys.removeAll()
        var rows: [KeyRowView] = []
        for (rowIndex, letters) in NaimerColumns.letterRows.enumerated() {
            var items: [KeyRowView.Item] = []
            if rowIndex == 2 {
                items.append(KeyRowView.Item(view: makeShiftKey(leftShift, accessibility: "Shift esquerdo"), weight: 1.5))
            }
            for pair in letters {
                items.append(KeyRowView.Item(view: makeLetterKey(pair.letter, column: pair.column), weight: 1))
            }
            if rowIndex == 2 {
                items.append(KeyRowView.Item(view: makeBackspaceKey(), weight: 1.5))
            }
            let inset: CGFloat = rowIndex == 1 ? 0.05 : 0
            rows.append(makeRow(items, left: inset, right: inset))
        }
        return rows
    }

    private func buildSymbolRows() -> [KeyRowView] {
        shiftKeys.removeAll()
        var rows: [KeyRowView] = []

        let digits = digitKeys.map { item -> KeyRowView.Item in
            let key = KeyView(item.title, size: 20, weight: .regular)
            key.accessibilityIdentifier = "key-\(item.title)"
            key.accessibilityLabel = item.title
            key.onDown = { [weak self] in self?.symbolDown(item.title, code: item.code, shift: false) }
            key.onUp = { [weak self] in self?.handleUp(item.code) }
            return KeyRowView.Item(view: key, weight: 1)
        }
        rows.append(makeRow(digits))

        let marks = symbolKeys.map { item -> KeyRowView.Item in
            let key = KeyView(item.title, size: 19, weight: .regular)
            key.accessibilityIdentifier = "key-symbol-\(item.title)"
            key.accessibilityLabel = item.title
            key.onDown = { [weak self] in self?.symbolDown(item.title, code: item.code, shift: item.shift) }
            key.onUp = { [weak self] in
                if let code = item.code { self?.handleUp(code) }
            }
            return KeyRowView.Item(view: key, weight: 1)
        }
        rows.append(makeRow(marks, gap: 3))

        let accents = NaimerColumns.accentedLetters.map { item -> KeyRowView.Item in
            let key = KeyView(item.letter, size: 19, weight: .regular)
            key.accessibilityIdentifier = "key-accent-\(item.letter)"
            key.accessibilityLabel = item.letter.uppercased()
            key.onDown = { [weak self] in self?.letterDown(item.letter, column: item.column) }
            key.onUp = { [weak self] in self?.handleUp(NaimerColumns.pcCodes[item.column]) }
            return KeyRowView.Item(view: key, weight: 1)
        }
        rows.append(makeRow(accents, gap: 3))
        return rows
    }

    private func makeBottomRow() -> KeyRowView {
        var items: [KeyRowView.Item] = []
        let toggle = KeyView(symbols ? "abc" : "123", size: 16, weight: .medium, dark: true)
        toggle.accessibilityIdentifier = "key-plane"
        toggle.accessibilityLabel = symbols ? "Letras" : "Números e símbolos"
        toggle.onDown = { [weak self] in self?.toggleSymbols() }
        items.append(KeyRowView.Item(view: toggle, weight: 1.25))

        if needsInputModeSwitchKey {
            let globe = KeyView("🌐", size: 19, weight: .regular, dark: true)
            globe.accessibilityIdentifier = "key-globe"
            globe.accessibilityLabel = "Mudar de teclado"
            globe.onDown = { [weak self] in self?.advanceToNextInputMode() }
            items.append(KeyRowView.Item(view: globe, weight: 0.9))
        }

        if symbols {
            items.append(KeyRowView.Item(view: makeBackspaceKey(), weight: 1.0))
        } else {
            items.append(KeyRowView.Item(view: makeShiftKey(rightShift, accessibility: "Shift direito"), weight: 0.9))
        }

        let space = KeyView("espaço", size: 16, weight: .regular)
        space.accessibilityIdentifier = "key-space"
        space.accessibilityLabel = "Espaço"
        space.onDown = { [weak self] in self?.spaceDown() }
        space.onUp = { [weak self] in self?.handleUp(spaceCode) }
        items.append(KeyRowView.Item(view: space, weight: symbols ? 4.4 : 4.0))

        let ret = KeyView("⏎", size: 20, weight: .medium, dark: true, symbol: "return")
        ret.accessibilityIdentifier = "key-return"
        ret.accessibilityLabel = "Retorno"
        ret.onDown = { [weak self] in self?.returnDown() }
        ret.onUp = { [weak self] in self?.handleUp(returnCode) }
        items.append(KeyRowView.Item(view: ret, weight: 1.8))
        return makeRow(items)
    }

    private func rebuildKeys() {
        rowsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let rows = symbols ? buildSymbolRows() : buildLetterRows()
        for row in rows { rowsStack.addArrangedSubview(row) }
        bottomRow?.removeFromSuperview()
        let bottom = makeBottomRow()
        bottom.translatesAutoresizingMaskIntoConstraints = false
        bottomContainer.addSubview(bottom)
        NSLayoutConstraint.activate([
            bottom.leadingAnchor.constraint(equalTo: bottomContainer.leadingAnchor),
            bottom.trailingAnchor.constraint(equalTo: bottomContainer.trailingAnchor),
            bottom.topAnchor.constraint(equalTo: bottomContainer.topAnchor),
            bottom.bottomAnchor.constraint(equalTo: bottomContainer.bottomAnchor),
        ])
        bottomRow = bottom
        paintShifts()
    }

    private func setupAlternativesOverlay() {
        altOverlay.translatesAutoresizingMaskIntoConstraints = false
        altOverlay.backgroundColor = KeyboardPalette.overlay
        altOverlay.layer.cornerRadius = 9
        altOverlay.layer.cornerCurve = .continuous
        altOverlay.layer.shadowColor = UIColor.black.cgColor
        altOverlay.layer.shadowOpacity = 0.22
        altOverlay.layer.shadowRadius = 5
        altOverlay.layer.shadowOffset = CGSize(width: 0, height: 2)
        altOverlay.isHidden = true
        view.addSubview(altOverlay)

        altScroll.translatesAutoresizingMaskIntoConstraints = false
        altScroll.showsHorizontalScrollIndicator = false
        altScroll.alwaysBounceHorizontal = true
        altOverlay.addSubview(altScroll)

        altStack.axis = .horizontal
        altStack.spacing = 6
        altStack.alignment = .center
        altStack.translatesAutoresizingMaskIntoConstraints = false
        altScroll.addSubview(altStack)

        retypeButton.translatesAutoresizingMaskIntoConstraints = false
        retypeButton.setTitle("Redigitar", for: .normal)
        retypeButton.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
        retypeButton.setTitleColor(.white, for: .normal)
        retypeButton.backgroundColor = UIColor.systemOrange
        retypeButton.layer.cornerRadius = 7
        retypeButton.contentEdgeInsets = UIEdgeInsets(top: 0, left: 11, bottom: 0, right: 11)
        retypeButton.accessibilityIdentifier = "alt-literal"
        retypeButton.accessibilityLabel = "Redigitar literalmente"
        retypeButton.addAction(UIAction { [weak self] _ in self?.beginLiteralRetyping() }, for: .touchUpInside)
        altOverlay.addSubview(retypeButton)

        NSLayoutConstraint.activate([
            altOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            altOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -4),
            altOverlay.bottomAnchor.constraint(equalTo: bottomContainer.topAnchor, constant: -4),
            altOverlay.heightAnchor.constraint(equalToConstant: 42),
            altScroll.leadingAnchor.constraint(equalTo: altOverlay.leadingAnchor, constant: 4),
            altScroll.trailingAnchor.constraint(equalTo: retypeButton.leadingAnchor, constant: -6),
            altScroll.topAnchor.constraint(equalTo: altOverlay.topAnchor, constant: 4),
            altScroll.bottomAnchor.constraint(equalTo: altOverlay.bottomAnchor, constant: -4),
            altStack.leadingAnchor.constraint(equalTo: altScroll.contentLayoutGuide.leadingAnchor),
            altStack.trailingAnchor.constraint(equalTo: altScroll.contentLayoutGuide.trailingAnchor),
            altStack.topAnchor.constraint(equalTo: altScroll.contentLayoutGuide.topAnchor),
            altStack.bottomAnchor.constraint(equalTo: altScroll.contentLayoutGuide.bottomAnchor),
            altStack.heightAnchor.constraint(equalTo: altScroll.frameLayoutGuide.heightAnchor),
            retypeButton.trailingAnchor.constraint(equalTo: altOverlay.trailingAnchor, constant: -4),
            retypeButton.centerYAnchor.constraint(equalTo: altOverlay.centerYAnchor),
            retypeButton.heightAnchor.constraint(equalToConstant: 32),
        ])
    }

    private func setupLiteralBadge() {
        literalBadge.translatesAutoresizingMaskIntoConstraints = false
        literalBadge.setTitle("literal ✕", for: .normal)
        literalBadge.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        literalBadge.setTitleColor(.white, for: .normal)
        literalBadge.backgroundColor = UIColor.systemOrange
        literalBadge.layer.cornerRadius = 9
        literalBadge.contentEdgeInsets = UIEdgeInsets(top: 3, left: 9, bottom: 3, right: 9)
        literalBadge.accessibilityIdentifier = "literal-badge"
        literalBadge.accessibilityLabel = "Sair do modo literal"
        literalBadge.addAction(UIAction { [weak self] _ in self?.exitLiteralMode() }, for: .touchUpInside)
        literalBadge.isHidden = true
        view.addSubview(literalBadge)
        NSLayoutConstraint.activate([
            literalBadge.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            literalBadge.bottomAnchor.constraint(equalTo: bottomContainer.topAnchor, constant: -8),
            literalBadge.heightAnchor.constraint(equalToConstant: 28),
        ])
    }

    private func updateKeyboardStrip() {
        guard let rowsBottomDefault, let rowsBottomWithStrip else { return }
        let shown = !altOverlay.isHidden || !literalBadge.isHidden
        rowsBottomDefault.isActive = !shown
        rowsBottomWithStrip.isActive = shown
    }

    private func setupToast() {
        toastView.translatesAutoresizingMaskIntoConstraints = false
        toastView.backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(white: 0.18, alpha: 0.96) : UIColor(white: 0.12, alpha: 0.86)
        }
        toastView.layer.cornerRadius = 10
        toastView.isUserInteractionEnabled = false
        toastView.isHidden = true
        view.addSubview(toastView)

        toastLabel.translatesAutoresizingMaskIntoConstraints = false
        toastLabel.font = .systemFont(ofSize: 13, weight: .medium)
        toastLabel.textColor = .white
        toastLabel.textAlignment = .center
        toastLabel.numberOfLines = 2
        toastLabel.adjustsFontSizeToFitWidth = true
        toastLabel.minimumScaleFactor = 0.75
        toastView.addSubview(toastLabel)

        NSLayoutConstraint.activate([
            toastView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            toastView.topAnchor.constraint(equalTo: view.topAnchor, constant: 7),
            toastView.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -24),
            toastLabel.leadingAnchor.constraint(equalTo: toastView.leadingAnchor, constant: 12),
            toastLabel.trailingAnchor.constraint(equalTo: toastView.trailingAnchor, constant: -12),
            toastLabel.topAnchor.constraint(equalTo: toastView.topAnchor, constant: 6),
            toastLabel.bottomAnchor.constraint(equalTo: toastView.bottomAnchor, constant: -6),
        ])
    }

    private func showToast(_ text: String, seconds: Double = 2.5) {
        toastWork?.cancel()
        toastText = text
        toastLabel.text = text
        toastView.isHidden = false
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.toastText == text else { return }
            self.toastView.isHidden = true
        }
        toastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    // ---- showing up

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        stateEpoch += 1
        cancelPending(applyFallback: false)
        selectionPresent = false
        selectionFull = ""
        selectionContext = nil
        hideAlternatives()
        armedSelection = nil
        literalMode = false
        literalPCBroken = false
        updateLiteralBadge()
        expectedBefore = proxy.documentContextBeforeInput ?? ""
        expectedAfter = proxy.documentContextAfterInput ?? ""
        expectedDocument = proxy.documentIdentifier
        compositionBaseBefore = expectedBefore
        acceptPosts = false
        lastFailureToast = false
        wasReady = false
        if hasFullAccess {
            link.host = Shared.host
            link.start()
        } else {
            showToast("Sem Acesso Total: modo literal, sem PC", seconds: 3)
        }
        refreshSelectionFromHost()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        backUp()
        releaseHeldShifts()
        cancelPending(applyFallback: false)
        selectionPresent = false
        selectionFull = ""
        selectionContext = nil
        hideAlternatives()
        armedSelection = nil
        literalMode = false
        literalPCBroken = false
        updateLiteralBadge()
        toastWork?.cancel()
        toastView.isHidden = true
        link.stop()
    }

    private func linkChanged(_ state: Link.State) {
        switch state {
        case .connecting:
            break
        case let .ready(ready):
            if ready {
                lastFailureToast = false
                if !wasReady {
                    wasReady = true
                    showToast("PC conectado", seconds: 1.4)
                }
                cancelPending(applyFallback: false)
                stateEpoch += 1
                acceptPosts = false
                if literalMode {
                    literalPCBroken = true
                    link.send(["t": "break", "why": "key"])
                } else if (proxy.selectedText ?? "").isEmpty {
                    sendAbove()
                }
            } else {
                wasReady = false
                if link.pcKeys26 {
                    showToast("O PC está com 26 teclas: 3 toques no Alt direito dele voltam a 10", seconds: 3)
                } else {
                    showToast("PC conectado, carregando o modelo…", seconds: 2)
                }
            }
        case let .failed(why):
            wasReady = false
            flushPendingLocally(resync: false)
            if !lastFailureToast {
                lastFailureToast = true
                if link.host.isEmpty {
                    showToast("Abra o app Naimer e informe o PC; digitando literal", seconds: 3)
                } else if hasFullAccess {
                    showToast("Sem PC: modo literal (\(why))", seconds: 2.5)
                }
            }
        }
    }

    private func message(_ m: [String: Any]) {
        if let post = m["post"] as? [Any], post.count == 2 {
            applyPost(d: (post[0] as? NSNumber)?.intValue ?? 0, text: post[1] as? String ?? "")
        } else if let id = (m["id"] as? NSNumber)?.intValue, let way = m["way"] as? String {
            answer(id: id, way: way, d: (m["d"] as? NSNumber)?.intValue ?? 0,
                   text: m["text"] as? String ?? "", then: m["then"] as? Bool ?? false)
        }
    }

    // ---- host state and resynchronisation

    private func captureExpected() {
        expectedBefore = proxy.documentContextBeforeInput ?? ""
        expectedAfter = proxy.documentContextAfterInput ?? ""
        expectedDocument = proxy.documentIdentifier
    }

    private func verifyContext() -> Bool {
        guard selectionContext == nil, (proxy.selectedText ?? "").isEmpty else { return false }
        guard proxy.documentIdentifier == expectedDocument else { return false }
        let before = proxy.documentContextBeforeInput ?? ""
        let after = proxy.documentContextAfterInput ?? ""
        if let expectedBefore, expectedBefore != before { return false }
        if let expectedAfter, expectedAfter != after { return false }
        return true
    }

    private func sendAbove() {
        guard link.connected else { return }
        let before = proxy.documentContextBeforeInput ?? ""
        let after = proxy.documentContextAfterInput ?? ""
        link.send(["t": "above", "before": before, "after": after])
        expectedBefore = before
        expectedAfter = after
        expectedDocument = proxy.documentIdentifier
        compositionBaseBefore = before
    }

    private func cancelPending(applyFallback: Bool) {
        let ids = pending.keys.sorted()
        let items = ids.compactMap { pending.removeValue(forKey: $0) }
        for item in items { item.timeout.cancel() }
        guard applyFallback, !items.isEmpty, !literalMode, armedSelection == nil, verifyContext() else { return }
        let current = items.filter { $0.epoch == stateEpoch && $0.document == proxy.documentIdentifier }
        guard !current.isEmpty else { return }
        applying = true
        for item in current {
            switch item.literal {
            case let .text(text): if !text.isEmpty { proxy.insertText(text) }
            case .delete: proxy.deleteBackward()
            }
        }
        applying = false
        noteLocalEdit()
    }

    private func flushPendingLocally(resync: Bool) {
        let hadPending = !pending.isEmpty
        cancelPending(applyFallback: true)
        if resync || hadPending {
            stateEpoch += 1
            acceptPosts = false
            if link.connected {
                link.send(["t": "break", "why": "mouse"])
                sendAbove()
            }
        }
    }

    /// The host text or cursor moved without us: drop every pending answer and resynchronise the PC.
    private func externalChange() {
        cancelPending(applyFallback: false)
        stateEpoch += 1
        acceptPosts = false
        if literalMode {
            armedSelection = nil
            literalMode = false
            literalPCBroken = false
            updateLiteralBadge()
        }
        if link.connected {
            link.send(["t": "break", "why": "mouse"])
            sendAbove()
        } else {
            captureExpected()
            compositionBaseBefore = proxy.documentContextBeforeInput ?? ""
        }
    }

    private func textMaybeMoved() {
        let before = proxy.documentContextBeforeInput ?? ""
        let after = proxy.documentContextAfterInput ?? ""
        if before == expectedBefore, after == expectedAfter, proxy.documentIdentifier == expectedDocument { return }
        externalChange()
    }

    private func noteLocalEdit() {
        lastLocalEdit = now
        captureExpected()
        reconcileCompositionBase()
        let stamp = lastLocalEdit
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            guard let self, self.lastLocalEdit == stamp, !self.applying else { return }
            if (self.proxy.selectedText ?? "").isEmpty { self.captureExpected() }
        }
    }

    private func performLocal(_ own: Own) {
        applying = true
        switch own {
        case let .text(text): if !text.isEmpty { proxy.insertText(text) }
        case .delete: proxy.deleteBackward()
        }
        applying = false
        noteLocalEdit()
    }

    private func reconcileCompositionBase() {
        let before = proxy.documentContextBeforeInput ?? ""
        guard let base = compositionBaseBefore else {
            compositionBaseBefore = before
            return
        }
        if before.hasPrefix(base) { return }
        compositionBaseBefore = before
    }

    @discardableResult
    private func replaceLocal(_ d: Int, _ text: String) -> Bool {
        guard d >= 0 else { return false }
        if d > 0 {
            let before = proxy.documentContextBeforeInput ?? ""
            guard let base = compositionBaseBefore, before.hasPrefix(base),
                  d <= before.count - base.count else { return false }
        }
        applying = true
        for _ in 0..<d { proxy.deleteBackward() }
        if !text.isEmpty { proxy.insertText(text) }
        applying = false
        noteLocalEdit()
        return true
    }

    // ---- host callbacks: selection, external edits, other fields

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        guard !applying else { return }
        if now - lastLocalEdit < 0.15 { return }
        if !(proxy.selectedText ?? "").isEmpty {
            refreshSelectionFromHost()
            return
        }
        if selectionPresent || selectionContext != nil {
            selectionEnded()
            return
        }
        textMaybeMoved()
    }

    override func selectionDidChange(_ textInput: UITextInput?) {
        super.selectionDidChange(textInput)
        guard !applying else { return }
        let selected = proxy.selectedText ?? ""
        if !selected.isEmpty {
            if selectionPresent && selectionFull == selected {
                if let armed = armedSelection, !selectionStillMatches(armed) {
                    cancelLiteralArm(restoreAlternatives: true)
                }
                return
            }
            startSelection(selected)
            return
        }
        if selectionPresent || selectionContext != nil {
            selectionEnded()
            return
        }
        if now - lastLocalEdit >= 0.15 { textMaybeMoved() }
    }

    private func refreshSelectionFromHost() {
        let selected = proxy.selectedText ?? ""
        if !selected.isEmpty {
            if selectionPresent && selectionFull == selected {
                if let armed = armedSelection, !selectionStillMatches(armed) {
                    cancelLiteralArm(restoreAlternatives: true)
                }
                return
            }
            startSelection(selected)
        } else if selectionPresent || selectionContext != nil {
            selectionEnded()
        }
    }

    private func selectionStillMatches(_ armed: ArmedLiteral) -> Bool {
        (proxy.selectedText ?? "") == armed.shown.full &&
            proxy.documentIdentifier == armed.document &&
            proxy.documentContextBeforeInput == armed.before &&
            proxy.documentContextAfterInput == armed.after
    }

    private func startSelection(_ selected: String) {
        if armedSelection != nil { cancelLiteralArm() }
        selectionPresent = true
        selectionFull = selected
        cancelPending(applyFallback: false)
        stateEpoch += 1
        acceptPosts = false
        if literalMode {
            literalMode = false
            literalPCBroken = false
            updateLiteralBadge()
        }
        if link.connected { link.send(["t": "break", "why": "mouse"]) }
        guard let word = SelectionWord.parse(selected) else {
            selectionContext = nil
            hideAlternatives()
            return
        }
        selectionContext = ShownSelection(full: selected, word: word)
        let candidates = wordIndex?.alternatives(for: word.token, limit: 8) ?? []
        showAlternatives(word: word, candidates: candidates)
    }

    private func selectionEnded() {
        if armedSelection != nil { cancelLiteralArm() }
        selectionPresent = false
        selectionFull = ""
        selectionContext = nil
        hideAlternatives()
        cancelPending(applyFallback: false)
        stateEpoch += 1
        acceptPosts = false
        if link.connected {
            link.send(["t": "break", "why": "mouse"])
            sendAbove()
        } else {
            captureExpected()
            compositionBaseBefore = proxy.documentContextBeforeInput ?? ""
        }
    }

    private func showAlternatives(word: SelectionWord, candidates: [String]) {
        altStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if candidates.isEmpty {
            let none = UILabel()
            none.text = "Sem alternativas"
            none.font = .systemFont(ofSize: 14, weight: .medium)
            none.textColor = .secondaryLabel
            altStack.addArrangedSubview(none)
        }
        for candidate in candidates {
            let styled = SelectionWord.styled(candidate, like: word.token)
            let chip = makeChip(styled)
            chip.accessibilityIdentifier = "alt-\(candidate)"
            chip.addAction(UIAction { [weak self] _ in self?.replaceSelection(with: candidate) }, for: .touchUpInside)
            altStack.addArrangedSubview(chip)
        }
        altOverlay.isHidden = false
        updateKeyboardStrip()
    }

    private func hideAlternatives() {
        altOverlay.isHidden = true
        altStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        updateKeyboardStrip()
    }

    private func makeChip(_ title: String, emphasized: Bool = false) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 16, weight: emphasized ? .semibold : .regular)
        button.setTitleColor(emphasized ? UIColor.white : UIColor.label, for: .normal)
        button.backgroundColor = emphasized
            ? UIColor.systemOrange
            : UIColor { traits in traits.userInterfaceStyle == .dark
                ? UIColor(white: 0.31, alpha: 1) : UIColor.white }
        button.layer.cornerRadius = 7
        button.contentEdgeInsets = UIEdgeInsets(top: 0, left: 11, bottom: 0, right: 11)
        button.heightAnchor.constraint(equalToConstant: 32).isActive = true
        return button
    }

    private func replaceSelection(with candidate: String) {
        guard let shown = selectionContext else { return }
        let current = proxy.selectedText ?? ""
        guard current == shown.full else {
            refreshSelectionFromHost()
            return
        }
        let styled = SelectionWord.styled(candidate, like: shown.word.token)
        let replacement = shown.word.prefix + styled + shown.word.suffix
        armedSelection = nil
        cancelPending(applyFallback: false)
        stateEpoch += 1
        acceptPosts = false
        applying = true
        // insertText replaces exactly the host's current selection; nothing outside it is touched.
        proxy.insertText(replacement)
        applying = false
        selectionPresent = false
        selectionFull = ""
        selectionContext = nil
        hideAlternatives()
        noteLocalEdit()
        if link.connected {
            link.send(["t": "break", "why": "mouse"])
            sendAbove()
        }
    }

    private func beginLiteralRetyping() {
        guard let shown = selectionContext else { return }
        let current = proxy.selectedText ?? ""
        guard current == shown.full else {
            refreshSelectionFromHost()
            return
        }
        cancelPending(applyFallback: false)
        stateEpoch += 1
        acceptPosts = false
        armedSelection = ArmedLiteral(shown: shown, document: proxy.documentIdentifier,
                                      before: proxy.documentContextBeforeInput,
                                      after: proxy.documentContextAfterInput)
        literalMode = true
        literalPCBroken = false
        updateLiteralBadge()
        hideAlternatives()
        showToast("Modo literal: digite a primeira letra", seconds: 2.2)
        if link.connected {
            link.send(["t": "break", "why": "key"])
            literalPCBroken = true
        }
    }

    private func cancelLiteralArm(restoreAlternatives: Bool = false) {
        guard let armed = armedSelection else { return }
        armedSelection = nil
        literalMode = false
        literalPCBroken = false
        updateLiteralBadge()
        if restoreAlternatives, let shown = selectionContext,
           (proxy.selectedText ?? "") == armed.shown.full {
            let candidates = wordIndex?.alternatives(for: shown.word.token, limit: 8) ?? []
            showAlternatives(word: shown.word, candidates: candidates)
        }
    }

    private func replaceSelectionWithFirstLiteral(_ literal: String, armed: ArmedLiteral) -> Bool {
        guard selectionContext?.full == armed.shown.full, selectionStillMatches(armed) else {
            cancelLiteralArm(restoreAlternatives: true)
            return false
        }
        cancelPending(applyFallback: false)
        stateEpoch += 1
        acceptPosts = false
        armedSelection = nil
        applying = true
        let word = armed.shown.word
        proxy.insertText(word.replacingToken(with: literal))
        let back = word.cursorOffsetBeforeSuffix
        if back > 0 {
            proxy.adjustTextPosition(byCharacterOffset: -back)
        }
        applying = false
        selectionPresent = false
        selectionFull = ""
        selectionContext = nil
        hideAlternatives()
        noteLocalEdit()
        return true
    }

    private func updateLiteralBadge() {
        literalBadge.isHidden = !literalMode
        if literalMode {
            view.bringSubviewToFront(literalBadge)
        }
        updateKeyboardStrip()
    }

    private func exitLiteralMode() {
        guard literalMode else { return }
        if armedSelection != nil {
            cancelLiteralArm(restoreAlternatives: true)
            return
        }
        literalMode = false
        literalPCBroken = false
        updateLiteralBadge()
        cancelPending(applyFallback: false)
        stateEpoch += 1
        acceptPosts = false
        if link.connected {
            link.send(["t": "break", "why": "mouse"])
            sendAbove()
        } else {
            captureExpected()
            compositionBaseBefore = proxy.documentContextBeforeInput ?? ""
        }
    }

    // ---- keys

    private func beginKeyPress() {
        shiftAlone = false
    }

    private func consumeOneShot() {
        if oneShot {
            oneShot = false
            paintShifts()
        }
    }

    private func sendOnlineKey(code: UInt16, mods: Int, own: Own, literal: Own? = nil, rep: Bool = false) {
        guard onlineReady, !literalMode else { return }
        nextID += 1
        let id = nextID
        let epoch = stateEpoch
        let work = DispatchWorkItem { [weak self] in self?.timedOut(id) }
        pending[id] = Pending(own: own, literal: literal ?? own, timeout: work, epoch: epoch,
                              document: proxy.documentIdentifier)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
        if !rep { pcDown[code, default: 0] += 1 }
        link.send(["t": "key", "id": id, "code": Int(code), "mods": mods, "rep": rep, "time": now])
    }

    private func handleUp(_ code: UInt16) {
        guard let count = pcDown[code], count > 0 else { return }
        if count == 1 { pcDown.removeValue(forKey: code) } else { pcDown[code] = count - 1 }
        link.send(["t": "up", "code": Int(code), "time": now])
    }

    /// A letter key (or an accented key from the symbols plane): online every letter of a column sends the same
    /// event; offline or in literal mode it types the letter itself.
    private func letterDown(_ letter: String, column: Int) {
        beginKeyPress()
        let shifted = shiftActive
        consumeOneShot()
        let literal = shifted ? letter.uppercased() : letter
        if let armed = armedSelection {
            _ = replaceSelectionWithFirstLiteral(literal, armed: armed)
            return
        }
        if onlineReady && !literalMode {
            let fallback = NaimerColumns.homeChars[column]
            let own = shifted ? (fallback == ";" ? ":" : fallback.uppercased()) : fallback
            sendOnlineKey(code: NaimerColumns.pcCodes[column], mods: shifted ? 1 : 0, own: .text(own),
                          literal: .text(literal))
            return
        }
        if literalMode && link.connected && !literalPCBroken {
            link.send(["t": "break", "why": "key"])
            literalPCBroken = true
        }
        performLocal(.text(literal))
    }

    private func symbolDown(_ literal: String, code: UInt16?, shift: Bool) {
        beginKeyPress()
        let shifted = shiftActive
        consumeOneShot()
        if armedSelection != nil {
            cancelLiteralArm(restoreAlternatives: true)
            return
        }
        if code == nil {
            insertLiteralSymbol(literal)
            return
        }
        guard let code else { return }
        if onlineReady && !literalMode {
            let mods = (shift || shifted) ? 1 : 0
            sendOnlineKey(code: code, mods: mods, own: .text(literal))
            return
        }
        if literalMode && link.connected && !literalPCBroken {
            link.send(["t": "break", "why": "key"])
            literalPCBroken = true
        }
        performLocal(.text(literal))
    }

    private func insertLiteralSymbol(_ literal: String) {
        if literalMode {
            if link.connected && !literalPCBroken {
                link.send(["t": "break", "why": "key"])
                literalPCBroken = true
            }
            performLocal(.text(literal))
            return
        }
        cancelPending(applyFallback: false)
        stateEpoch += 1
        acceptPosts = false
        if onlineReady {
            link.send(["t": "break", "why": "key"])
            performLocal(.text(literal))
            sendAbove()
        } else {
            performLocal(.text(literal))
        }
    }

    private func spaceDown() {
        beginKeyPress()
        let shifted = shiftActive
        consumeOneShot()
        if armedSelection != nil {
            cancelLiteralArm(restoreAlternatives: true)
            return
        }
        if literalMode || !onlineReady {
            if literalMode && link.connected && !literalPCBroken {
                link.send(["t": "break", "why": "key"])
                literalPCBroken = true
            }
            performLocal(.text(" "))
            if literalMode { exitLiteralMode() }
            return
        }
        sendOnlineKey(code: spaceCode, mods: shifted ? 1 : 0, own: .text(" "))
    }

    private func returnDown() {
        beginKeyPress()
        let shifted = shiftActive
        consumeOneShot()
        if armedSelection != nil {
            cancelLiteralArm(restoreAlternatives: true)
            return
        }
        if literalMode || !onlineReady {
            if literalMode && link.connected && !literalPCBroken {
                link.send(["t": "break", "why": "key"])
                literalPCBroken = true
            }
            performLocal(.text("\n"))
            if literalMode { exitLiteralMode() }
            return
        }
        sendOnlineKey(code: returnCode, mods: shifted ? 1 : 0, own: .text("\n"))
    }

    private func deleteDown(rep: Bool = false) {
        var shifted = false
        if !rep {
            beginKeyPress()
            shifted = shiftActive
            consumeOneShot()
        }
        if !rep && armedSelection != nil {
            cancelLiteralArm(restoreAlternatives: true)
            return
        }
        if literalMode || !onlineReady {
            if literalMode && link.connected && !literalPCBroken {
                link.send(["t": "break", "why": "key"])
                literalPCBroken = true
            }
            performLocal(.delete)
            return
        }
        sendOnlineKey(code: deleteCode, mods: shifted ? 1 : 0, own: .delete, rep: rep)
    }

    private func backDown() {
        deleteDown()
        repeatTimer?.invalidate()
        repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
            self?.repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
                self?.deleteDown(rep: true)
            }
        }
    }

    private func backUp() {
        guard repeatTimer != nil else { return }
        repeatTimer?.invalidate()
        repeatTimer = nil
        handleUp(deleteCode)
    }

    private func shiftDown(_ code: UInt16) {
        shiftsHeld.insert(code)
        shiftAlone = shiftsHeld.count == 1
        if onlineReady && !literalMode {
            link.send(["t": "shift", "code": Int(code), "down": true, "time": now])
            pcShiftSent.insert(code)
        }
        paintShifts()
    }

    private func shiftUp(_ code: UInt16) {
        let alone = shiftAlone && shiftsHeld.count == 1
        shiftsHeld.remove(code)
        shiftAlone = false
        if pcShiftSent.remove(code) != nil {
            link.send(["t": "shift", "code": Int(code), "down": false, "time": now])
        }
        if alone { oneShot.toggle() }
        paintShifts()
    }

    private func releaseHeldShifts() {
        for code in shiftsHeld {
            if pcShiftSent.remove(code) != nil {
                link.send(["t": "shift", "code": Int(code), "down": false, "time": now])
            }
        }
        shiftsHeld.removeAll()
        shiftAlone = false
        paintShifts()
    }

    private func paintShifts() {
        for (code, key) in shiftKeys {
            key.lit = shiftsHeld.contains(code) || oneShot
        }
    }

    private func toggleSymbols() {
        releaseHeldShifts()
        symbols.toggle()
        rebuildKeys()
        view.layoutIfNeeded()
    }

    // ---- answers from the PC

    private func timedOut(_ id: Int) {
        guard pending[id] != nil else { return }
        flushPendingLocally(resync: true)
    }

    private func answer(id: Int, way: String, d: Int, text: String, then: Bool) {
        guard let pendingItem = pending[id] else { return }
        guard pendingItem.epoch == stateEpoch, pendingItem.document == proxy.documentIdentifier,
              link.connected, !literalMode, selectionContext == nil,
              (proxy.selectedText ?? "").isEmpty else {
            pending.removeValue(forKey: id)?.timeout.cancel()
            return
        }
        guard verifyContext() else {
            pending.removeValue(forKey: id)?.timeout.cancel()
            externalChange()
            return
        }
        pending.removeValue(forKey: id)?.timeout.cancel()
        switch way {
        case "pass":
            acceptPosts = true
            performLocal(pendingItem.own)
        case "edit":
            guard replaceLocal(d, text) else {
                externalChange()
                return
            }
            acceptPosts = true
            if then { performLocal(pendingItem.own) }
        default:
            acceptPosts = true
        }
    }

    private func applyPost(d: Int, text: String) {
        guard link.connected, !literalMode, selectionContext == nil,
              (proxy.selectedText ?? "").isEmpty, acceptPosts else { return }
        guard verifyContext() else {
            externalChange()
            return
        }
        if d <= 0 && text.isEmpty { return }
        guard replaceLocal(d, text) else {
            externalChange()
            return
        }
    }
}
