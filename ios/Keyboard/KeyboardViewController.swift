// The iPhone keyboard: the PC's ten logical columns (QAZ, WSX, EDC, RFV, TGB, YHN, UJM, IK, OL, P) as ten keys,
// each one control with its letters in a compact group in its middle, the home-row one big and the others small right
// over and under it, the digits 1 to 0 in quiet keys over them, and the ABC key under K, L and P. Online a touch
// anywhere in a column is that column's PC key, with no preference among its letters; the PC picks the word and its
// accents. Without the PC (or without Full Access), a build that carries tiny/naimer.bin keeps the whole columns and
// reads them on the iPhone itself (LocalDecoding.swift). With neither, the letters become separate keys in the same
// places and type themselves exactly (and the digits are on the 123 plane only). A digit types itself exactly, as on
// the 123 plane. ABC (or Redigitar on a selected word) brings up the normal keyboard, 26 letters of their own, until
// "10 colunas". 123 opens the iPhone's two panels of special characters over either keyboard, and ABC there goes back
// to the one it came from (SymbolsPanel.swift). Selecting a word in any app shows real PT-BR words with the same keys
// (viação ↔ viadão) or one slip of the thumb away, and Redigitar, in the digits' place; there too, while a word is typed
// on the columns, up to three readings of it (Suggestions.swift): a touch writes one, with a space. A sure slip is corrected as its
// word is closed (TypoCorrector.swift). The logic is KeyboardSession; the views are KeyViews; this wires them to iOS.
import UIKit

final class KeyboardViewController: UIInputViewController {
    /// What the keyboard talks to: the text document proxy and the PC over Tailscale, unless the tests put fakes here.
    struct Environment {
        var host: TextHost?
        var link: Link?
        var scheduler: Scheduler = MainScheduler.shared
        var fullAccess: Bool?
        var globe: Bool?
        var pcHost: String?
        var wordIndex: WordIndex?
        /// Who reads the columns (the app's choice when nil).
        var mode: KeyboardMode?
        /// The iPhone's decoder (the weights in this extension when nil) and the corrections it is given.
        var localEngine: LocalEngine?
        var profile: LocalProfile?
    }

    /// The decoder of this process, one whatever the number of keyboards iOS makes; nil without the weights. Making it
    /// only finds the file: the weights load with the first key it decodes.
    static let bundledEngine = LocalEngine.bundled(in: Bundle(for: KeyboardViewController.self), counts: bundledCounts)

    /// How often the person uses their words, if this build was given their counts (ios/scripts/add_model.py --personal).
    static let bundledCounts = PersonalWords.bundled(in: Bundle(for: KeyboardViewController.self))

    private let environment: Environment
    private(set) var session: KeyboardSession!
    let root = KeyboardRootView()
    private var heightConstraint: NSLayoutConstraint?
    private var toastWork: DispatchWorkItem?
    /// The bottom row has a globe (the phone has none of its own).
    private var globe = false

    override init(nibName nibNameOrNil: String?, bundle nibBundleOrNil: Bundle?) {
        environment = Environment()
        super.init(nibName: nibNameOrNil, bundle: nibBundleOrNil)
    }

    init(environment: Environment) {
        self.environment = environment
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        environment = Environment()
        super.init(coder: coder)
    }

    // ---- building

    override func viewDidLoad() {
        super.viewDidLoad()
        view.isMultipleTouchEnabled = true
        view.backgroundColor = Palette.background
        let height = view.heightAnchor.constraint(equalToConstant: KeyboardLayout.preferredHeight(width: view.bounds.width))
        height.priority = UILayoutPriority(999)
        height.isActive = true
        heightConstraint = height

        view.addSubview(root)

        let corrector = (environment.wordIndex ?? WordIndex.bundled(in: Bundle(for: KeyboardViewController.self)))
            .map { TypoCorrector(index: $0, personal: Self.bundledCounts.map(PersonalWords.init)) }
        let session = KeyboardSession(host: environment.host ?? ProxyHost(controller: self),
                                      link: environment.link ?? Link(),
                                      scheduler: environment.scheduler,
                                      local: environment.localEngine ?? Self.bundledEngine,
                                      profile: environment.profile ?? .shared,
                                      corrector: corrector) { token in
            corrector?.alternatives(for: token, limit: KeyboardSession.offered) ?? []
        }
        self.session = session
        session.onStrip = { [weak self] strip in self?.show(strip) }
        session.onSuggestions = { [weak self] words in self?.show(suggestions: words) }
        session.onLiteral = { [weak self] literally in self?.showLiteral(literally) }
        session.onExact = { [weak self] exactly in self?.showExact(exactly) }
        session.onShift = { [weak self] on in self?.showShift(on) }
        session.onToast = { [weak self] text, seconds in self?.showToast(text, seconds: seconds) }

        for key in root.columns.keys {
            let letters = key.letters
            let column = key.column
            key.onPress = { [weak self] row, offset in
                self?.session.press(.letter(letters[row], column: column, touch: offset))
            }
            key.onRelease = { [weak self] row in self?.session.release(.letter(letters[row], column: column)) }
        }
        root.columns.abcKey.onPress = { [weak self] in self?.session.enterExact() }
        root.digits = DigitRowView { [unowned self] key in
            self.makeSymbolKey(key, style: .quiet, fontSize: KeyboardLayout.digitFontSize, id: "digit")
        }
        root.suggestions.onHold = { [weak self] index in self?.session.holdSuggestion(index) }
        root.suggestions.onTake = { [weak self] in self?.session.takeSuggestion() }
        root.suggestions.onDrop = { [weak self] in self?.session.dropSuggestion() }
        root.symbols = SymbolsPanel { [unowned self] key in self.makePanelKey(key) }
        root.exactKeys = ExactPanel { [unowned self] key in self.makeExactKey(key) }
        root.strip.onPick = { [weak self] candidate in self?.session.pick(candidate) }
        root.strip.onRetype = { [weak self] in self?.session.retype() }
        globe = environment.globe ?? false
        render()
    }

    private func makeExactKey(_ key: ExactKey) -> PressableView {
        switch key {
        case let .letter(letter):
            let view = ExactLetterView(letter: letter)
            view.scheduler = environment.scheduler
            view.onType = { [weak self] text in
                self?.session.press(.exact(text))
                self?.session.release(.exact(text))
            }
            return view
        case .shift:
            let view = KeyView(title: nil, symbol: "shift", litSymbol: "shift.fill", style: .special, fontSize: 16)
            view.accessibilityLabel = "Shift"
            view.accessibilityIdentifier = "exact-shift"
            view.onPress = { [weak self] in self?.session.shiftDown(PCKey.leftShift) }
            view.onRelease = { [weak self] in self?.session.shiftUp(PCKey.leftShift) }
            return view
        case .delete:
            return makeDeleteKey(id: "exact-delete")
        }
    }

    private func makeDeleteKey(id: String) -> KeyView {
        let view = KeyView(title: nil, symbol: "delete.left", style: .special, fontSize: 16)
        view.accessibilityLabel = "Apagar"
        view.accessibilityIdentifier = id
        view.onPress = { [weak self] in self?.session.press(.delete) }
        view.onRelease = { [weak self] in self?.session.release(.delete) }
        return view
    }

    /// A key of the special characters' panels; the panel titles the key that turns it.
    private func makePanelKey(_ key: SymbolPanelKey) -> KeyView {
        switch key {
        case let .symbol(symbol):
            return makeSymbolKey(symbol.typed, name: symbol.name, style: .letter, fontSize: 21, id: "key")
        case .turn:
            let view = KeyView(title: "", style: .special, fontSize: 16)
            view.accessibilityIdentifier = "symbols-turn"
            view.onPress = { [weak self] in
                guard let symbols = self?.root.symbols else { return }
                symbols.page = symbols.page.other
            }
            return view
        case .delete:
            return makeDeleteKey(id: "symbols-delete")
        }
    }

    /// A key of the special characters' panels (`id` "key") or of the digit row ("digit"): it types its character
    /// exactly. VoiceOver says `name`, or the character itself.
    private func makeSymbolKey(_ key: TypedKey, name: String? = nil, style: KeyView.Style, fontSize: CGFloat,
                               id: String) -> KeyView {
        guard case let .symbol(title, _, _) = key else { preconditionFailure("not a symbol: \(key)") }
        let view = KeyView(title: title, style: style, fontSize: fontSize)
        view.accessibilityLabel = name ?? title
        view.accessibilityIdentifier = "\(id)-\(title)"
        view.onPress = { [weak self] in
            // a second tap on a suggestion just taken lands on the digit that came in its place
            guard let session = self?.session, id != "digit" || !session.tookSuggestion else { return }
            session.press(key)
        }
        view.onRelease = { [weak self] in self?.session.release(key) }
        return view
    }

    /// The bottom row of the keys showing (the ten columns', the normal keyboard's or the special characters'), if it
    /// is not up already.
    private func installBottomRow() {
        let row = BottomRow(globe: globe, exact: session.typesExactly, symbols: root.showsSymbols)
        if root.bottom?.row.keys == row.keys { return }
        root.bottom?.cancelPresses()
        root.bottom = BottomRowView(row: row) { [unowned self] kind in self.makeBottomKey(kind) }
        showPlane()
        showShift(session.shiftLit)
    }

    private func makeBottomKey(_ kind: BottomKey) -> KeyView {
        let key: KeyView
        switch kind {
        case .shiftLeft, .shiftRight:
            let code = kind == .shiftLeft ? PCKey.leftShift : PCKey.rightShift
            key = KeyView(title: nil, symbol: "shift", litSymbol: "shift.fill", style: .special, fontSize: 16)
            key.accessibilityLabel = kind == .shiftLeft ? "Shift esquerdo" : "Shift direito"
            key.accessibilityIdentifier = kind == .shiftLeft ? "key-shift-left" : "key-shift-right"
            key.onPress = { [weak self] in self?.session.shiftDown(code) }
            key.onRelease = { [weak self] in self?.session.shiftUp(code) }
        case .plane:
            key = KeyView(title: "123", style: .special, fontSize: 16)
            key.accessibilityIdentifier = "key-plane"
            key.onPress = { [weak self] in self?.togglePlane() }
        case .columns:
            key = KeyView(title: "10 colunas", style: .special, fontSize: 16)
            key.accessibilityLabel = "Voltar às 10 colunas"
            key.accessibilityIdentifier = "key-columns"
            key.onPress = { [weak self] in self?.session.leaveExact() }
        case .globe:
            key = KeyView(title: nil, symbol: "globe", style: .special, fontSize: 16)
            key.accessibilityLabel = "Mudar de teclado"
            key.accessibilityIdentifier = "key-globe"
            key.onPress = { [weak self] in self?.advanceToNextInputMode() }
        case .space:
            key = KeyView(title: "espaço", style: .letter, fontSize: 16)
            key.accessibilityLabel = "Espaço"
            key.accessibilityIdentifier = "key-space"
            key.onPress = { [weak self] in self?.session.press(.space) }
            key.onRelease = { [weak self] in self?.session.release(.space) }
        case .delete:
            key = makeDeleteKey(id: "key-delete")
        case .enter:
            key = KeyView(title: nil, symbol: "return", style: .special, fontSize: 16)
            key.accessibilityLabel = "Retorno"
            key.accessibilityIdentifier = "key-return"
            key.onPress = { [weak self] in self?.session.press(.enter) }
            key.onRelease = { [weak self] in self?.session.release(.enter) }
        }
        return key
    }

    // ---- showing state

    private func render() {
        showLiteral(session.typesLiterally)
        showExact(session.typesExactly)
        show(session.strip)
        show(suggestions: session.suggestions)
        showShift(session.shiftLit)
    }

    /// The normal keyboard (with its bottom row) or the ten columns; the special characters close either way.
    private func showExact(_ on: Bool) {
        if root.showsExact != on {
            root.cancelPresses()
            root.showsSymbols = false
            root.showsExact = on
        }
        installBottomRow()
        showPlane()
    }

    /// Separate letters (and no digit row over them), or whole columns with the digits over them.
    private func showLiteral(_ on: Bool) {
        root.columns.keys.forEach { $0.split = on }
        root.columnsWhole = !on
    }

    private func show(_ strip: KeyboardStrip) {
        root.strip.show(strip)
        root.stripShown = strip != .none
    }

    private func show(suggestions words: [String]) {
        root.suggestions.show(words)
        root.suggesting = !words.isEmpty
    }

    private func showShift(_ on: Bool) {
        root.bottom?.key(.shiftLeft)?.lit = on
        root.bottom?.key(.shiftRight)?.lit = on
        root.columns.keys.forEach { $0.uppercase = on }
        root.exactKeys?.uppercase = on
    }

    /// 123: the special characters, from the numbers. ABC there: back to the keyboard they opened over, whichever it is.
    private func togglePlane() {
        if root.showsSymbols {
            root.symbols?.cancelPresses()
        } else {
            root.digits?.cancelPresses()
            root.suggestions.finishPress()
            root.columns.cancelPresses()
            // a letter of the normal keyboard types when lifted: one still held goes in before the symbols
            root.exactKeys?.finishPresses()
            root.symbols?.page = .numbers
        }
        root.showsSymbols.toggle()
        installBottomRow()
        // the key VoiceOver was on is gone with its row
        UIAccessibility.post(notification: .layoutChanged, argument: root.bottom?.key(.plane))
    }

    /// The 123 key says where it goes: the special characters, or (ABC, as on the iPhone's own) back to the letters
    /// they opened over, the normal keyboard's or the ten columns; VoiceOver says which.
    private func showPlane() {
        guard let key = root.bottom?.key(.plane) else { return }
        if !root.showsSymbols {
            key.setTitle("123")
            key.accessibilityLabel = "Números e símbolos"
        } else {
            key.setTitle("ABC")
            key.accessibilityLabel = root.showsExact ? "Letras" : "Voltar às 10 colunas"
        }
    }

    private func showToast(_ text: String, seconds: TimeInterval) {
        toastWork?.cancel()
        root.toast.label.text = text
        root.toast.isHidden = false
        root.setNeedsLayout()
        let work = DispatchWorkItem { [weak self] in self?.root.toast.isHidden = true }
        toastWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    // ---- iOS

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        globe = environment.globe ?? needsInputModeSwitchKey
        installBottomRow()
        session.fullAccess = environment.fullAccess ?? hasFullAccess
        session.mode = environment.mode ?? .saved
        session.link.host = environment.pcHost ?? Shared.host
        session.appear()
        render()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // iOS holds back touches near the screen edges for its own gestures: the QAZ and P columns must answer at once
        view.window?.gestureRecognizers?.forEach { $0.delaysTouchesBegan = false }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        root.cancelPresses()
        session.disappear()
        toastWork?.cancel()
        root.toast.isHidden = true
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        // an extension iOS ends at its memory limit: the weights go, and load again with the next key decoded
        session?.local?.unload()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        let insets = view.safeAreaInsets
        let wanted = KeyboardLayout.preferredHeight(width: view.bounds.width - insets.left - insets.right) + insets.bottom
        if let heightConstraint, heightConstraint.constant != wanted { heightConstraint.constant = wanted }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // sideways on a phone with a notch the keyboard reaches under it: the keys stay inside the safe area
        let insets = view.safeAreaInsets
        root.frame = CGRect(x: insets.left, y: 0, width: max(0, view.bounds.width - insets.left - insets.right),
                            height: max(0, view.bounds.height - insets.bottom))
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        session?.hostChanged()
    }

    override func selectionDidChange(_ textInput: UITextInput?) {
        super.selectionDidChange(textInput)
        session?.hostChanged()
    }
}

/// The host app's field, through the text document proxy.
private final class ProxyHost: TextHost {
    private weak var controller: UIInputViewController?

    init(controller: UIInputViewController) {
        self.controller = controller
    }

    private var proxy: UITextDocumentProxy? { controller?.textDocumentProxy }

    var before: String? { proxy?.documentContextBeforeInput }
    var after: String? { proxy?.documentContextAfterInput }
    var selected: String? { proxy?.selectedText }
    var document: UUID? { proxy?.documentIdentifier }

    func insert(_ text: String) { proxy?.insertText(text) }
    func deleteBackward() { proxy?.deleteBackward() }
    func moveCursor(by offset: Int) { proxy?.adjustTextPosition(byCharacterOffset: offset) }
}
