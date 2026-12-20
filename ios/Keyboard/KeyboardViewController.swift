// The keyboard: ten keys, one per column of the U.S. layout, as the home row on the PC. Each key goes to naimer-keyboard
// on the PC (Shared/Link.swift), which answers it as it answers its own keys: type the key's own character, nothing, or
// change the text before the cursor; later changes come on their own. The two Shift keys do what both Shift keys do on
// the PC: left then right changes the last word, right then left the whole line, holding both while typing an earlier
// word's keys picks it again. Holding a key types its own letter.
import UIKit

private let homeCodes: [UInt16] = [0, 1, 2, 3, 5, 4, 38, 40, 37, 41]
private let columns: [UInt16: String] = [0: "qaz", 1: "wsx", 2: "edc", 3: "rfv", 5: "tgb", 4: "yhn", 38: "ujm",
                                         40: "ik,", 37: "ol.", 41: "p;"]
private let ownChar: [UInt16: String] = [0: "a", 1: "s", 2: "d", 3: "f", 5: "g", 4: "h", 38: "j", 40: "k", 37: "l",
                                         41: ";"]
private let digits: [(String, UInt16)] = [("1", 18), ("2", 19), ("3", 20), ("4", 21), ("5", 23), ("6", 22), ("7", 26),
                                          ("8", 28), ("9", 25), ("0", 29)]
// (character, Mac key code, with Shift); nil code: the PC has it on a home-row key, so it is typed here and ends the line
private let marks: [(String, UInt16?, Bool)] = [("-", 27, false), ("/", 44, false), (":", nil, false), (";", nil, false),
                                                ("(", 25, true), (")", 29, true), ("!", 18, true), ("@", 19, true),
                                                ("\"", 39, true), ("'", 39, false)]
private let leftShift: UInt16 = 56
private let rightShift: UInt16 = 60

final class KeyView: UIView {
    var onDown: () -> Void = {}
    var onUp: () -> Void = {}
    let label = UILabel()
    private let face = UIView()
    private var pressed = false
    var lit = false { didSet { paint() } }
    var dark = false { didSet { paint() } }

    init(_ text: NSAttributedString) {
        super.init(frame: .zero)
        face.isUserInteractionEnabled = false
        face.layer.cornerRadius = 6
        face.layer.shadowColor = UIColor.black.cgColor
        face.layer.shadowOpacity = 0.25
        face.layer.shadowRadius = 0
        face.layer.shadowOffset = CGSize(width: 0, height: 1)
        face.translatesAutoresizingMaskIntoConstraints = false
        addSubview(face)
        label.attributedText = text
        label.numberOfLines = 0
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.5
        label.translatesAutoresizingMaskIntoConstraints = false
        face.addSubview(label)
        NSLayoutConstraint.activate([
            face.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2.5),
            face.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2.5),
            face.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            face.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
            label.centerXAnchor.constraint(equalTo: face.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: face.centerYAnchor),
            label.widthAnchor.constraint(lessThanOrEqualTo: face.widthAnchor, constant: -2),
        ])
        paint()
    }

    convenience init(_ title: String, size: CGFloat = 20) {
        self.init(NSAttributedString(string: title, attributes: [.font: UIFont.systemFont(ofSize: size)]))
    }

    required init?(coder: NSCoder) { nil }

    private func paint() {
        let on = pressed || lit
        face.backgroundColor = UIColor { t in
            let night = t.userInterfaceStyle == .dark
            if on { return night ? UIColor(white: 0.55, alpha: 1) : UIColor(white: 0.72, alpha: 1) }
            if self.dark { return night ? UIColor(white: 0.25, alpha: 1) : UIColor(white: 0.68, alpha: 1) }
            return night ? UIColor(white: 0.42, alpha: 1) : .white
        }
        label.textColor = .label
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

final class KeyboardViewController: UIInputViewController {
    private enum Own {
        case text(String)
        case delete
    }

    private struct Pending {
        let own: Own
        let timeout: DispatchWorkItem
    }

    private let link = Link()
    private let status = UILabel()
    private let area = UIStackView()
    private var shiftKeys: [UInt16: KeyView] = [:]
    private var symbols = false
    private var nextID = 0
    private var pending: [Int: Pending] = [:]
    private var shiftsHeld: Set<UInt16> = []
    private var shiftAlone = false
    private var oneShot = false
    private var lastChange: TimeInterval = 0
    private var expected: String?
    private var repeatTimer: Timer?
    private var note: String?

    private var proxy: UITextDocumentProxy { textDocumentProxy }
    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    // ---- layout

    override func viewDidLoad() {
        super.viewDidLoad()
        view.isMultipleTouchEnabled = true
        let h = view.heightAnchor.constraint(equalToConstant: 262)
        h.priority = UILayoutPriority(999)
        h.isActive = true

        status.font = .systemFont(ofSize: 12)
        status.textColor = .secondaryLabel
        status.textAlignment = .center
        status.adjustsFontSizeToFitWidth = true
        status.minimumScaleFactor = 0.7

        area.axis = .vertical
        area.distribution = .fillEqually

        let shiftL = shiftKey(leftShift)
        let shiftR = shiftKey(rightShift)
        let sym = KeyView("123", size: 16)
        sym.dark = true
        sym.onDown = { [weak self] in self?.toggleSymbols(sym) }
        let space = KeyView("espaço", size: 16)
        space.onDown = { [weak self] in self?.key(49, own: .text(" ")) }
        space.onUp = { [weak self] in self?.up(49) }
        let back = KeyView("⌫", size: 22)
        back.dark = true
        back.onDown = { [weak self] in self?.backDown() }
        back.onUp = { [weak self] in self?.backUp() }
        let row2 = row([shiftL, sym, space, back, shiftR], widths: [0.15, 0.13, 0.42, 0.15, 0.15])

        var row3Keys: [UIView] = []
        var row3Widths: [CGFloat] = []
        if needsInputModeSwitchKey {
            let globe = UIButton(type: .system)
            globe.setTitle("🌐", for: .normal)
            globe.titleLabel?.font = .systemFont(ofSize: 20)
            globe.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
            row3Keys.append(globe)
            row3Widths.append(0.13)
        }
        for (ch, code, shift) in [(",", UInt16(43), false), (".", UInt16(47), false), ("?", UInt16(44), true)] {
            let k = KeyView(ch, size: 22)
            k.onDown = { [weak self] in self?.key(code, own: .text(ch), shift: shift) }
            k.onUp = { [weak self] in self?.up(code) }
            row3Keys.append(k)
            row3Widths.append(0.18)
        }
        let ret = KeyView("⏎", size: 20)
        ret.dark = true
        ret.onDown = { [weak self] in self?.key(36, own: .text("\n")) }
        ret.onUp = { [weak self] in self?.up(36) }
        row3Keys.append(ret)
        row3Widths.append(1 - row3Widths.reduce(0, +))
        let row3 = row(row3Keys, widths: row3Widths)

        let main = UIStackView(arrangedSubviews: [status, area, row2, row3])
        main.axis = .vertical
        main.spacing = 0
        main.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(main)
        NSLayoutConstraint.activate([
            main.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 2),
            main.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -2),
            main.topAnchor.constraint(equalTo: view.topAnchor, constant: 2),
            main.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -2),
            status.heightAnchor.constraint(equalToConstant: 20),
            area.heightAnchor.constraint(equalToConstant: 112),
            row2.heightAnchor.constraint(equalToConstant: 58),
        ])
        fillArea()

        link.onState = { [weak self] _ in self?.showStatus() }
        link.onMessage = { [weak self] m in self?.message(m) }
    }

    private func row(_ keys: [UIView], widths: [CGFloat]) -> UIView {
        let r = UIView()
        var last: UIView?
        for (k, w) in zip(keys, widths) {
            k.translatesAutoresizingMaskIntoConstraints = false
            r.addSubview(k)
            NSLayoutConstraint.activate([
                k.topAnchor.constraint(equalTo: r.topAnchor),
                k.bottomAnchor.constraint(equalTo: r.bottomAnchor),
                k.widthAnchor.constraint(equalTo: r.widthAnchor, multiplier: w),
                k.leadingAnchor.constraint(equalTo: last?.trailingAnchor ?? r.leadingAnchor),
            ])
            last = k
        }
        return r
    }

    private func shiftKey(_ code: UInt16) -> KeyView {
        let k = KeyView("⇧", size: 22)
        k.dark = true
        k.onDown = { [weak self] in self?.shiftDown(code) }
        k.onUp = { [weak self] in self?.shiftUp(code) }
        shiftKeys[code] = k
        return k
    }

    private func homeLabel(_ code: UInt16) -> NSAttributedString {
        let col = Array(columns[code] ?? "")
        let s = NSMutableAttributedString()
        let small: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 13), .foregroundColor: UIColor.secondaryLabel]
        let big: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 24, weight: .medium)]
        if col.count >= 1 { s.append(NSAttributedString(string: String(col[0]) + "\n", attributes: small)) }
        if col.count >= 2 { s.append(NSAttributedString(string: String(col[1]), attributes: big)) }
        if col.count >= 3 { s.append(NSAttributedString(string: "\n" + String(col[2]), attributes: small)) }
        return s
    }

    private func fillArea() {
        area.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if symbols {
            let ds: [UIView] = digits.map { d in
                let k = KeyView(d.0, size: 20)
                k.onDown = { [weak self] in self?.key(d.1, own: .text(d.0)) }
                k.onUp = { [weak self] in self?.up(d.1) }
                return k
            }
            let ms: [UIView] = marks.map { m in
                let k = KeyView(m.0, size: 20)
                if let code = m.1 {
                    k.onDown = { [weak self] in self?.key(code, own: .text(m.0), shift: m.2) }
                    k.onUp = { [weak self] in self?.up(code) }
                } else {
                    k.onDown = { [weak self] in self?.local(m.0) }
                }
                return k
            }
            area.addArrangedSubview(row(ds, widths: Array(repeating: 0.1, count: 10)))
            area.addArrangedSubview(row(ms, widths: Array(repeating: 0.1, count: 10)))
        } else {
            let ks: [UIView] = homeCodes.map { code in
                let k = KeyView(homeLabel(code))
                k.onDown = { [weak self] in self?.key(code, own: .text(ownChar[code] ?? ""), home: true) }
                k.onUp = { [weak self] in self?.up(code) }
                return k
            }
            area.addArrangedSubview(row(ks, widths: Array(repeating: 0.1, count: 10)))
        }
    }

    private func toggleSymbols(_ k: KeyView) {
        symbols.toggle()
        k.label.text = symbols ? "abc" : "123"
        fillArea()
    }

    // ---- showing up

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        expected = nil
        if hasFullAccess {
            link.host = Shared.host
            link.start()
        }
        showStatus()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        backUp()
        for p in pending.values { p.timeout.cancel() }
        pending = [:]
        link.stop()
    }

    private func showStatus() {
        if !hasFullAccess {
            status.text = "Ligue o Acesso Total: Ajustes › Geral › Teclado › Teclados › Naimer"
        } else if let n = note {
            status.text = n
        } else if link.connected {
            status.text = link.modelReady ? "● PC conectado"
                : link.pcKeys26 ? "O PC está com 26 teclas: 3 toques no Alt direito dele voltam a 10"
                : "PC conectado, carregando o modelo…"
        } else if link.host.isEmpty {
            status.text = "Abra o app Naimer e coloque o endereço do PC"
        } else {
            status.text = "procurando o PC (Tailscale ligado?)"
        }
        status.textColor = link.connected && link.modelReady ? .systemGreen : .secondaryLabel
    }

    private func flash(_ text: String) {
        note = text
        showStatus()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in
            guard let self, self.note == text else { return }
            self.note = nil
            self.showStatus()
        }
    }

    // ---- keys

    private var mods: Int { (!shiftsHeld.isEmpty || oneShot) ? 1 : 0 }

    private func key(_ code: UInt16, own: Own, shift: Bool = false, home: Bool = false, rep: Bool = false) {
        var m = mods
        if shift { m |= 1 }
        shiftAlone = false
        var mine = own
        if m & 1 != 0, case let .text(t) = own, !shift {
            mine = .text(t == ";" ? ":" : t.uppercased())
        }
        if oneShot && !rep {
            oneShot = false
            paintShifts()
        }
        guard link.connected, link.modelReady else {
            if home {
                flash(link.connected ? "o modelo ainda está carregando no PC" : "sem o PC: toque 🌐 para trocar de teclado")
            } else {
                perform(mine)
            }
            return
        }
        nextID += 1
        let id = nextID
        let w = DispatchWorkItem { [weak self] in self?.answer(id, way: "pass", d: 0, text: "", then: false) }
        pending[id] = Pending(own: mine, timeout: w)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: w)
        link.send(["t": "key", "id": id, "code": Int(code), "mods": m, "rep": rep, "time": now])
    }

    private func up(_ code: UInt16) {
        link.send(["t": "up", "code": Int(code), "time": now])
    }

    // a character the PC has on a home-row key: typed here, the line ends there
    private func local(_ s: String) {
        link.send(["t": "break", "why": "key"])
        perform(.text(s))
    }

    private func backDown() {
        key(51, own: .delete)
        repeatTimer?.invalidate()
        repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
            self?.repeatTimer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
                self?.key(51, own: .delete, rep: true)
            }
        }
    }

    private func backUp() {
        guard repeatTimer != nil else { return }
        repeatTimer?.invalidate()
        repeatTimer = nil
        up(51)
    }

    private func shiftDown(_ code: UInt16) {
        shiftsHeld.insert(code)
        shiftAlone = shiftsHeld.count == 1
        link.send(["t": "shift", "code": Int(code), "down": true, "time": now])
        paintShifts()
    }

    private func shiftUp(_ code: UInt16) {
        let alone = shiftAlone && shiftsHeld.count == 1
        shiftsHeld.remove(code)
        shiftAlone = false
        link.send(["t": "shift", "code": Int(code), "down": false, "time": now])
        // one Shift tapped by itself: the next key is a capital
        if alone { oneShot.toggle() }
        paintShifts()
    }

    private func paintShifts() {
        for (code, k) in shiftKeys { k.lit = shiftsHeld.contains(code) || oneShot }
    }

    // ---- answers

    private func message(_ m: [String: Any]) {
        if let post = m["post"] as? [Any], post.count == 2 {
            replace((post[0] as? NSNumber)?.intValue ?? 0, post[1] as? String ?? "")
        } else if let id = (m["id"] as? NSNumber)?.intValue, let way = m["way"] as? String {
            answer(id, way: way, d: (m["d"] as? NSNumber)?.intValue ?? 0, text: m["text"] as? String ?? "",
                   then: m["then"] as? Bool ?? false)
        } else if m["ready"] != nil {
            showStatus()
            if link.modelReady { sendAbove() }
        }
    }

    private func answer(_ id: Int, way: String, d: Int, text: String, then: Bool) {
        guard let p = pending.removeValue(forKey: id) else { return }
        p.timeout.cancel()
        switch way {
        case "pass":
            perform(p.own)
        case "edit":
            replace(d, text)
            if then { perform(p.own) }
        default:
            break
        }
    }

    private func perform(_ own: Own) {
        switch own {
        case let .text(t): if !t.isEmpty { proxy.insertText(t) }
        case .delete: proxy.deleteBackward()
        }
        changed()
    }

    private func replace(_ d: Int, _ text: String) {
        for _ in 0..<max(0, d) { proxy.deleteBackward() }
        if !text.isEmpty { proxy.insertText(text) }
        changed()
    }

    // ---- the cursor moved by itself (a tap in the text, a message sent): the line is over

    private func changed() {
        lastChange = now
        expected = nil
        let at = lastChange
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.lastChange == at else { return }
            self.expected = self.proxy.documentContextBeforeInput ?? ""
        }
    }

    private func moved() {
        guard pending.isEmpty, let e = expected, now - lastChange > 0.3 else { return }
        let before = proxy.documentContextBeforeInput ?? ""
        guard before != e else { return }
        expected = before
        link.send(["t": "break", "why": "mouse"])
        sendAbove()
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        moved()
    }

    override func selectionDidChange(_ textInput: UITextInput?) {
        super.selectionDidChange(textInput)
        moved()
    }

    private func sendAbove() {
        link.send(["t": "above", "before": proxy.documentContextBeforeInput ?? "",
                   "after": proxy.documentContextAfterInput ?? ""])
        if expected == nil { expected = proxy.documentContextBeforeInput ?? "" }
    }
}
