// The real keyboard controller (KeyboardViewController, its views, its session) in the iOS Simulator, hosted by the
// Naimer app: no keyboard to switch on in Settings. It types into a fake field and talks to a fake PC
// (ios/tests/TestSupport.swift), so every check is about what the controller itself does: hit testing at the top,
// middle, bottom and junctions of every column and of the ABC key, one key per press, answers, selection, the normal
// keyboard (ABC, Redigitar: 26 keys of their own, Shift, a held delete, accents held, 123, 10 colunas) with and without
// the PC, the digit row over the whole columns (each digit exactly; the strip in its place; gone literally, on ABC
// and 123), the two panels of special characters (every key of both, over the columns and over ABC), layout at 428 points
// and narrower and sideways, light and dark, no mark on any column, each column's letters one compact group in its
// middle, drawn at the size they are meant to be.
// What the word being typed may be, in the digits' place: three slots, the option touched written whatever is read or
// typed before the finger lifts, the keyboard still.
// A slip of the thumb corrected as the space is typed, taken back by the delete key, and offered on a selected word.
// testScreenshots writes PNGs of the controller to $NAIMER_SHOTS (the CI uploads them).
// The iPhone's decoder: with a fake one on a worker run by hand (whole columns, answers, return), and, when the build
// carries tiny/naimer.bin (never in the public workflow), the real one on its background queue, measured: latency per
// key and memory, written to $NAIMER_SHOTS/local-metrics.json.
import UIKit
import XCTest

/// A keyboard in a real window, typing into a fake field, talking to a fake PC.
final class ControllerRig {
    let scheduler = ManualScheduler()
    let pc = FakePC()
    let host = FakeTextHost()
    let controller: KeyboardViewController
    let window: UIWindow

    init(width: CGFloat, style: UIUserInterfaceStyle = .light, text: String = "", online: Bool = true,
         globe: Bool = false, mode: KeyboardMode = .pc, localEngine: LocalEngine? = nil,
         profile: LocalProfile = LocalProfile()) {
        host.set(text)
        var environment = KeyboardViewController.Environment()
        environment.host = host
        environment.link = Link(scheduler: scheduler, makeTransport: pc.makeTransport)
        environment.scheduler = scheduler
        environment.fullAccess = true
        environment.globe = globe
        environment.pcHost = "pc.test"
        environment.wordIndex = WordIndex.bundled(in: Bundle(for: KeyboardControllerTests.self))
        environment.mode = mode
        environment.localEngine = localEngine
        environment.profile = profile
        controller = KeyboardViewController(environment: environment)
        let frame = CGRect(x: 0, y: 0, width: width, height: KeyboardLayout.preferredHeight(width: width))
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            window = UIWindow(windowScene: scene)
        } else {
            window = UIWindow(frame: frame)
        }
        window.frame = frame
        window.overrideUserInterfaceStyle = style
        window.rootViewController = controller
        window.isHidden = false
        // the window appearing calls viewWillAppear, which dials the (fake) PC (never, Só no iPhone with the weights)
        let end = Date().addingTimeInterval(2)
        while pc.current == nil, mode != .local || localEngine == nil, Date() < end {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        if online { pc.connect() }
        // "PC conectado" would cover the bottom row in the screenshots
        controller.root.toast.isHidden = true
        layout()
    }

    deinit {
        window.isHidden = true
        window.rootViewController = nil
    }

    var root: KeyboardRootView { controller.root }
    var session: KeyboardSession { controller.session }
    var view: UIView { controller.view }

    func layout() {
        window.layoutIfNeeded()
        controller.view.layoutIfNeeded()
        // a window has the height it is given: like iOS with a keyboard, give it the safe area's bottom too, so the
        // keys have their own height (sideways the Simulator reports one)
        for _ in 0..<3 {
            let insets = controller.view.safeAreaInsets
            let height = KeyboardLayout.preferredHeight(width: window.bounds.width - insets.left - insets.right) + insets.bottom
            if abs(window.bounds.height - height) < 0.01 { break }
            window.frame.size.height = height
            window.layoutIfNeeded()
            controller.view.layoutIfNeeded()
        }
    }

    func column(_ index: Int) -> ColumnKeyView { root.columns.keys[index] }

    var digitRow: DigitRowView {
        guard let row = root.digits else { fatalError("no digit row") }
        return row
    }

    /// The middle of option `index`, in the suggestions' coordinates.
    func optionPoint(_ index: Int) -> CGPoint {
        let grid = root.suggestions.layout.digitsGrid
        return CGPoint(x: grid.slot(index, of: 3).midX, y: (grid.faceTop + grid.faceBottom) / 2)
    }

    /// The options as shown, empty when the digits are up.
    var options: [String] {
        layout()
        return root.suggestions.isHidden ? [] : root.suggestions.labels.compactMap(\.text)
    }

    /// The digit row's key for `digit` ("1" … "9", "0").
    func digitKey(_ digit: String) -> KeyView {
        guard let key = digitRow.keys.first(where: { $0.accessibilityIdentifier == "digit-\(digit)" }) else {
            fatalError("no digit \(digit)")
        }
        return key
    }

    func bottomKey(_ kind: BottomKey) -> KeyView {
        guard let key = root.bottom?.key(kind) else { fatalError("no \(kind) key") }
        return key
    }

    /// What the keyboard's own hit testing finds at `point` of `view`.
    func hit(_ point: CGPoint, in view: UIView) -> UIView? {
        controller.view.hitTest(view.convert(point, to: controller.view), with: nil)
    }

    /// The middle of row `row` of column `index`, in the column's coordinates.
    func point(column index: Int, row: Int) -> CGPoint {
        let key = column(index)
        return CGPoint(x: key.bounds.midX, y: key.grid.rowCenterY(row))
    }

    func tap(column index: Int, row: Int) {
        let key = column(index)
        key.begin("tap", at: point(column: index, row: row))
        key.end("tap")
    }

    func tap(_ key: KeyView) {
        key.begin("tap", at: CGPoint(x: key.faceRect.midX, y: key.faceRect.midY))
        key.end("tap")
    }

    var abcKey: KeyView { root.columns.abcKey }

    var exact: ExactPanel {
        guard let panel = root.exactKeys else { fatalError("no normal keyboard") }
        return panel
    }

    func letterKey(_ letter: String) -> ExactLetterView {
        guard let key = exact.key(letter) else { fatalError("no \(letter) key") }
        return key
    }

    /// Shift or delete of the normal keyboard.
    func exactSpecial(_ id: String) -> KeyView {
        guard let key = exact.rows.joined().first(where: { $0.accessibilityIdentifier == "exact-\(id)" }) as? KeyView else {
            fatalError("no \(id) key")
        }
        return key
    }

    func tap(_ key: ExactLetterView) {
        key.begin("tap", at: CGPoint(x: key.faceRect.midX, y: key.faceRect.midY))
        key.end("tap")
    }

    /// Taps the normal keyboard's keys for `text`: each letter on its key, spaces on the space bar.
    func typeExact(_ text: String) {
        for character in text {
            if character == " " {
                tap(bottomKey(.space))
            } else {
                tap(letterKey(String(character)))
            }
        }
    }

    /// Holds `letter` on the normal keyboard until its accents show, slides to `accent` and lifts. The accents shown.
    @discardableResult
    func holdAccent(_ letter: String, _ accent: String) -> [String] {
        let key = letterKey(letter)
        key.begin("finger", at: CGPoint(x: key.faceRect.midX, y: key.faceRect.midY))
        scheduler.advance(ExactLetterView.holdDelay + 0.01)
        guard let popup = key.accents, let index = popup.variants.firstIndex(of: accent) else {
            key.end("finger")
            return []
        }
        let cell = CGPoint(x: AccentPopup.inset + (CGFloat(index) + 0.5) * popup.cellWidth, y: popup.bounds.midY)
        key.move("finger", to: popup.convert(cell, to: key))
        key.end("finger")
        return popup.variants
    }

    var symbols: SymbolsPanel {
        guard let panel = root.symbols else { fatalError("no special characters") }
        return panel
    }

    /// The special characters' key for `text`, on the panel showing.
    func symbolKey(_ text: String) -> KeyView {
        guard let key = symbols.rows.joined().first(where: { $0.accessibilityIdentifier == "key-\(text)" }) else {
            fatalError("no \(text) on \(symbols.page)")
        }
        return key
    }

    /// The special characters' delete.
    var symbolsDelete: KeyView { symbols.rows[2][6] }

    /// A key's face, in `view`'s coordinates.
    func face(of key: PressableView, in view: UIView) -> CGRect {
        let rect = (key as? ExactLetterView)?.faceRect ?? (key as? KeyView)?.faceRect ?? .zero
        return key.convert(rect, to: view)
    }

    func selectionChanged() {
        controller.selectionDidChange(nil)
        layout()
    }

    func snapshot() -> UIImage {
        layout()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(bounds: controller.view.bounds, format: format)
        return renderer.image { _ in
            _ = controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true)
        }
    }
}

/// Spins the main run loop (where the decoder's answers arrive) until `condition` or `timeout`.
@discardableResult
func spin(timeout: TimeInterval, until condition: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while !condition() {
        if Date() > end { return false }
        RunLoop.current.run(until: Date().addingTimeInterval(0.002))
    }
    return true
}

/// The process's memory as iOS counts it against an extension (phys_footprint), in MB.
func footprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
}

/// The real decoder, timed: how long each decode takes on the worker.
final class TimedDecoder: SentenceDecoder {
    private let inner: SentenceDecoder
    private let lock = NSLock()
    private var times: [Double] = []

    init(_ inner: SentenceDecoder) {
        self.inner = inner
    }

    var milliseconds: [Double] {
        lock.lock()
        defer { lock.unlock() }
        return times
    }

    func decode(_ keys: String, context: String, personal: [String]) -> String {
        timed { inner.decode(keys, context: context, personal: personal) }
    }

    func read(_ keys: String, context: String, personal: [String], slips: SlipQuery?) -> LocalReading {
        timed { inner.read(keys, context: context, personal: personal, slips: slips) }
    }

    private func timed<T>(_ work: () -> T) -> T {
        let start = CFAbsoluteTimeGetCurrent()
        let output = work()
        lock.lock()
        times.append((CFAbsoluteTimeGetCurrent() - start) * 1000)
        lock.unlock()
        return output
    }
}

/// A color's red, green, blue and alpha, resolved for `traits`.
func components(_ color: UIColor, _ traits: UITraitCollection) -> [CGFloat] {
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    _ = color.resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
    return [r, g, b, a]
}

/// An image's pixels, read once.
struct Bitmap {
    let width: Int
    let height: Int
    let scale: CGFloat
    private let bytes: [UInt8]

    init?(_ image: UIImage) {
        guard let cg = image.cgImage else { return nil }
        let width = cg.width
        let height = cg.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = data.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        self.width = width
        self.height = height
        scale = image.scale
        bytes = data
    }

    /// Red, green and blue of the pixel at (`x`, `y`), from the top left.
    func color(x: Int, y: Int) -> [CGFloat] {
        let i = (min(height - 1, max(0, y)) * width + min(width - 1, max(0, x))) * 4
        return (0..<3).map { CGFloat(bytes[i + $0]) / 255 }
    }

    /// The bounds, in points, of the pixels inside `rect` (points) that are not `background`: what is drawn there.
    func ink(in rect: CGRect, background: [CGFloat], threshold: CGFloat = 0.3) -> CGRect? {
        let x0 = Int((rect.minX * scale).rounded(.up))
        let x1 = Int((rect.maxX * scale).rounded(.down))
        let y0 = Int((rect.minY * scale).rounded(.up))
        let y1 = Int((rect.maxY * scale).rounded(.down))
        var box: (minX: Int, minY: Int, maxX: Int, maxY: Int)?
        guard x0 < x1, y0 < y1 else { return nil }
        for y in y0..<y1 {
            for x in x0..<x1 {
                let c = color(x: x, y: y)
                guard (0..<3).contains(where: { abs(c[$0] - background[$0]) > threshold }) else { continue }
                if let b = box {
                    box = (min(b.minX, x), min(b.minY, y), max(b.maxX, x), max(b.maxY, y))
                } else {
                    box = (x, y, x, y)
                }
            }
        }
        guard let b = box else { return nil }
        return CGRect(x: CGFloat(b.minX) / scale, y: CGFloat(b.minY) / scale,
                      width: CGFloat(b.maxX - b.minX + 1) / scale, height: CGFloat(b.maxY - b.minY + 1) / scale)
    }
}

/// The color of the pixel at `point` (points, top-left origin) of `image`.
func pixel(_ image: UIImage, at point: CGPoint) -> [CGFloat] {
    guard let cg = image.cgImage else { return [] }
    let x = Int(point.x * image.scale)
    let y = Int(point.y * image.scale)
    let bytes = UnsafeMutablePointer<UInt8>.allocate(capacity: 4)
    defer { bytes.deallocate() }
    bytes.initialize(repeating: 0, count: 4)
    guard let context = CGContext(data: bytes, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
    context.draw(cg, in: CGRect(x: -x, y: -(cg.height - 1 - y), width: cg.width, height: cg.height))
    return (0..<3).map { CGFloat(bytes[$0]) / 255 }
}

final class KeyboardControllerTests: XCTestCase {
    private let widths: [CGFloat] = [428, 375, 320]

    private func assertColor(_ got: [CGFloat], _ want: [CGFloat], tolerance: CGFloat = 0.02, _ message: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertGreaterThanOrEqual(got.count, 3, message, file: file, line: line)
        guard got.count >= 3, want.count >= 3 else { return }
        for i in 0..<3 {
            XCTAssertEqual(got[i], want[i], accuracy: tolerance, "\(message) (component \(i): \(got) vs \(want))",
                           file: file, line: line)
        }
    }

    // ---- layout

    func testTenWholeColumnsWithTheirLettersInTheMiddleAtEveryWidth() {
        for width in widths {
            for style in [UIUserInterfaceStyle.light, .dark] {
                let rig = ControllerRig(width: width, style: style)
                let name = "\(Int(width))pt \(style == .dark ? "dark" : "light")"
                let layout = rig.root.layout
                XCTAssertEqual(rig.view.bounds.width, width, name)
                XCTAssertFalse(rig.session.typesLiterally, "\(name): online")
                XCTAssertEqual(rig.root.columns.keys.count, 10, name)
                var previous: CGRect?
                let grid = rig.root.columns.grid
                let upperBottom = rig.root.columns.convert(CGPoint(x: 0, y: grid.upperFaceBottom), to: rig.view).y
                var upperLines: [CGFloat] = []
                for (index, key) in rig.root.columns.keys.enumerated() {
                    XCTAssertEqual(key.letters, NaimerColumns.columnLetters[index], name)
                    XCTAssertEqual(key.caps.count, 1, "\(name): column \(index) is one control with one face")
                    let face = key.convert(key.caps[0].frame, to: rig.view)
                    XCTAssertEqual(face.minY, layout.keysFaceTop, accuracy: 0.01, "\(name): column \(index) top")
                    XCTAssertEqual(face.maxY, index >= 7 ? upperBottom : layout.keysFaceBottom, accuracy: 0.01,
                                   "\(name): column \(index) bottom (I K, O L and P over the ABC key)")
                    XCTAssertLessThanOrEqual(face.height, 112.01, "\(name): column \(index) no tall tile")
                    XCTAssertEqual(face.width, width / 10 - layout.columnGap, accuracy: 0.01, "\(name): width \(index)")
                    if let previous {
                        XCTAssertEqual(face.minX - previous.maxX, layout.columnGap, accuracy: 0.01,
                                       "\(name): one gap between columns \(index - 1) and \(index)")
                    } else {
                        XCTAssertEqual(face.minX, layout.columnGap / 2, accuracy: 0.01, "\(name): left margin")
                    }
                    previous = face
                    var lastMaxY: CGFloat?
                    for (row, label) in key.labels.enumerated() {
                        let frame = key.convert(label.frame, to: rig.view)
                        XCTAssertEqual(label.text, NaimerColumns.columnLetters[index][row], name)
                        XCTAssertEqual(frame.midX, face.midX, accuracy: 0.01, "\(name): \(label.text ?? "") centered")
                        XCTAssertTrue(face.contains(CGPoint(x: frame.midX, y: frame.midY)),
                                      "\(name): \(label.text ?? "") inside its column")
                        XCTAssertEqual(frame.height, label.font.lineHeight, accuracy: 0.01,
                                       "\(name): \(label.text ?? "") in a line of its own size")
                        if let lastMaxY {
                            XCTAssertEqual(frame.minY, lastMaxY, accuracy: 0.01, "\(name): one line right under the other")
                        }
                        lastMaxY = frame.maxY
                        // the main letter big, the others small and secondary
                        let traits = rig.view.traitCollection
                        if key.isHome(row) {
                            XCTAssertEqual(label.font.pointSize, 24, "\(name): \(label.text ?? "") big")
                            if index < 7 {
                                XCTAssertEqual(frame.midY, face.midY, accuracy: 0.01,
                                               "\(name): \(label.text ?? "") in the very middle of its key")
                            } else {
                                upperLines.append(frame.midY)
                            }
                            assertColor(components(label.textColor, traits), components(.label, traits),
                                        "\(name): \(label.text ?? "") in the label color")
                        } else {
                            XCTAssertEqual(label.font.pointSize, 13, "\(name): \(label.text ?? "") small")
                            assertColor(components(label.textColor, traits), components(Palette.minorLetter, traits),
                                        "\(name): \(label.text ?? "") secondary")
                        }
                    }
                    if key.labels.count > 1, let first = key.labels.first, let last = key.labels.last {
                        let top = key.convert(first.frame, to: rig.view).minY
                        let bottom = key.convert(last.frame, to: rig.view).maxY
                        XCTAssertEqual(top - face.minY, face.maxY - bottom, accuracy: 0.01,
                                       "\(name): \(key.letters.joined()) a group in the middle of its key")
                    }
                    // nothing but its letters on a column, with Shift too: no mark, no extra bar
                    let texts = key.subviews.compactMap { ($0 as? UILabel)?.text }
                    XCTAssertEqual(texts, key.letters, "\(name): column \(index) shows only its letters")
                    for bottomKey in rig.root.bottom?.keys ?? [] {
                        let bottomFace = bottomKey.convert(bottomKey.cap.frame, to: rig.view)
                        XCTAssertGreaterThanOrEqual(bottomFace.minY - face.maxY, layout.rowGap - 0.01,
                                                    "\(name): the bottom row does not cut the columns")
                    }
                }
                XCTAssertEqual(upperLines.count, 3, name)
                XCTAssertEqual(upperLines.min() ?? 0, upperLines.max() ?? 1, accuracy: 0.01, "\(name): K, L and P on one line")
                XCTAssertEqual(previous?.maxX ?? 0, width - layout.columnGap / 2, accuracy: 0.01, "\(name): right margin")

                // the digit row: 1 to 0, each face over its column's, one row gap above it, inside the keyboard
                XCTAssertTrue(layout.digitsShown, name)
                XCTAssertFalse(rig.digitRow.isHidden, "\(name): the digits over the whole columns")
                XCTAssertEqual(rig.digitRow.keys.map { $0.label.text ?? "" }.joined(), "1234567890", name)
                for (index, key) in rig.digitRow.keys.enumerated() {
                    let face = key.convert(key.cap.frame, to: rig.view)
                    let column = rig.column(index)
                    let columnFace = column.convert(column.caps[0].frame, to: rig.view)
                    XCTAssertEqual(face.minX, columnFace.minX, accuracy: 0.01, "\(name): digit \(index) over its column")
                    XCTAssertEqual(face.maxX, columnFace.maxX, accuracy: 0.01, "\(name): digit \(index) as wide")
                    XCTAssertEqual(columnFace.minY - face.maxY, layout.rowGap, accuracy: 0.01,
                                   "\(name): one row gap between digit \(index) and its column")
                    XCTAssertGreaterThan(face.minY, 0, "\(name): digit \(index) inside the keyboard")
                    XCTAssertGreaterThanOrEqual(face.height, 30, "\(name): digit \(index) tall enough")
                    XCTAssertEqual(key.label.font.pointSize, KeyboardLayout.digitFontSize, name)
                    let label = key.convert(key.label.frame, to: rig.view)
                    XCTAssertEqual(label.midX, face.midX, accuracy: 0.51, "\(name): digit \(index)'s label centered")
                    XCTAssertEqual(label.midY, face.midY, accuracy: 0.51, "\(name): digit \(index)'s label centered")
                    assertColor(components(key.cap.shownColor, rig.view.traitCollection),
                                components(Palette.strip, rig.view.traitCollection),
                                "\(name): a digit in the band's color, quieter than a letter")
                }

                // the ABC key: one face under K, L and P, lined up with I K and P, one gap below them, down to Z's bottom
                let abc = rig.abcKey
                let abcFace = abc.convert(abc.cap.frame, to: rig.view)
                let ik = rig.column(7).convert(rig.column(7).caps[0].frame, to: rig.view)
                let p = rig.column(9).convert(rig.column(9).caps[0].frame, to: rig.view)
                XCTAssertFalse(abc.isHidden, "\(name): ABC shown")
                XCTAssertEqual(abc.label.text, "ABC", name)
                XCTAssertEqual(abc.accessibilityLabel, "Corrigir com teclado normal", name)
                XCTAssertEqual(abcFace.minX, ik.minX, accuracy: 0.01, "\(name): ABC lined up with I K")
                XCTAssertEqual(abcFace.maxX, p.maxX, accuracy: 0.01, "\(name): ABC lined up with P")
                XCTAssertEqual(abcFace.minY - p.maxY, grid.abcGap, accuracy: 0.01, "\(name): one gap under K, L and P")
                XCTAssertEqual(abcFace.maxY, layout.keysFaceBottom, accuracy: 0.01, "\(name): ABC down to Z's bottom")
                XCTAssertGreaterThanOrEqual(abc.frame.height, 44, "\(name): ABC touched at least 44 points tall")
                XCTAssertEqual(abc.frame.minX, rig.column(7).frame.minX, accuracy: 0.01, "\(name): ABC's area from I K's")
                XCTAssertEqual(abc.frame.minY, rig.column(7).frame.maxY, accuracy: 0.01, "\(name): where K's area ends")
                XCTAssertEqual(abc.frame.maxX, rig.root.columns.bounds.maxX, accuracy: 0.01, "\(name): to the right edge")
                XCTAssertEqual(abc.frame.maxY, rig.root.columns.bounds.maxY, accuracy: 0.01, "\(name): to the bottom row")
                let label = abc.convert(abc.label.frame, to: rig.view)
                XCTAssertEqual(label.midX, abcFace.midX, accuracy: 0.51, "\(name): ABC's label centered")
                XCTAssertEqual(label.midY, abcFace.midY, accuracy: 0.51, "\(name): ABC's label centered")
                assertColor(components(abc.cap.shownColor, rig.view.traitCollection),
                            components(Palette.special, rig.view.traitCollection), "\(name): ABC is a mode key")

                let bottom = rig.root.bottom?.keys ?? []
                XCTAssertEqual(rig.root.bottom?.row.keys, [.shiftLeft, .plane, .space, .shiftRight, .delete, .enter], name)
                var lastMaxX: CGFloat = 0
                for key in bottom {
                    let face = key.convert(key.cap.frame, to: rig.view)
                    XCTAssertGreaterThanOrEqual(face.minX, lastMaxX, "\(name): bottom keys do not overlap")
                    XCTAssertGreaterThanOrEqual(face.width, 26, "\(name): bottom keys wide enough")
                    XCTAssertLessThanOrEqual(face.maxY, rig.view.bounds.height, "\(name): inside the keyboard")
                    lastMaxX = face.maxX
                }
                XCTAssertLessThanOrEqual(lastMaxX, width, name)
            }
        }
        let withGlobe = ControllerRig(width: 375, globe: true)
        XCTAssertEqual(withGlobe.root.bottom?.row.keys.contains(.globe), true, "a globe when the phone has none")
        withGlobe.tap(withGlobe.abcKey)
        XCTAssertEqual(withGlobe.root.bottom?.row.keys, [.plane, .globe, .columns, .space, .enter],
                       "the normal keyboard keeps the globe")
    }

    func testShiftShowsCapitalsAndNoMarkOnAnyColumn() {
        for width in widths {
            let rig = ControllerRig(width: width)
            for shifted in [false, true] {
                if shifted { rig.tap(rig.bottomKey(.shiftLeft)) }
                rig.layout()
                for key in rig.root.columns.keys {
                    let texts = key.subviews.compactMap { ($0 as? UILabel)?.text }
                    XCTAssertEqual(texts, key.letters.map { shifted ? $0.uppercased() : $0 },
                                   "\(Int(width))pt\(shifted ? " Shift" : ""): \(key.letters.joined()) only its letters")
                }
                XCTAssertEqual(rig.abcKey.label.text, "ABC", "ABC with Shift too")
                XCTAssertEqual(rig.digitRow.keys.map { $0.label.text ?? "" }.joined(), "1234567890",
                               "\(Int(width))pt: the digits the same with Shift")
            }
        }
    }

    // ---- touches

    func testEveryPointOfEveryColumnHitsThatColumn() {
        for width in widths {
            let rig = ControllerRig(width: width)
            let panel = rig.root.columns
            let grid = panel.grid
            let junction1 = grid.rowTop(1) - grid.splitGap / 2
            let junction2 = grid.rowTop(2) - grid.splitGap / 2
            let ys: [CGFloat] = [0.5, grid.faceTop, grid.rowCenterY(0), junction1 - 0.5, junction1, grid.rowCenterY(1),
                                 junction2, grid.rowCenterY(2), grid.faceBottom - 0.5, panel.bounds.height - 0.5]
            let abcTop = grid.abcJunction
            for index in 0..<10 {
                let slot = grid.slot(index)
                for x in [slot.minX + 0.5, slot.midX, slot.maxX - 0.5] {
                    for y in ys + [abcTop - 0.5, abcTop, abcTop + 0.5] {
                        let point = CGPoint(x: x, y: y)
                        if index >= 7, y >= abcTop {
                            XCTAssertTrue(rig.hit(point, in: panel) === rig.abcKey,
                                          "\(Int(width))pt: (\(x), \(y)) under \(index) is the ABC key")
                        } else {
                            let hit = rig.hit(point, in: panel) as? ColumnKeyView
                            XCTAssertEqual(hit?.column, index, "\(Int(width))pt: (\(x), \(y)) is column \(index)")
                        }
                    }
                }
                if index > 0 {
                    let hit = rig.hit(CGPoint(x: slot.minX, y: grid.rowCenterY(1)), in: panel) as? ColumnKeyView
                    XCTAssertEqual(hit?.column, index, "\(Int(width))pt: the junction goes to column \(index)")
                }
            }
            XCTAssertEqual((rig.hit(CGPoint(x: 0, y: grid.rowCenterY(0)), in: panel) as? ColumnKeyView)?.column, 0)
            XCTAssertEqual((rig.hit(CGPoint(x: grid.slot(7).minX - 0.01, y: grid.rowCenterY(2)), in: panel)
                            as? ColumnKeyView)?.column, 6, "\(Int(width))pt: M's column up to the ABC key")
            XCTAssertTrue(rig.hit(CGPoint(x: width - 0.01, y: grid.rowCenterY(2)), in: panel) === rig.abcKey,
                          "\(Int(width))pt: the ABC key to the right edge")
            XCTAssertTrue(rig.hit(CGPoint(x: grid.slot(7).minX, y: panel.bounds.height - 0.5), in: panel) === rig.abcKey,
                          "\(Int(width))pt: and to the bottom row")
            // the ABC key's touch area is exactly its view (what it draws in): every point of it, nothing outside it
            let abc = rig.abcKey
            for fx in stride(from: 0.25, through: 0.75, by: 0.25) as StrideThrough<CGFloat> {
                for fy in [0.01, 0.5, 0.99] as [CGFloat] {
                    let point = CGPoint(x: abc.bounds.width * fx, y: abc.bounds.height * fy)
                    XCTAssertTrue(rig.hit(point, in: abc) === abc, "\(Int(width))pt: (\(fx), \(fy)) of ABC is ABC")
                }
            }
            // between the columns and the bottom row: no dead band
            let boundary = panel.frame.maxY
            XCTAssertTrue(rig.view.hitTest(CGPoint(x: width / 2, y: boundary - 0.5), with: nil) is ColumnKeyView)
            XCTAssertTrue(rig.view.hitTest(CGPoint(x: width / 2, y: boundary + 0.5), with: nil) is KeyView)
            XCTAssertTrue(rig.view.hitTest(CGPoint(x: width / 2, y: rig.view.bounds.height - 0.5), with: nil) is KeyView)

            // the digit row: every point of the band is the digit over it, down to where the columns begin
            let digits = rig.digitRow
            XCTAssertEqual(digits.frame.minY, 0, accuracy: 0.01, "\(Int(width))pt: the digits from the top edge")
            XCTAssertEqual(digits.frame.maxY, panel.frame.minY, accuracy: 0.01, "\(Int(width))pt: down to the columns")
            for (index, key) in digits.keys.enumerated() {
                let slot = digits.grid.slot(index)
                for x in [slot.minX + 0.5, slot.midX, slot.maxX - 0.5] {
                    for y in [0.5, digits.grid.faceTop, digits.grid.faceBottom, digits.bounds.height - 0.5] as [CGFloat] {
                        XCTAssertTrue(rig.hit(CGPoint(x: x, y: y), in: digits) === key,
                                      "\(Int(width))pt: (\(x), \(y)) of the band is digit \(index)")
                    }
                    let below = (rig.hit(CGPoint(x: x, y: panel.frame.minY + 0.5), in: rig.view) as? ColumnKeyView)?.column
                    XCTAssertEqual(below, index, "\(Int(width))pt: just under digit \(index), its column")
                }
            }
        }
    }

    func testTheDigitRowTypesEachDigitExactlyAndGivesWayToTheStrip() throws {
        // online: each digit its PC key, typed exactly when the PC lets it through, with Shift too
        let rig = ControllerRig(width: 428, text: "a viação, ok")
        rig.host.placeCursor(rig.host.text.count)
        rig.scheduler.advance(0.2)
        rig.selectionChanged()
        for digit in ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"] {
            rig.tap(rig.digitKey(digit))
            rig.pc.answer(rig.pc.keys.last ?? [:], way: "pass")
        }
        XCTAssertEqual(rig.host.text, "a viação, ok1234567890", "each digit exactly")
        XCTAssertEqual(rig.pc.keys.suffix(10).map { JSONValue.int($0["code"]) ?? -1 },
                       [18, 19, 20, 21, 23, 22, 26, 28, 25, 29], "each digit's PC key, as on the 123 plane")
        XCTAssertEqual(rig.pc.keys.suffix(10).map { JSONValue.int($0["mods"]) ?? -1 }, Array(repeating: 0, count: 10))
        let shift = rig.bottomKey(.shiftLeft)
        shift.begin("thumb", at: CGPoint(x: shift.faceRect.midX, y: shift.faceRect.midY))
        rig.tap(rig.digitKey("1"))
        rig.pc.answer(rig.pc.keys.last ?? [:], way: "pass")
        shift.end("thumb")
        XCTAssertEqual(rig.host.text, "a viação, ok12345678901", "Shift held: 1, not !")
        XCTAssertFalse(rig.session.typesLiterally, "the columns stay whole")

        // a word selected: the strip in the digits' place, the columns where they were (not squeezed); a digit held
        // as the strip comes lets go
        let layout = rig.root.layout
        let columnFaces = rig.root.columns.keys.map { $0.convert($0.caps[0].frame, to: rig.view) }
        let held = rig.digitKey("7")
        held.begin("finger", at: CGPoint(x: held.faceRect.midX, y: held.faceRect.midY))
        rig.pc.answer(rig.pc.keys.last ?? [:], way: "pass")
        let ups = rig.pc.current?.sent("up").count ?? 0
        XCTAssertTrue(rig.host.select("viação"))
        rig.selectionChanged()
        XCTAssertTrue(rig.root.stripShown)
        XCTAssertTrue(rig.digitRow.isHidden, "the strip replaces the digits")
        XCTAssertEqual(rig.pc.current?.sent("up").count, ups + 1, "the digit held is released")
        XCTAssertEqual(rig.root.strip.convert(rig.root.strip.faceRect, to: rig.view), layout.bandFace,
                       "the strip exactly in the digits' band")
        XCTAssertEqual(rig.root.columns.keys.map { $0.convert($0.caps[0].frame, to: rig.view) }, columnFaces,
                       "the columns do not move or shrink")
        let stripPoint = CGPoint(x: layout.bandFace.midX, y: layout.bandFace.midY)
        XCTAssertFalse(rig.view.hitTest(stripPoint, with: nil) is KeyView, "no digit under the strip")
        for chip in rig.root.strip.chips.prefix(1) + [rig.root.strip.retypeChip] {
            let middle = chip.convert(CGPoint(x: chip.bounds.midX, y: chip.bounds.midY), to: rig.view)
            for y in [0.5, middle.y, layout.bandArea.maxY - 0.5] as [CGFloat] {
                XCTAssertTrue(rig.view.hitTest(CGPoint(x: middle.x, y: y), with: nil) === chip,
                              "\(chip.title) touched over the whole height of the band (y \(y))")
            }
        }
        rig.host.placeCursor(rig.host.text.count)
        rig.scheduler.advance(0.2)
        rig.selectionChanged()
        XCTAssertFalse(rig.root.stripShown)
        XCTAssertFalse(rig.digitRow.isHidden, "the selection gone, the digits back")
        XCTAssertEqual(rig.root.columns.keys.map { $0.convert($0.caps[0].frame, to: rig.view) }, columnFaces)

        // ABC and 123: no digit row (123 has its own digits); back on the columns, the digits again
        rig.tap(rig.abcKey)
        rig.layout()
        XCTAssertTrue(rig.digitRow.isHidden, "no digit row over the normal keyboard")
        rig.tap(rig.bottomKey(.columns))
        rig.layout()
        XCTAssertFalse(rig.digitRow.isHidden)
        rig.tap(rig.bottomKey(.plane))
        rig.layout()
        XCTAssertTrue(rig.digitRow.isHidden, "no digit row over the 123 plane")
        rig.tap(rig.bottomKey(.plane))
        rig.layout()
        XCTAssertFalse(rig.digitRow.isHidden)
        XCTAssertEqual(rig.view.bounds.height, KeyboardLayout.preferredHeight(width: 428), "one height in every mode")

        // the iPhone's decoder: the digits at once and kept exactly
        let worker = ManualWorker()
        let decoder = FakeDecoder(words: ["venda"])
        let local = ControllerRig(width: 375, online: false, mode: .local,
                                  localEngine: LocalEngine(worker: worker) { decoder })
        XCTAssertTrue(local.session.isLocal)
        XCTAssertFalse(local.digitRow.isHidden, "the digits over the columns the iPhone reads")
        for (column, row) in [(3, 1), (2, 1), (5, 1), (2, 2), (0, 0)] { local.tap(column: column, row: row) }
        local.tap(local.bottomKey(.space))
        for digit in ["2", "0", "2", "6"] { local.tap(local.digitKey(digit)) }
        worker.runAll()
        XCTAssertEqual(local.host.text, "venda 2026", "the decoder reads the letters; the digits stay exactly")
        try saveShot(local.snapshot(), "375-light-local-digits")

        // letters typing themselves: separate keys from the top, no digit row (the 123 plane has them)
        let literal = ControllerRig(width: 375, online: false)
        XCTAssertTrue(literal.session.typesLiterally)
        XCTAssertTrue(literal.digitRow.isHidden, "literally: no digit row")
        XCTAssertEqual(literal.root.columns.frame.minY, 0, accuracy: 0.01, "the letters from the top")
    }

    func testSidewaysTheDigitsStayAndNothingIsCut() {
        for width in [667, 926] as [CGFloat] {
            for style in [UIUserInterfaceStyle.light, .dark] {
                let name = "\(Int(width))pt \(style == .dark ? "dark" : "light")"
                let rig = ControllerRig(width: width, style: style)
                let layout = rig.root.layout
                XCTAssertTrue(layout.landscape, name)
                XCTAssertEqual(rig.root.bounds.height, KeyboardLayout.preferredHeight(width: width), accuracy: 0.01, name)
                XCTAssertFalse(rig.digitRow.isHidden, "\(name): sideways the digits too")
                XCTAssertEqual(rig.digitRow.frame.maxY, rig.root.columns.frame.minY, accuracy: 0.01,
                               "\(name): no dead band between the digits and the columns")
                for key in rig.digitRow.keys {
                    XCTAssertTrue(rig.view.bounds.contains(key.convert(key.cap.frame, to: rig.view)), "\(name): digits")
                }
                for key in rig.root.columns.keys {
                    let face = key.convert(key.caps[0].frame, to: rig.view)
                    XCTAssertTrue(rig.view.bounds.contains(face), "\(name): \(key.letters.joined()) inside the keyboard")
                    for label in key.labels {
                        let frame = key.convert(label.frame, to: rig.view)
                        // edge by edge: a label is exactly as wide as its face, and `contains` compares a union's
                        // width, which rounds
                        let what = "\(name): \(label.text ?? "") on its column"
                        XCTAssertGreaterThanOrEqual(frame.minX, face.minX - 0.01, what)
                        XCTAssertLessThanOrEqual(frame.maxX, face.maxX + 0.01, what)
                        XCTAssertGreaterThanOrEqual(frame.minY, face.minY + 6 - 0.01, what)
                        XCTAssertLessThanOrEqual(frame.maxY, face.maxY - 6 + 0.01, what)
                        XCTAssertGreaterThanOrEqual(face.width, label.intrinsicContentSize.width,
                                                    "\(name): \(label.text ?? "") not cut")
                    }
                }
                for key in rig.root.bottom?.keys ?? [] {
                    XCTAssertTrue(rig.view.bounds.contains(key.convert(key.cap.frame, to: rig.view)), "\(name): bottom row")
                }
            }
        }
    }

    func testATouchAnywhereLightsTheWholeColumnAndSendsItsKeyOnce() {
        let rig = ControllerRig(width: 428)
        let traits = rig.view.traitCollection
        for index in 0..<10 {
            let key = rig.column(index)
            let grid = key.grid
            let ys = [1, grid.rowCenterY(0), grid.junction(below: 0), grid.rowCenterY(1), grid.rowCenterY(2),
                      key.bounds.height - 1].filter { $0 < key.bounds.height }
            for y in ys {
                let keys = rig.pc.keys.count
                let ups = rig.pc.current?.sent("up").count ?? 0
                key.begin("finger", at: CGPoint(x: key.bounds.midX, y: y))
                XCTAssertEqual(rig.pc.keys.count, keys + 1, "column \(index) at y \(y): one key")
                XCTAssertEqual(JSONValue.int(rig.pc.keys.last?["code"]), Int(NaimerColumns.pcCodes[index]),
                               "column \(index) at y \(y): the column's PC key")
                XCTAssertEqual(key.caps.count, 1)
                assertColor(components(key.caps[0].shownColor, traits), components(Palette.lit, traits),
                            "column \(index) at y \(y): the whole column lights")
                for label in key.labels {
                    assertColor(components(label.textColor, traits), components(.label, traits),
                                "column \(index): \(label.text ?? "") at full strength on the lit key")
                }
                key.end("finger")
                XCTAssertEqual(rig.pc.current?.sent("up").count, ups + 1, "column \(index): one release")
                assertColor(components(key.caps[0].shownColor, traits), components(Palette.key, traits),
                            "column \(index): unlit when lifted")
            }
        }
        XCTAssertEqual(rig.host.text, "", "online, nothing is typed before the PC answers")
    }

    func testFingersOnTheSameAndOnOtherColumns() {
        let rig = ControllerRig(width: 428)
        rig.pc.current?.clearSent()
        let q = rig.column(0)
        let w = rig.column(1)
        q.begin("a", at: rig.point(column: 0, row: 0))
        w.begin("b", at: rig.point(column: 1, row: 2))
        q.end("a")
        w.end("b")
        q.begin("c", at: rig.point(column: 0, row: 1))
        q.begin("d", at: rig.point(column: 0, row: 2))
        q.end("c")
        q.end("d")
        let events = (rig.pc.current?.sent ?? []).compactMap { message -> String? in
            guard let t = message["t"] as? String, t == "key" || t == "up" else { return nil }
            return "\(t)\(JSONValue.int(message["code"]) ?? -1)"
        }
        XCTAssertEqual(events, ["key0", "key1", "up0", "up1", "key0", "up0", "key0", "up0"],
                       "two columns overlap in order; a second finger on a column ends the first press")
    }

    // ---- answers

    func testAnswersTypeTheWordAndStaleOnesChangeNothing() {
        let rig = ControllerRig(width: 428)
        for (column, row) in [(3, 2), (7, 0), (0, 1), (2, 2), (0, 1), (8, 0)] {
            rig.tap(column: column, row: row)
            rig.pc.answer(rig.pc.keys.last ?? [:], way: "swallow")
        }
        rig.tap(rig.bottomKey(.space))
        XCTAssertEqual(JSONValue.int(rig.pc.keys.last?["code"]), Int(PCKey.space))
        rig.pc.answer(rig.pc.keys.last ?? [:], way: "edit", d: 0, text: "viação", then: true)
        XCTAssertEqual(rig.host.text, "viação ", "the PC's word, then the space it let through")
        rig.pc.answer(rig.pc.keys.last ?? [:], way: "edit", d: 0, text: "again")
        rig.pc.current?.receive(["id": -3, "way": "edit", "d": 0, "text": "zzz"])
        XCTAssertEqual(rig.host.text, "viação ", "answers already applied or to no key change nothing")

        rig.tap(column: 9, row: 0)
        rig.scheduler.advance(KeyboardSession.answerWait + 0.01)
        XCTAssertEqual(rig.host.text, "viação p", "unanswered: typed as touched")
        XCTAssertTrue(rig.session.typesLiterally, "the PC stalled: separate letters")
        XCTAssertEqual(rig.column(0).caps.count, 3, "QAZ split into three keys")
    }

    // ---- the options for the word being typed

    /// The columns of `word` touched, the PC reading them as it.
    private func type(_ word: String, on rig: ControllerRig) throws {
        try touch(word, on: rig, online: true)
        rig.layout()
    }

    func testTheOptionsTakeTheDigitsPlaceWhileAWordIsTyped() throws {
        for width in [428, 375, 320, 667] as [CGFloat] {
            for style in [UIUserInterfaceStyle.light, .dark] {
                let name = "\(Int(width))pt \(style == .dark ? "dark" : "light")"
                let rig = ControllerRig(width: width, style: style)
                let height = rig.view.bounds.height
                let faces = rig.root.columns.keys.map { $0.convert($0.caps[0].frame, to: rig.view) }
                XCTAssertEqual(rig.options, [], "\(name): no word: the digits")
                XCTAssertFalse(rig.digitRow.isHidden, name)
                try type("obrugado", on: rig)
                XCTAssertEqual(Array(rig.options.prefix(2)), ["obrugado", "obrigado"], "\(name): the reading, then its slip")
                XCTAssertTrue(rig.digitRow.isHidden, "\(name): in the digits' place")
                XCTAssertEqual(rig.view.bounds.height, height, "\(name): the keyboard keeps its height")
                XCTAssertEqual(rig.root.columns.keys.map { $0.convert($0.caps[0].frame, to: rig.view) }, faces,
                               "\(name): the columns do not move")
                let row = rig.root.suggestions
                XCTAssertEqual(row.frame, rig.root.layout.bandArea, "\(name): the whole band")
                for index in 0..<3 {
                    let slot = row.layout.digitsGrid.slot(index, of: 3)
                    for x in [slot.minX + 0.5, slot.midX, slot.maxX - 0.5] {
                        for y in [0.5, row.bounds.midY, row.bounds.height - 0.5] {
                            XCTAssertTrue(rig.hit(CGPoint(x: x, y: y), in: row) === row, "\(name): (\(x), \(y)) of option \(index)")
                        }
                    }
                    let label = row.labels[index]
                    XCTAssertTrue(slot.contains(label.frame), "\(name): option \(index) in its slot")
                    XCTAssertEqual(label.frame.midX, slot.midX, accuracy: 0.51, "\(name): in the middle of it")
                    XCTAssertEqual(label.isAccessibilityElement, label.text != nil, "\(name): VoiceOver finds the options")
                }
                // 123 has the digits, and its panel no option; back on the columns the word is still open
                rig.tap(rig.bottomKey(.plane))
                XCTAssertEqual(rig.options, [], "\(name): none over 123")
                XCTAssertFalse(rig.symbolKey("1").isHidden, "\(name): the digits are there")
                rig.tap(rig.bottomKey(.plane))
                XCTAssertEqual(rig.options.first, "obrugado", "\(name): back")
                rig.tap(rig.bottomKey(.space))
                rig.pc.answer(try XCTUnwrap(rig.pc.keys.last), way: "pass")
                XCTAssertEqual(rig.options, [], "\(name): the word closed: the digits")
                XCTAssertFalse(rig.digitRow.isHidden, name)
                rig.tap(rig.abcKey)
                rig.typeExact("casa")
                XCTAssertEqual(rig.options, [], "\(name): none on ABC")
            }
        }
    }

    func testATouchWritesTheOptionItBeganOn() throws {
        let rig = ControllerRig(width: 375, text: "oi ")
        try type("fe", on: rig)
        let row = rig.root.suggestions
        XCTAssertEqual(Array(rig.options.prefix(2)), ["fe", "vc"])
        // lit while the finger is on it; the PC reads the word otherwise under the finger: nothing moves
        row.begin("finger", at: rig.optionPoint(1))
        XCTAssertFalse(row.light.isHidden, "lit")
        XCTAssertTrue(row.light.frame.contains(rig.optionPoint(1)), "under the option touched")
        let shown = rig.options
        rig.pc.current?.receive(["post": [2, "vc"]])
        XCTAssertEqual(rig.host.text, "oi vc")
        XCTAssertEqual(rig.options, shown, "nothing moves under the finger")
        rig.pc.current?.receive(["post": [2, "fé"]])
        row.end("finger")
        XCTAssertEqual(rig.host.text, "oi vc ", "what was touched, and a space")
        XCTAssertTrue(row.light.isHidden)
        XCTAssertEqual(rig.options, [], "the digits again")
        // a second tap in the same place is not a digit; a moment later it is
        rig.tap(rig.digitKey("5"))
        XCTAssertEqual(rig.pc.keys.count, 2, "a double tap types no digit")
        rig.scheduler.advance(KeyboardSession.secondTap + 0.01)
        rig.tap(rig.digitKey("5"))
        XCTAssertEqual(rig.pc.keys.count, 4, "the PC is told of the space, then of the digit")
        for key in rig.pc.keys.suffix(2) { rig.pc.answer(key, way: "pass") }
        XCTAssertEqual(rig.host.text, "oi vc 5")

        // slid off: nothing; slid back: written
        let slid = ControllerRig(width: 375)
        try type("fe", on: slid)
        let options = slid.root.suggestions
        options.begin("finger", at: slid.optionPoint(1))
        options.move("finger", to: slid.optionPoint(2))
        XCTAssertTrue(options.light.isHidden, "off it")
        options.end("finger")
        XCTAssertEqual(slid.host.text, "fe", "slid off: nothing")
        XCTAssertEqual(slid.options.first, "fe", "the options are still there")
        options.begin("finger", at: slid.optionPoint(1))
        options.move("finger", to: slid.optionPoint(2))
        options.move("finger", to: slid.optionPoint(1))
        options.end("finger")
        XCTAssertEqual(slid.host.text, "vc ", "slid back")

        // the next key down before the finger lifts: the option, then the key; the lift is nothing more
        let fast = ControllerRig(width: 375)
        try type("fe", on: fast)
        fast.root.suggestions.begin("left", at: fast.optionPoint(1))
        fast.tap(column: 1, row: 0)
        fast.layout()
        fast.root.suggestions.end("left")
        fast.pc.answer(try XCTUnwrap(fast.pc.keys.dropLast().last), way: "pass")
        fast.pc.answer(try XCTUnwrap(fast.pc.keys.last), way: "edit", text: "s")
        XCTAssertEqual(fast.host.text, "vc s", "the option, then the letter")
        // two fingers on two options: the first
        fast.root.suggestions.begin("left", at: fast.optionPoint(0))
        let first = try XCTUnwrap(fast.options.first)
        fast.root.suggestions.begin("right", at: fast.optionPoint(1))
        fast.root.suggestions.end("left")
        fast.root.suggestions.end("right")
        XCTAssertEqual(fast.host.text, "vc \(first) ")

        // 123 down before the finger lifts: written; the system takes the touch, or the keyboard goes: nothing
        let plane = ControllerRig(width: 375)
        try type("fe", on: plane)
        plane.root.suggestions.begin("finger", at: plane.optionPoint(1))
        plane.tap(plane.bottomKey(.plane))
        XCTAssertEqual(plane.host.text, "vc ", "before 123")
        let gone = ControllerRig(width: 375)
        try type("fe", on: gone)
        gone.root.suggestions.begin("finger", at: gone.optionPoint(1))
        gone.root.cancelPresses()
        gone.root.suggestions.end("finger")
        XCTAssertEqual(gone.host.text, "fe", "cancelled: nothing")

        // a place with no option: nothing at all
        let alone = ControllerRig(width: 375)
        try type("wdfghwdfgh", on: alone)
        XCTAssertEqual(alone.options.count, 1, "only the reading (\(alone.options))")
        alone.root.suggestions.begin("finger", at: alone.optionPoint(2))
        XCTAssertTrue(alone.root.suggestions.light.isHidden)
        alone.root.suggestions.end("finger")
        XCTAssertEqual(alone.host.text, "wdfghwdfgh")
    }

    func testAMarkTypedNextTakesTheSpaceOfAnOption() throws {
        for (marks, want) in [(["."], "vc."), ([",", "!"], "vc,!"), ([")"], "vc)"), (["("], "vc (")] {
            let rig = ControllerRig(width: 375)
            try type("fe", on: rig)
            rig.root.suggestions.begin("finger", at: rig.optionPoint(1))
            rig.root.suggestions.end("finger")
            XCTAssertEqual(rig.host.text, "vc ")
            let told = rig.pc.keys.count
            rig.tap(rig.bottomKey(.plane))
            for mark in marks { rig.tap(rig.symbolKey(mark)) }
            for key in rig.pc.keys[told...] { rig.pc.answer(key, way: "pass") }
            XCTAssertEqual(rig.host.text, want)
        }
        // the person's own space stays
        let rig = ControllerRig(width: 375)
        try type("fe", on: rig)
        rig.root.suggestions.begin("finger", at: rig.optionPoint(1))
        rig.root.suggestions.end("finger")
        let told = rig.pc.keys.count
        rig.tap(rig.bottomKey(.delete))
        XCTAssertEqual(rig.host.text, "vc")
        rig.tap(rig.bottomKey(.space))
        rig.tap(rig.bottomKey(.plane))
        rig.tap(rig.symbolKey(","))
        for key in rig.pc.keys[told...] { rig.pc.answer(key, way: "pass") }
        XCTAssertEqual(rig.host.text, "vc ,")
    }

    func testAnOptionOnTheIPhoneIsNeverReadAgain() throws {
        let worker = ManualWorker()
        let decoder = FakeDecoder(words: ["fé", "sem"])
        let rig = ControllerRig(width: 320, online: false, mode: .local, localEngine: LocalEngine(worker: worker) { decoder })
        try touch("re", on: rig, online: false)
        XCTAssertEqual(rig.options, [], "nothing before the keys are read")
        worker.runAll()
        XCTAssertEqual(Array(rig.options.prefix(2)), ["fé", "vc"])
        try touch("w", on: rig, online: false)
        XCTAssertEqual(Array(rig.options.prefix(2)), ["fé", "vc"], "a key being read: they stay")
        rig.tap(rig.bottomKey(.delete))
        rig.root.suggestions.begin("finger", at: rig.optionPoint(1))
        worker.runAll()
        rig.root.suggestions.end("finger")
        try touch("wem", on: rig, online: false)
        rig.tap(rig.bottomKey(.enter))
        worker.runAll()
        XCTAssertEqual(rig.host.text, "vc sem\n", "the option as touched, what is typed after it read")
        XCTAssertTrue(rig.session.localSettled)
    }

    // ---- selection, alternatives, Redigitar

    func testSelectingAWordShowsAlternativesAndPickingReplacesIt() {
        let rig = ControllerRig(width: 428, text: "a viação, ok")
        XCTAssertTrue(rig.host.select("viação"))
        rig.selectionChanged()
        XCTAssertTrue(rig.root.stripShown)
        XCTAssertFalse(rig.root.strip.isHidden)
        XCTAssertTrue(rig.root.strip.candidates.contains("viadão"), "got \(rig.root.strip.candidates)")
        XCTAssertFalse(rig.root.strip.retypeChip.isHidden, "Redigitar is offered")
        XCTAssertFalse(rig.session.typesLiterally, "the columns stay whole")
        XCTAssertTrue(rig.digitRow.isHidden, "the strip in the digits' place")
        let stripBottom = rig.root.strip.convert(rig.root.strip.faceRect, to: rig.view).maxY
        for key in rig.root.columns.keys {
            XCTAssertEqual(key.caps.count, 1)
            XCTAssertGreaterThan(key.convert(key.caps[0].frame, to: rig.view).minY, stripBottom,
                                 "the strip does not cover the columns")
        }
        guard let chip = rig.root.strip.chips.first(where: { $0.title == "viadão" }) else {
            return XCTFail("no viadão chip")
        }
        chip.sendActions(for: .touchUpInside)
        XCTAssertEqual(rig.host.text, "a viadão, ok", "only the selection changes")
        rig.selectionChanged()
        XCTAssertFalse(rig.root.stripShown, "the strip goes away")
        rig.scheduler.advance(0.2)
        rig.pc.current?.receive(["post": [6, "viação"]])
        rig.pc.current?.receive(["post": [0, "!"]])
        XCTAssertEqual(rig.host.text, "a viadão, ok", "the PC's late changes do not undo the correction")
    }

    func testRedigitarOpensTheNormalKeyboardOnTheSelectedWord() {
        for online in [true, false] {
            let name = online ? "online" : "no PC"
            let rig = ControllerRig(width: 428, text: "a viação, ok", online: online)
            XCTAssertTrue(rig.host.select("viação,"))
            rig.selectionChanged()
            XCTAssertFalse(rig.root.strip.retypeChip.isHidden, "\(name): Redigitar is offered")
            rig.root.strip.retypeChip.sendActions(for: .touchUpInside)
            rig.layout()
            XCTAssertTrue(rig.session.typesExactly, "\(name): Redigitar opens the normal keyboard")
            XCTAssertTrue(rig.root.columns.isHidden, name)
            XCTAssertFalse(rig.exact.isHidden, name)
            XCTAssertEqual(rig.root.bottom?.row.keys, [.plane, .columns, .space, .enter], name)
            XCTAssertEqual(rig.host.text, "a viação, ok", "\(name): nothing deleted before a letter")
            XCTAssertEqual(rig.host.selected, "viação,", "\(name): the word still selected")
            XCTAssertTrue(rig.root.stripShown, "\(name): its alternatives stay")
            XCTAssertTrue(rig.root.strip.candidates.contains("viadão"), "\(name): got \(rig.root.strip.candidates)")
            XCTAssertTrue(rig.root.strip.retypeChip.isHidden, "\(name): no Redigitar on the normal keyboard")
            let stripBottom = rig.root.strip.convert(rig.root.strip.faceRect, to: rig.view).maxY
            for key in rig.exact.rows.joined() {
                XCTAssertGreaterThan(rig.face(of: key, in: rig.view).minY, stripBottom, "\(name): the strip covers no key")
            }
            let keysBefore = rig.pc.keys.count
            rig.typeExact("viad")
            XCTAssertEqual(rig.host.text, "a viad, ok", "\(name): the first letter replaced only the word")
            XCTAssertFalse(rig.root.stripShown, "\(name): the selection gone, the strip goes")
            XCTAssertTrue(rig.holdAccent("a", "ã").contains("ã"), "\(name): ã held on a")
            rig.typeExact("o")
            XCTAssertEqual(rig.host.text, "a viadão, ok", "\(name): the letters exactly as typed, the comma kept")
            XCTAssertEqual(rig.host.cursor, 8, "\(name): the cursor stays before the comma")
            XCTAssertEqual(rig.pc.keys.count, keysBefore, "\(name): nothing goes to the PC")
            rig.tap(rig.bottomKey(.columns))
            rig.layout()
            XCTAssertFalse(rig.session.typesExactly, "\(name): 10 colunas: the ten columns")
            XCTAssertFalse(rig.root.columns.isHidden, name)
            XCTAssertTrue(rig.exact.isHidden, name)
            XCTAssertEqual(rig.root.bottom?.row.keys, [.shiftLeft, .plane, .space, .shiftRight, .delete, .enter], name)
            XCTAssertEqual(rig.session.typesLiterally, !online, "\(name): whole columns with the PC, letters without")
            if online {
                XCTAssertEqual(rig.pc.current?.sent("above").last?["before"] as? String, "a viadão", "the PC reads the field")
                rig.tap(column: 0, row: 0)
                XCTAssertEqual(JSONValue.int(rig.pc.keys.last?["code"]), 0, "the first touch is the PC's key")
            }
        }
    }

    // ---- the normal keyboard

    func testTheNormalKeyboardHas26KeysOfTheirOwnWithAndWithoutThePC() {
        for width in widths {
            for online in [true, false] {
                let name = "\(Int(width))pt \(online ? "online" : "no PC")"
                let rig = ControllerRig(width: width, text: "bom dia", online: online)
                rig.host.placeCursor(3)
                rig.scheduler.advance(0.2)
                rig.selectionChanged()
                rig.tap(rig.abcKey)
                rig.layout()
                XCTAssertTrue(rig.session.typesExactly, "\(name): ABC opens the normal keyboard")
                XCTAssertTrue(rig.root.columns.isHidden, name)
                XCTAssertFalse(rig.exact.isHidden, name)
                XCTAssertFalse(rig.root.stripShown, "\(name): no strip, no extra bar")
                XCTAssertEqual(rig.root.bottom?.row.keys, [.plane, .columns, .space, .enter], name)
                XCTAssertEqual(rig.bottomKey(.columns).label.text, "10 colunas", name)
                XCTAssertEqual(rig.bottomKey(.columns).accessibilityLabel, "Voltar às 10 colunas", name)
                XCTAssertEqual(rig.exact.letters.map(\.letter).joined(), "qwertyuiopasdfghjklzxcvbnm", name)
                XCTAssertEqual(rig.exact.letters.map { $0.label.text ?? "" }.joined(), "qwertyuiopasdfghjklzxcvbnm", name)

                // staggered rows, faces one gap apart inside the panel; every point of every key's area is that key
                let panel = rig.exact
                let layout = rig.root.layout
                for (r, keys) in panel.rows.enumerated() {
                    var lastMaxX = -CGFloat.infinity
                    for key in keys {
                        let face = rig.face(of: key, in: panel)
                        let what = key.accessibilityIdentifier ?? "?"
                        XCTAssertGreaterThanOrEqual(face.minX - lastMaxX, r == 0 && lastMaxX < 0 ? 0 : layout.columnGap - 0.01,
                                                    "\(name): \(what) apart from the key before")
                        XCTAssertEqual(face.height, panel.grid.rowHeight, accuracy: 0.01, "\(name): \(what) a row tall")
                        XCTAssertGreaterThanOrEqual(face.width, 24, "\(name): \(what) wide enough")
                        XCTAssertTrue(panel.bounds.contains(face), "\(name): \(what) inside the keyboard")
                        lastMaxX = face.maxX
                        let area = key.frame
                        for x in [area.minX + 0.25, face.midX, area.maxX - 0.25] {
                            for y in [area.minY + 0.25, face.midY, area.maxY - 0.25] {
                                XCTAssertTrue(rig.hit(CGPoint(x: x, y: y), in: panel) === key, "\(name): (\(x), \(y)) is \(what)")
                            }
                        }
                    }
                    XCTAssertEqual(keys.first?.frame.minX ?? -1, 0, accuracy: 0.01, "\(name): row \(r) from the left edge")
                    XCTAssertEqual(keys.last?.frame.maxX ?? -1, width, accuracy: 0.01, "\(name): row \(r) to the right edge")
                }
                let q = rig.face(of: rig.letterKey("q"), in: panel)
                let a = rig.face(of: rig.letterKey("a"), in: panel)
                let z = rig.face(of: rig.letterKey("z"), in: panel)
                XCTAssertEqual(a.minX - q.minX, width / 20, accuracy: 0.01, "\(name): A half a key in from Q")
                XCTAssertGreaterThan(z.minX, rig.face(of: rig.exactSpecial("shift"), in: panel).maxX, "\(name): ⇧ left of Z")
                XCTAssertGreaterThan(rig.face(of: rig.exactSpecial("delete"), in: panel).minX,
                                     rig.face(of: rig.letterKey("m"), in: panel).maxX, "\(name): delete right of M")

                // every letter types itself at the cursor, in the middle of the line; nothing to the PC
                let keysBefore = rig.pc.keys.count
                for letter in ExactRows.letters.joined() { rig.tap(rig.letterKey(letter)) }
                XCTAssertEqual(rig.host.text, "bomqwertyuiopasdfghjklzxcvbnm dia", "\(name): every key its letter")
                // Shift: capitals shown and typed once
                rig.tap(rig.exactSpecial("shift"))
                XCTAssertTrue(rig.exactSpecial("shift").lit, "\(name): Shift lit")
                XCTAssertEqual(rig.letterKey("a").label.text, "A", "\(name): capitals shown")
                rig.typeExact("ab")
                XCTAssertEqual(rig.letterKey("a").label.text, "a", "\(name): Shift used once")
                // spaces and return keep the normal keyboard
                rig.typeExact(" x ")
                rig.tap(rig.bottomKey(.enter))
                XCTAssertTrue(rig.session.typesExactly, "\(name): still the normal keyboard")
                XCTAssertEqual(rig.host.text, "bomqwertyuiopasdfghjklzxcvbnmAb x \n dia", name)
                // a held delete repeats until lifted
                let delete = rig.exactSpecial("delete")
                delete.begin("finger", at: CGPoint(x: delete.faceRect.midX, y: delete.faceRect.midY))
                rig.scheduler.advance(KeyboardSession.repeatDelay + 2 * KeyboardSession.repeatEvery + 0.001)
                delete.end("finger")
                rig.scheduler.advance(1)
                XCTAssertEqual(rig.host.text, "bomqwertyuiopasdfghjklzxcvbnmAb dia", "\(name): four deletes, then none")
                // the 123 plane and back to the normal keyboard
                rig.tap(rig.bottomKey(.plane))
                rig.layout()
                XCTAssertFalse(rig.root.symbols?.isHidden ?? true, "\(name): 123")
                XCTAssertTrue(rig.exact.isHidden, name)
                XCTAssertEqual(rig.bottomKey(.plane).label.text, "ABC", "\(name): back to the normal keyboard's letters")
                rig.tap(rig.symbols.turnKey)
                rig.tap(rig.symbolKey("€"))
                XCTAssertTrue(rig.session.typesExactly, "\(name): 123 does not leave the normal keyboard")
                rig.tap(rig.bottomKey(.plane))
                rig.layout()
                XCTAssertFalse(rig.exact.isHidden, "\(name): the normal keyboard again")
                XCTAssertEqual(rig.bottomKey(.plane).label.text, "123", name)
                XCTAssertEqual(rig.host.text, "bomqwertyuiopasdfghjklzxcvbnmAb€ dia", "\(name): € typed exactly")
                XCTAssertEqual(rig.pc.keys.count, keysBefore, "\(name): no key to the PC")

                // 10 colunas: the ten columns, and the first touch is the PC's (online) or its letter (no PC)
                rig.tap(rig.bottomKey(.columns))
                rig.layout()
                XCTAssertFalse(rig.session.typesExactly, name)
                XCTAssertFalse(rig.root.columns.isHidden, name)
                XCTAssertTrue(rig.exact.isHidden, name)
                rig.tap(column: 0, row: 0)
                if online {
                    XCTAssertEqual(rig.pc.current?.sent("above").last?["before"] as? String,
                                   "bomqwertyuiopasdfghjklzxcvbnmAb€", "\(name): the PC reads the field at the cursor")
                    XCTAssertEqual(JSONValue.int(rig.pc.keys.last?["code"]), 0, "\(name): the first touch is the PC's key")
                } else {
                    XCTAssertEqual(rig.host.text, "bomqwertyuiopasdfghjklzxcvbnmAb€q dia", "\(name): the letter touched")
                }
            }
        }
    }

    func testHoldingALetterOffersItsAccentsInsideTheKeyboard() {
        for width in widths {
            for style in [UIUserInterfaceStyle.light, .dark] {
                let name = "\(Int(width))pt \(style == .dark ? "dark" : "light")"
                let rig = ControllerRig(width: width, style: style)
                rig.tap(rig.abcKey)
                rig.layout()
                var typed = ""
                for (letter, accent) in [("a", "ã"), ("c", "ç"), ("e", "é"), ("o", "õ"), ("u", "ú"), ("i", "í"), ("n", "ñ")] {
                    let key = rig.letterKey(letter)
                    key.begin("finger", at: CGPoint(x: key.faceRect.midX, y: key.faceRect.midY))
                    XCTAssertNil(key.accents, "\(name): no accents before the hold")
                    rig.scheduler.advance(ExactLetterView.holdDelay + 0.01)
                    guard let popup = key.accents else {
                        XCTFail("\(name): \(letter) held shows its accents")
                        key.end("finger")
                        continue
                    }
                    XCTAssertEqual(Set(popup.variants), Set(ExactRows.accents[letter] ?? []), name)
                    XCTAssertEqual(popup.chosen, letter, "\(name): the letter itself under the finger at first")
                    let shown = popup.convert(popup.bounds, to: rig.view)
                    XCTAssertTrue(rig.view.bounds.insetBy(dx: -0.5, dy: -0.5).contains(shown),
                                  "\(name): \(letter)'s accents inside the keyboard (\(shown))")
                    guard let index = popup.variants.firstIndex(of: accent) else {
                        XCTFail("\(name): \(accent) offered")
                        key.end("finger")
                        continue
                    }
                    let cell = CGPoint(x: AccentPopup.inset + (CGFloat(index) + 0.5) * popup.cellWidth, y: popup.bounds.midY)
                    key.move("finger", to: popup.convert(cell, to: key))
                    XCTAssertEqual(popup.chosen, accent, "\(name): the finger slid to \(accent)")
                    key.end("finger")
                    XCTAssertNil(key.accents, "\(name): the accents go when it lifts")
                    XCTAssertNil(popup.superview, name)
                    typed += accent
                }
                XCTAssertEqual(rig.host.text, typed, "\(name): each accent typed once, as chosen")
                // a quick tap: the letter, no accents; a press the keyboard cancels: nothing
                rig.tap(rig.letterKey("a"))
                let key = rig.letterKey("e")
                key.begin("finger", at: CGPoint(x: key.faceRect.midX, y: key.faceRect.midY))
                rig.scheduler.advance(ExactLetterView.holdDelay + 0.01)
                key.cancelPress()
                XCTAssertNil(key.accents, name)
                XCTAssertEqual(rig.host.text, typed + "a", "\(name): a tap types its letter, a cancelled hold nothing")
                // with Shift, capitals
                rig.tap(rig.exactSpecial("shift"))
                rig.holdAccent("a", "ã")
                XCTAssertEqual(rig.host.text, typed + "aÃ", "\(name): Shift and an accent")
            }
        }
    }

    func testTheNormalKeyboardWaitsForThePCsLastAnswersAndTakesNoLateChange() {
        let rig = ControllerRig(width: 375)
        rig.tap(column: 3, row: 2)
        rig.tap(column: 7, row: 0)
        let keys = rig.pc.keys
        rig.tap(rig.abcKey)
        rig.layout()
        rig.typeExact("x")
        XCTAssertEqual(rig.host.text, "", "its key waits for the columns' keys before it")
        rig.pc.answer(keys[0], way: "edit", text: "v")
        rig.pc.answer(keys[1], way: "edit", d: 1, text: "vi")
        XCTAssertEqual(rig.host.text, "vix", "the PC's answers, then the normal keyboard's key")
        rig.pc.current?.receive(["post": [3, "XYZ"]])
        XCTAssertEqual(rig.host.text, "vix", "no late change from the PC")
        rig.pc.current?.drop()
        rig.scheduler.advance(Link.retryAfter)
        rig.pc.connect()
        rig.typeExact("y")
        XCTAssertEqual(rig.host.text, "vixy", "the PC back: still the normal keyboard")
        XCTAssertTrue(rig.session.typesExactly)
        XCTAssertEqual(rig.pc.keys.count, 0, "no key to the new connection")
    }

    func testAWordSelectedOnTheNormalKeyboardKeepsItsAlternatives() {
        let rig = ControllerRig(width: 428, text: "a viação, ok")
        rig.tap(rig.abcKey)
        XCTAssertTrue(rig.host.select("viação"))
        rig.selectionChanged()
        XCTAssertTrue(rig.session.typesExactly, "the normal keyboard stays up")
        XCTAssertTrue(rig.root.stripShown, "the alternatives show")
        XCTAssertTrue(rig.root.strip.retypeChip.isHidden, "no Redigitar: the letters already replace the word")
        guard let chip = rig.root.strip.chips.first(where: { $0.title == "viadão" }) else {
            return XCTFail("no viadão chip")
        }
        chip.sendActions(for: .touchUpInside)
        XCTAssertEqual(rig.host.text, "a viadão, ok", "only the selection changes")
        XCTAssertTrue(rig.session.typesExactly, "and the normal keyboard stays up")
    }

    func testOfflineEveryLetterIsItsOwnKeyInTheSamePlace() {
        for width in [428, 375] as [CGFloat] {
            let rig = ControllerRig(width: width, online: false)
            XCTAssertTrue(rig.session.typesLiterally)
            XCTAssertTrue(rig.digitRow.isHidden, "\(Int(width))pt: no digit row over separate letters")
            for key in rig.root.columns.keys {
                for label in key.labels {
                    XCTAssertEqual(label.font.pointSize, rig.root.layout.letterFontSize, "separate letters all one size")
                }
            }
            var expected = ""
            for (index, letters) in NaimerColumns.columnLetters.enumerated() {
                let key = rig.column(index)
                XCTAssertEqual(key.caps.count, letters.count)
                for row in 0..<KeyboardLayout.rows(ofColumn: index) {
                    XCTAssertTrue(rig.hit(rig.point(column: index, row: row), in: key) === key,
                                  "\(Int(width))pt: row \(row) of \(letters.joined()) is its column")
                    rig.tap(column: index, row: row)
                    expected += letters[min(row, letters.count - 1)]
                }
                if index >= 7, let last = key.caps.last {
                    XCTAssertEqual(last.frame.maxY, key.grid.upperFaceBottom, accuracy: 0.01,
                                   "\(Int(width))pt: \(letters.last ?? "") stops above the ABC key")
                }
            }
            XCTAssertFalse(rig.abcKey.isHidden, "the ABC key without the PC too")
            XCTAssertEqual(rig.host.text, expected, "\(Int(width))pt: each row types its letter; P's two rows type P")
            let key = rig.column(0)
            let traits = rig.view.traitCollection
            key.begin("finger", at: rig.point(column: 0, row: 2))
            assertColor(components(key.caps[2].shownColor, traits), components(Palette.lit, traits), "Z lights")
            assertColor(components(key.caps[0].shownColor, traits), components(Palette.key, traits), "Q does not")
            key.end("finger")
        }
    }

    // ---- bottom row and planes

    func testShiftDeleteAndThe123Plane() {
        let rig = ControllerRig(width: 428, text: "ab")
        rig.tap(rig.bottomKey(.shiftLeft))
        XCTAssertTrue(rig.bottomKey(.shiftLeft).lit && rig.bottomKey(.shiftRight).lit, "Shift lit")
        XCTAssertEqual(rig.column(0).labels.map { $0.text ?? "" }, ["Q", "A", "Z"], "capitals shown")
        rig.tap(column: 0, row: 0)
        XCTAssertEqual(JSONValue.int(rig.pc.keys.last?["mods"]), 1, "the next key goes with Shift")
        XCTAssertFalse(rig.bottomKey(.shiftLeft).lit, "used once")
        XCTAssertEqual(rig.column(0).labels.map { $0.text ?? "" }, ["q", "a", "z"])

        let delete = rig.bottomKey(.delete)
        delete.begin("finger", at: CGPoint(x: delete.faceRect.midX, y: delete.faceRect.midY))
        rig.scheduler.advance(KeyboardSession.repeatDelay + KeyboardSession.repeatEvery + 0.001)
        delete.end("finger")
        let deletes = rig.pc.keys.filter { JSONValue.int($0["code"]) == Int(PCKey.delete) }
        XCTAssertEqual(deletes.count, 3, "held delete repeats")

        let held = rig.column(4)
        held.begin("finger", at: rig.point(column: 4, row: 1))
        let ups = rig.pc.current?.sent("up").count ?? 0
        rig.tap(rig.bottomKey(.plane))
        rig.layout()
        XCTAssertEqual(rig.pc.current?.sent("up").count, ups + 1, "a column held when the plane changes is released")
        XCTAssertTrue(rig.root.columns.isHidden)
        XCTAssertEqual(rig.bottomKey(.plane).label.text, "ABC", "back to the letters")
        XCTAssertEqual(rig.bottomKey(.plane).accessibilityLabel, "Voltar às 10 colunas", "which are the ten columns")
        let hit = rig.view.hitTest(CGPoint(x: 5, y: rig.root.layout.keysArea.midY), with: nil) as? KeyView
        XCTAssertNotNil(hit, "the 123 plane takes the touches")
        rig.tap(rig.bottomKey(.plane))
        XCTAssertFalse(rig.root.columns.isHidden)
        XCTAssertFalse(rig.session.typesExactly, "ABC there goes back to the columns, not to the normal keyboard")
    }

    // ---- the special characters

    func testTheSpecialCharactersPanelsAreLaidOutAsTheIPhones() {
        for width in [428, 390, 375, 320, 667, 926] as [CGFloat] {
            for globe in [false, true] {
                for exact in [false, true] {
                    let rig = ControllerRig(width: width, globe: globe)
                    if exact { rig.tap(rig.abcKey) }
                    rig.layout()
                    let height = rig.view.bounds.height
                    let plane = rig.bottomKey(.plane).convert(rig.bottomKey(.plane).bounds, to: rig.view)
                    rig.tap(rig.bottomKey(.plane))
                    rig.layout()
                    XCTAssertEqual(rig.view.bounds.height, height, "\(width): the keyboard does not change height")
                    XCTAssertEqual(rig.root.bottom?.row.keys, globe ? [.plane, .globe, .space, .enter] : [.plane, .space, .enter])
                    XCTAssertTrue(rig.view.hitTest(CGPoint(x: plane.midX, y: plane.midY), with: nil) === rig.bottomKey(.plane),
                                  "\(width): ABC where 123 was")
                    for page in SymbolPage.allCases {
                        let name = "\(Int(width))pt \(exact ? "ABC" : "columns") \(page)"
                        XCTAssertEqual(rig.symbols.page, page, name)
                        let panel = rig.symbols
                        XCTAssertEqual(panel.rows.map { $0.map { $0.label.text ?? "" } },
                                       SymbolPlane.rows(page).map { $0.map(\.text) }
                                       + [[page == .numbers ? "#+=" : "123"] + SymbolPlane.marks.map(\.text) + [""]], name)
                        for (r, keys) in panel.rows.enumerated() {
                            var lastMaxX = -CGFloat.infinity
                            for key in keys {
                                let what = "\(name): \(key.accessibilityIdentifier ?? "?")"
                                let face = rig.face(of: key, in: panel)
                                XCTAssertGreaterThanOrEqual(face.minX - lastMaxX, rig.root.layout.columnGap - 0.01, "\(what) apart")
                                XCTAssertEqual(face.minY, panel.grid.rowTop(r), accuracy: 0.01, what)
                                XCTAssertEqual(face.height, panel.grid.rowHeight, accuracy: 0.01, what)
                                XCTAssertTrue(panel.bounds.contains(face), "\(what) inside the keyboard")
                                lastMaxX = face.maxX
                                for x in [key.frame.minX + 0.25, face.midX, key.frame.maxX - 0.25] {
                                    for y in [key.frame.minY + 0.25, face.midY, key.frame.maxY - 0.25] {
                                        XCTAssertTrue(rig.hit(CGPoint(x: x, y: y), in: panel) === key, "(\(x), \(y)) is \(what)")
                                    }
                                }
                                XCTAssertTrue(key.isAccessibilityElement && key.accessibilityTraits.contains(.keyboardKey), what)
                                XCTAssertFalse((key.accessibilityLabel ?? "").isEmpty, "\(what) has a name")
                                XCTAssertFalse(key.isHidden, what)
                                // the whole title shows (a label shrinks at most to its minimum scale)
                                XCTAssertLessThanOrEqual(key.label.intrinsicContentSize.width * key.label.minimumScaleFactor,
                                                         key.label.bounds.width, "\(what) not cut")
                            }
                            XCTAssertEqual(keys.last?.frame.maxX ?? -1, width, accuracy: 0.01, "\(name): row \(r) to the edge")
                        }
                        XCTAssertEqual(panel.subviews.filter { !$0.isHidden }.count, 27, "\(name): only this panel's keys show")
                        rig.tap(panel.turnKey)
                        rig.layout()
                    }
                    XCTAssertEqual(rig.symbols.page, .numbers, "123 turns back")
                    XCTAssertEqual(rig.symbols.turnKey.accessibilityLabel, "Mais símbolos")
                }
            }
        }
    }

    /// Every character of both panels, from the ten columns (the PC, the iPhone's decoder, neither) and from ABC: typed
    /// exactly, and ABC back to the keyboard it came from.
    func testEverySpecialCharacterTypesItselfFromTheColumnsAndFromABC() {
        enum Reader: CaseIterable { case pc, decoder, nobody }
        for width in [428, 320] as [CGFloat] {
            for reader in Reader.allCases {
                for exact in [false, true] {
                    let name = "\(Int(width))pt \(reader) \(exact ? "ABC" : "columns")"
                    let worker = ManualWorker()
                    let engine = LocalEngine(worker: worker) { FakeDecoder() }
                    let rig = ControllerRig(width: width, online: reader == .pc, mode: reader == .decoder ? .local : .pc,
                                            localEngine: reader == .decoder ? engine : nil)
                    if exact { rig.tap(rig.abcKey) }
                    let bottom = rig.root.bottom?.row.keys
                    let literally = rig.session.typesLiterally
                    // an armed Shift changes no character, and is used up by the first
                    rig.tap(exact ? rig.exactSpecial("shift") : rig.bottomKey(.shiftLeft))
                    XCTAssertTrue(rig.session.shiftLit, name)
                    rig.tap(rig.bottomKey(.plane))
                    var expected = ""
                    var answered = 0
                    for page in SymbolPage.allCases {
                        for symbol in SymbolPlane.rows(page).joined() + SymbolPlane.marks {
                            rig.tap(rig.symbolKey(symbol.text))
                            XCTAssertFalse(rig.session.shiftLit, "\(name): Shift used up")
                            expected += symbol.text
                            while answered < rig.pc.keys.count {
                                rig.pc.answer(rig.pc.keys[answered], way: "pass")
                                answered += 1
                            }
                        }
                        rig.tap(rig.symbols.turnKey)
                    }
                    rig.tap(rig.bottomKey(.space))
                    while answered < rig.pc.keys.count {
                        rig.pc.answer(rig.pc.keys[answered], way: "pass")
                        answered += 1
                    }
                    worker.runAll()
                    XCTAssertEqual(rig.host.text, expected + " ", "\(name): each exactly")
                    XCTAssertTrue(rig.root.showsSymbols, "\(name): the panel stays until ABC")
                    rig.tap(rig.bottomKey(.plane))
                    rig.layout()
                    XCTAssertFalse(rig.root.showsSymbols, name)
                    XCTAssertEqual(rig.session.typesExactly, exact, "\(name): the same keyboard as before")
                    XCTAssertEqual(rig.session.typesLiterally, literally, "\(name): read as before")
                    XCTAssertEqual(rig.root.columns.isHidden, exact, name)
                    XCTAssertEqual(rig.exact.isHidden, !exact, name)
                    XCTAssertEqual(rig.root.bottom?.row.keys, bottom, "\(name): its bottom row again")
                    XCTAssertEqual(rig.exact.key("a")?.label.text, "a", "\(name): no Shift left over")
                }
            }
        }
    }

    func testKeysHeldAcrossThePanelsAreNeitherLostNorRepeated() {
        // the PC has not answered the column yet: its letter, the character, the next column, in order
        let rig = ControllerRig(width: 375)
        rig.tap(column: 0, row: 2)
        rig.tap(rig.bottomKey(.plane))
        rig.tap(rig.symbols.turnKey)
        rig.tap(rig.symbolKey("%"))
        rig.tap(rig.bottomKey(.plane))
        rig.tap(column: 1, row: 0)
        XCTAssertEqual(rig.host.text, "", "waiting for the PC")
        rig.pc.answer(rig.pc.keys[0], way: "edit", text: "a")
        XCTAssertEqual(rig.host.text, "a%")
        rig.pc.answer(rig.pc.keys.last ?? [:], way: "edit", text: "s")
        XCTAssertEqual(rig.host.text, "a%s", "in the order touched")
        rig.tap(rig.bottomKey(.plane))
        XCTAssertEqual(rig.symbols.page, .numbers, "123 opens on the numbers, whatever showed last")

        // a held delete goes on as the panel turns, and stops as the letters come back
        let abc = ControllerRig(width: 375, text: "0123456789", online: false)
        abc.tap(abc.abcKey)
        abc.tap(abc.bottomKey(.plane))
        let delete = abc.symbolsDelete
        XCTAssertEqual(delete.accessibilityLabel, "Apagar")
        delete.begin("finger", at: CGPoint(x: delete.faceRect.midX, y: delete.faceRect.midY))
        abc.scheduler.advance(KeyboardSession.repeatDelay + 0.001)
        XCTAssertEqual(abc.host.text, "01234567", "held, it repeats")
        abc.tap(abc.symbols.turnKey)
        abc.scheduler.advance(KeyboardSession.repeatEvery)
        XCTAssertEqual(abc.host.text, "0123456", "still held after the panel turns")
        abc.tap(abc.bottomKey(.plane))
        abc.scheduler.advance(2)
        delete.end("finger")
        XCTAssertEqual(abc.host.text, "0123456", "gone with its panel, it stops")

        // a letter of the normal keyboard still down as 123 goes down: typed once, before the character
        let key = abc.letterKey("k")
        key.begin("finger", at: CGPoint(x: key.faceRect.midX, y: key.faceRect.midY))
        abc.tap(abc.bottomKey(.plane))
        key.end("finger")
        abc.tap(abc.symbolKey("?"))
        XCTAssertEqual(abc.host.text, "0123456k?")
        // the accents are still on ABC
        abc.tap(abc.bottomKey(.plane))
        abc.layout()
        XCTAssertTrue(abc.holdAccent("a", "ã").contains("á"))
        XCTAssertEqual(abc.host.text, "0123456k?ã")

        // a character held as the panel turns lets go: the PC is told once
        let online = ControllerRig(width: 375)
        online.tap(online.bottomKey(.plane))
        let held = online.symbolKey("7")
        held.begin("finger", at: CGPoint(x: held.faceRect.midX, y: held.faceRect.midY))
        online.tap(online.symbols.turnKey)
        held.end("finger")
        XCTAssertEqual(online.pc.current?.sent("up").count, 1, "one release")
        XCTAssertEqual(online.pc.keys.count, 1, "one key")
    }

    func testTheStripOverTheSpecialCharactersCoversNoKey() {
        for width in [428, 320, 667] as [CGFloat] {
            let rig = ControllerRig(width: width, text: "a viação, ok")
            rig.tap(rig.bottomKey(.plane))
            XCTAssertTrue(rig.host.select("viação"))
            rig.selectionChanged()
            XCTAssertTrue(rig.root.stripShown)
            let bottom = rig.root.strip.convert(rig.root.strip.faceRect, to: rig.view).maxY
            for key in rig.symbols.rows.joined() {
                let face = rig.face(of: key, in: rig.view)
                XCTAssertGreaterThan(face.minY, bottom, "\(Int(width))pt: the strip clear of \(key.accessibilityIdentifier ?? "?")")
                XCTAssertGreaterThan(face.height, key.style == .letter ? key.label.font.capHeight + 4 : 0)
            }
            rig.tap(rig.symbolKey("("))
            rig.pc.answer(rig.pc.keys.last ?? [:], way: "pass")
            XCTAssertEqual(rig.host.text, "a (, ok", "over a selection it replaces it")
        }
    }

    // ---- the iPhone's decoder

    func testLocalModeKeepsWholeColumnsAndAppliesTheDecodersAnswers() throws {
        let worker = ManualWorker()
        let decoder = FakeDecoder(words: ["venda", "sem"])
        let engine = LocalEngine(worker: worker) { decoder }
        let rig = ControllerRig(width: 428, online: false, mode: .local, localEngine: engine)
        XCTAssertEqual(rig.pc.connections.count, 0, "Só no iPhone: the PC is never dialled")
        XCTAssertTrue(rig.session.isLocal)
        XCTAssertFalse(rig.session.typesLiterally)
        for key in rig.root.columns.keys { XCTAssertEqual(key.caps.count, 1, "local: \(key.letters.joined()) is whole") }
        // f, d, h, c, q: anywhere in RFV, EDC, YHN, EDC, QAZ
        for (column, row) in [(3, 1), (2, 1), (5, 1), (2, 2), (0, 0)] { rig.tap(column: column, row: row) }
        XCTAssertEqual(rig.host.text, "fdhcq", "the letters touched, at once")
        XCTAssertEqual(worker.waiting, 2, "the load and one decode; the other keys wait for its answer")
        worker.runAll()
        XCTAssertEqual(decoder.calls.map(\.keys), ["t", "teyea"])
        XCTAssertEqual(rig.host.text, "venda", "the decoder's answer replaces the run")
        rig.tap(rig.bottomKey(.space))
        for (column, row) in [(1, 0), (2, 1), (6, 2)] { rig.tap(column: column, row: row) }
        rig.tap(rig.bottomKey(.enter))
        XCTAssertEqual(rig.host.text, "venda wdm", "return waits for the run's answer")
        try saveShot(rig.snapshot(), "428-light-local")
        worker.runAll()
        XCTAssertEqual(rig.host.text, "venda sem\n", "the run decoded, then return")
        XCTAssertTrue(rig.session.localSettled)

        XCTAssertTrue(rig.host.select("venda"))
        rig.selectionChanged()
        XCTAssertTrue(rig.root.stripShown, "alternatives in local mode too")
        XCTAssertFalse(rig.root.strip.retypeChip.isHidden)
    }

    /// Touches the columns of `word`, the PC (when it is there) reading them as those letters.
    private func touch(_ word: String, on rig: ControllerRig, online: Bool) throws {
        for (count, character) in word.enumerated() {
            let column = try XCTUnwrap(NaimerColumns.column(for: character))
            rig.tap(column: column, row: count % NaimerColumns.columnLetters[column].count)
            if online {
                rig.pc.answer(try XCTUnwrap(rig.pc.keys.last), way: "edit", d: count, text: String(word.prefix(count + 1)))
            }
        }
    }

    func testASlipIsCorrectedByTheSpaceAndTakenBackByDelete() throws {
        let rig = ControllerRig(width: 428)
        try touch("obrugado", on: rig, online: true)
        XCTAssertEqual(rig.host.text, "obrugado", "nothing before the word is closed")
        rig.tap(rig.bottomKey(.space))
        rig.pc.answer(try XCTUnwrap(rig.pc.keys.last), way: "pass")
        XCTAssertEqual(rig.host.text, "obrigado ", "with the PC: corrected in the field")
        try saveShot(rig.snapshot(), "428-light-corrected")
        let sent = rig.pc.keys.count
        rig.tap(rig.bottomKey(.delete))
        XCTAssertEqual(rig.host.text, "obrugado ", "the delete key takes it back")
        XCTAssertEqual(rig.pc.keys.count, sent, "with no key to the PC")
        try touch("obrugado", on: rig, online: true)
        rig.tap(rig.bottomKey(.space))
        rig.pc.answer(try XCTUnwrap(rig.pc.keys.last), way: "pass")
        XCTAssertEqual(rig.host.text, "obrugado obrugado ", "and the word is left alone from then on")

        // selected, it is offered what it may have been
        XCTAssertTrue(rig.host.select("obrugado"))
        rig.selectionChanged()
        XCTAssertEqual(rig.root.strip.candidates.first, "obrigado", "got \(rig.root.strip.candidates)")
        try saveShot(rig.snapshot(), "428-light-typo-offered")
        let chip = try XCTUnwrap(rig.root.strip.chips.first { $0.title == "obrigado" })
        chip.sendActions(for: .touchUpInside)
        XCTAssertEqual(rig.host.text, "obrigado obrugado ", "and picking it replaces the word")

        // the normal keyboard types what is touched
        let exact = ControllerRig(width: 428)
        exact.tap(exact.abcKey)
        for letter in "obrugado" { exact.tap(exact.letterKey(String(letter))) }
        exact.tap(exact.bottomKey(.space))
        XCTAssertEqual(exact.host.text, "obrugado ", "never on ABC")
    }

    func testASlipIsCorrectedOnTheIPhoneBeforeReturn() throws {
        let worker = ManualWorker()
        let decoder = FakeDecoder(words: ["obrigado"])
        let rig = ControllerRig(width: 320, style: .dark, online: false, mode: .local,
                                localEngine: LocalEngine(worker: worker) { decoder })
        try touch("obrugado", on: rig, online: false)
        worker.runAll()
        let typed = rig.host.text
        rig.tap(rig.bottomKey(.space))
        worker.runAll()
        XCTAssertEqual(rig.host.text, "obrigado ", "corrected, and read again by the decoder")
        try saveShot(rig.snapshot(), "320-dark-corrected-local")
        rig.tap(rig.bottomKey(.delete))
        worker.runAll()
        XCTAssertEqual(rig.host.text, typed + " ", "the delete key takes it back")

        let sending = ControllerRig(width: 320, online: false, mode: .local,
                                    localEngine: LocalEngine(worker: worker) { decoder })
        try touch("obrugado", on: sending, online: false)
        sending.tap(sending.bottomKey(.enter))
        XCTAssertFalse(sending.host.text.contains("\n"), "return waits")
        worker.runAll()
        XCTAssertEqual(sending.host.text, "obrigado\n", "corrected before the return")
    }

    /// How far across its column a key is touched reaches the corrector, at every width; how high never matters.
    func testTheHorizontalPlaceOfATouchReachesTheCorrectorAndTheHeightDoesNot() throws {
        for width in [320, 390, 428] as [CGFloat] {
            let rig = ControllerRig(width: width)
            for index in 0..<10 {
                let key = rig.column(index)
                let typed = key.onPress
                var offsets: [Double?] = []
                key.onPress = { _, offset in offsets.append(offset) }
                let parts = [0.05, 0.5, 0.95] as [CGFloat]
                for part in parts {
                    for y in [1, key.bounds.midY, key.bounds.height - 1] {
                        key.begin("finger", at: CGPoint(x: key.bounds.width * part, y: y))
                        key.end("finger")
                    }
                }
                key.onPress = typed
                for (n, offset) in offsets.enumerated() {
                    XCTAssertEqual(try XCTUnwrap(offset), Double(parts[n / 3]) - 0.5, accuracy: 1e-6, "column \(index), \(width)pt")
                }
            }

            // doce and você are one column apart in their first key
            for (part, want) in [(0.5, "doce "), (0.95, "você ")] as [(CGFloat, String)] {
                let worker = ManualWorker()
                let decoder = FakeDecoder(words: ["doce", "você"])
                let phone = ControllerRig(width: width, online: false, mode: .local,
                                          localEngine: LocalEngine(worker: worker) { decoder })
                for (n, character) in "doce".enumerated() {
                    let key = phone.column(try XCTUnwrap(NaimerColumns.column(for: character)))
                    key.begin("finger", at: CGPoint(x: key.bounds.width * (n == 0 ? part : 0.5), y: key.bounds.height * CGFloat(n) / 4))
                    key.end("finger")
                }
                phone.tap(phone.bottomKey(.space))
                worker.runAll()
                XCTAssertEqual(phone.host.text, want, "\(width)pt: d touched at \(part) of its column")
            }
        }
        // separate letters type themselves wherever they are touched
        let literal = ControllerRig(width: 390, online: false, mode: .pc)
        XCTAssertTrue(literal.session.typesLiterally)
        let key = literal.column(2)
        key.begin("finger", at: CGPoint(x: key.bounds.width * 0.95, y: key.grid.rowCenterY(1)))
        key.end("finger")
        XCTAssertEqual(literal.host.text, "d")
    }

    func testRealDecoderTypesAPhraseAndIsMeasured() throws {
        guard let url = Bundle(for: KeyboardControllerTests.self).url(forResource: "naimer", withExtension: "bin") else {
            throw XCTSkip("no tiny/naimer.bin in this build: the public workflow carries no weights")
        }
        let before = footprintMB()
        var timed: TimedDecoder?
        let engine = LocalEngine(worker: QueueWorker()) {
            let decoder = TimedDecoder(try LocalEngine.decoder(at: url))
            timed = decoder
            return decoder
        }
        let rig = ControllerRig(width: 390, online: false, mode: .local, localEngine: engine)
        XCTAssertEqual(engine.state, .idle, "the keyboard showing does not load the weights")
        XCTAssertNil(timed, "nothing loaded before a key")

        // a public sentence, typed as a person would: Shift for the capital, a column anywhere for each letter. The
        // first key loads the weights too: its time is the load's.
        let sentence = "Amanhã a gente se vê na escola"
        var keyMs: [Double] = []
        var loadMs = 0.0
        var loaded = before
        var touched = ""
        var first = true
        for character in sentence {
            let start = Date()
            if character == " " {
                rig.tap(rig.bottomKey(.space))
                touched += " "
            } else {
                if character.isUppercase { rig.tap(rig.bottomKey(.shiftLeft)) }
                let column = try XCTUnwrap(NaimerColumns.column(for: Character(character.lowercased())))
                rig.tap(column: column, row: 0)
                let letter = NaimerColumns.columnLetters[column][0]
                touched += character.isUppercase ? letter.uppercased() : letter
            }
            XCTAssertTrue(spin(timeout: first ? 30 : 5) { rig.session.localSettled }, "decoded after \(character)")
            if first {
                first = false
                XCTAssertEqual(engine.state, .ready, "LocalEngine.decoder(at:) reads tiny/naimer.bin")
                loadMs = Date().timeIntervalSince(start) * 1000
                loaded = footprintMB()
            } else {
                keyMs.append(Date().timeIntervalSince(start) * 1000)
            }
        }
        let after = footprintMB()
        let typed = Array(rig.host.text)
        XCTAssertEqual(typed.count, sentence.count, "one character per key")
        XCTAssertNotEqual(rig.host.text, touched, "read by the decoder, not the touches echoed")
        for (got, want) in zip(typed, sentence) {
            // the same compact key: the column typed, with the case Shift gave it (a space stays a space)
            XCTAssertEqual(LocalRun.key(for: got) ?? got, LocalRun.key(for: want) ?? want, "\(got) reads the key typed for \(want)")
        }

        let sorted = keyMs.sorted()
        let p95 = sorted[min(sorted.count - 1, Int(Double(sorted.count) * 0.95))]
        let decodes = timed?.milliseconds ?? []
        let metrics: [String: Any] = [
            "loadMs": loadMs, "keys": keyMs.count, "keyMeanMs": keyMs.reduce(0, +) / Double(keyMs.count),
            "keyP95Ms": p95, "keyMaxMs": sorted.last ?? 0, "decodes": decodes.count,
            "decodeMeanMs": decodes.isEmpty ? 0 : decodes.reduce(0, +) / Double(decodes.count),
            "footprintBeforeMB": before, "footprintLoadedMB": loaded, "footprintAfterMB": after,
            "modelMB": Double((try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0) / 1_048_576,
            "exact": rig.host.text == sentence,
        ]
        let json = try JSONSerialization.data(withJSONObject: metrics, options: [.prettyPrinted, .sortedKeys])
        try json.write(to: shotsDirectory().appendingPathComponent("local-metrics.json"))
        let attachment = XCTAttachment(data: json, uniformTypeIdentifier: "public.json")
        attachment.name = "local-metrics"
        attachment.lifetime = .keepAlways
        add(attachment)
        print("local decoder: \(String(decoding: json, as: UTF8.self))")
        try saveShot(rig.snapshot(), "390-light-local-real")
        // the Simulator runs on the Mac's CPU; these bounds catch a decoder that would not fit an iPhone at all
        XCTAssertLessThan(p95, 250, "p95 per key")
        XCTAssertLessThan(after - before, 60, "memory the decoder adds (an extension has ~60–70 MB in all)")
    }

    // ---- screenshots

    private func shotsDirectory() throws -> URL {
        let directory = ProcessInfo.processInfo.environment["NAIMER_SHOTS"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("naimer-shots")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    private func saveShot(_ image: UIImage, _ name: String) throws {
        let data = try XCTUnwrap(image.pngData(), name)
        try data.write(to: shotsDirectory().appendingPathComponent("keyboard-\(name).png"))
        let attachment = XCTAttachment(image: image)
        attachment.name = "keyboard-\(name)"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testScreenshots() throws {
        let directory = try shotsDirectory()
        let select: (ControllerRig) -> Void = { rig in
            rig.host.set("a viação, ok")
            _ = rig.host.select("viação")
            rig.selectionChanged()
        }
        let redigitar: (ControllerRig) -> Void = { rig in
            select(rig)
            rig.root.strip.retypeChip.sendActions(for: .touchUpInside)
        }
        let abc: (ControllerRig) -> Void = { rig in rig.tap(rig.abcKey) }
        let abcShift: (ControllerRig) -> Void = { rig in
            abc(rig)
            rig.tap(rig.exactSpecial("shift"))
        }
        let numbers: (ControllerRig) -> Void = { rig in rig.tap(rig.bottomKey(.plane)) }
        let moreSymbols: (ControllerRig) -> Void = { rig in
            numbers(rig)
            rig.tap(rig.symbols.turnKey)
        }
        let accents: (String) -> (ControllerRig) -> Void = { letter in
            { rig in
                abc(rig)
                rig.layout()
                let key = rig.letterKey(letter)
                key.begin("finger", at: CGPoint(x: key.faceRect.midX, y: key.faceRect.midY))
                rig.scheduler.advance(ExactLetterView.holdDelay + 0.01)
            }
        }
        var cases: [(name: String, width: CGFloat, style: UIUserInterfaceStyle, setup: (ControllerRig) -> Void)] = []
        let options: (String, Int?) -> (ControllerRig) -> Void = { word, pressed in
            { rig in
                try? self.type(word, on: rig)
                if let pressed { rig.root.suggestions.begin("finger", at: rig.optionPoint(pressed)) }
            }
        }
        for width in [428, 375, 320] as [CGFloat] {
            for style in [UIUserInterfaceStyle.light, .dark] {
                let prefix = "\(Int(width))-\(style == .dark ? "dark" : "light")"
                cases += [
                    ("\(prefix)-options", width, style, options("obrugado", nil)),
                    ("\(prefix)-options-pressed", width, style, options("fe", 1)),
                    ("\(prefix)-options-long", width, style, options("extraordinariamente", nil)),
                ]
            }
        }
        for width in [428, 320] as [CGFloat] {
            for style in [UIUserInterfaceStyle.light, .dark] {
                let prefix = "\(Int(width))-\(style == .dark ? "dark" : "light")"
                cases += [
                    ("\(prefix)-online", width, style, { _ in }),
                    ("\(prefix)-shift", width, style, { rig in rig.tap(rig.bottomKey(.shiftLeft)) }),
                    ("\(prefix)-alternatives", width, style, select),
                    ("\(prefix)-abc", width, style, abc),
                    ("\(prefix)-abc-shift", width, style, abcShift),
                    ("\(prefix)-redigitar", width, style, redigitar),
                    ("\(prefix)-abc-accents", width, style, accents(width > 400 ? "a" : "o")),
                    ("\(prefix)-offline", width, style, { rig in rig.pc.current?.drop() }),
                    ("\(prefix)-123", width, style, numbers),
                    ("\(prefix)-symbols", width, style, moreSymbols),
                ]
            }
        }
        cases += [
            ("428-light-pressed", 428, .light, { $0.column(4).begin("finger", at: $0.point(column: 4, row: 1)) }),
            ("428-dark-pressed", 428, .dark, { $0.column(4).begin("finger", at: $0.point(column: 4, row: 1)) }),
            ("428-dark-pressed-p", 428, .dark, { $0.column(9).begin("finger", at: $0.point(column: 9, row: 1)) }),
            ("428-light-pressed-digit", 428, .light, { rig in
                let key = rig.digitKey("5")
                key.begin("finger", at: CGPoint(x: key.faceRect.midX, y: key.faceRect.midY))
            }),
            ("375-light-online", 375, .light, { _ in }),
            ("375-dark-online", 375, .dark, { _ in }),
            ("375-light-alternatives", 375, .light, select),
            ("667-light-sideways", 667, .light, { _ in }),
            ("667-dark-sideways-alternatives", 667, .dark, select),
            ("667-dark-sideways-abc", 667, .dark, abc),
            ("375-dark-123", 375, .dark, numbers),
            ("375-light-symbols", 375, .light, moreSymbols),
            ("375-light-abc-123", 375, .light, { rig in
                abc(rig)
                numbers(rig)
            }),
            ("667-light-sideways-123", 667, .light, numbers),
            ("667-dark-sideways-symbols", 667, .dark, moreSymbols),
            ("926-light-sideways-symbols", 926, .light, moreSymbols),
        ]
        for item in cases {
            let rig = ControllerRig(width: item.width, style: item.style)
            item.setup(rig)
            let image = rig.snapshot()
            XCTAssertEqual(image.size.width, item.width, item.name)
            let data = try XCTUnwrap(image.pngData(), item.name)
            try data.write(to: directory.appendingPathComponent("keyboard-\(item.name).png"))
            let attachment = XCTAttachment(image: image)
            attachment.name = "keyboard-\(item.name)"
            attachment.lifetime = .keepAlways
            add(attachment)

            let traits = rig.view.traitCollection
            if item.name.hasSuffix("-online") || item.name.hasSuffix("-shift") && !item.name.contains("abc") {
                // a column's face between two letters is the key color; between two columns, the keyboard's
                let key = rig.column(5)
                let face = key.convert(key.caps[0].frame, to: rig.view)
                let between = CGPoint(x: face.minX + 4, y: (key.convert(key.labels[0].frame, to: rig.view).maxY
                                                             + key.convert(key.labels[1].frame, to: rig.view).minY) / 2)
                assertColor(pixel(image, at: between), components(Palette.key, traits), tolerance: 0.05,
                            "\(item.name): the column is one face between its letters")
                let gap = CGPoint(x: face.maxX + rig.root.layout.columnGap / 2, y: face.midY)
                assertColor(pixel(image, at: gap), components(Palette.background, traits), tolerance: 0.05,
                            "\(item.name): the keyboard shows between columns")

                // under K, L and P: the keyboard in the gap, then the ABC key's face, and no ink but its label
                let p = rig.column(9)
                let pFace = p.convert(p.caps[0].frame, to: rig.view)
                let abc = rig.abcKey
                let abcFace = abc.convert(abc.cap.frame, to: rig.view)
                for column in 7..<10 {
                    let c = rig.column(column)
                    let cFace = c.convert(c.caps[0].frame, to: rig.view)
                    let inGap = CGPoint(x: cFace.midX, y: (cFace.maxY + abcFace.minY) / 2 + 0.5)
                    assertColor(pixel(image, at: inGap), components(Palette.background, traits), tolerance: 0.05,
                                "\(item.name): the keyboard between \(c.letters.joined()) and ABC")
                }
                let labelFrame = abc.convert(abc.label.frame, to: rig.view)
                let text = abc.label.intrinsicContentSize
                let abcLabel = CGRect(x: labelFrame.midX - text.width / 2, y: labelFrame.midY - text.height / 2,
                                      width: text.width, height: text.height)
                let left = CGPoint(x: abcFace.minX + 8, y: abcFace.midY)
                assertColor(pixel(image, at: left), components(Palette.special, traits), tolerance: 0.05,
                            "\(item.name): ABC's face beside its label, a mode key's color")
                guard let bitmap = Bitmap(image) else { return XCTFail("\(item.name): no pixels") }
                // the letters as drawn: P as big as A (the same x-height; with Shift the same cap height), on K's
                // line, centered across its face, and nothing above it
                // (measured only inside the main letter's typographic bounds: across the width of its text, from the
                // cap height to the baseline (the descent too for lower case), so neither the small letters nor the
                // face's rounded base)
                let mainBand: (ColumnKeyView) -> CGRect = { key in
                    let home = key.labels[key.labels.indices.first(where: { key.isHome($0) }) ?? 0]
                    let font = home.font ?? .systemFont(ofSize: KeyboardLayout.homeFontSize)
                    let label = key.convert(home.frame, to: rig.view)
                    let baseline = label.midY + font.ascender - font.lineHeight / 2
                    let top = baseline - font.capHeight - 1.5
                    let bottom = baseline + (key.uppercase ? 1 : -font.descender + 1)
                    let width = home.intrinsicContentSize.width + 2
                    return CGRect(x: label.midX - width / 2, y: top, width: width, height: bottom - top)
                }
                let keyColor = components(Palette.key, traits)
                if let pInk = bitmap.ink(in: mainBand(p), background: keyColor),
                   let aInk = bitmap.ink(in: mainBand(rig.column(0)), background: keyColor) {
                    let font = p.labels[0].font ?? .systemFont(ofSize: KeyboardLayout.homeFontSize)
                    let line = p.convert(p.labels[0].frame, to: rig.view).midY
                    let aLine = rig.column(0).convert(rig.column(0).labels[1].frame, to: rig.view).midY
                    XCTAssertEqual(pInk.minY - line, aInk.minY - aLine, accuracy: 1,
                                   "\(item.name): P's top over its line as A's (\(pInk) vs \(aInk))")
                    let tall = item.name.hasSuffix("-shift") ? font.capHeight : font.xHeight
                    let baseline = line + font.ascender - font.lineHeight / 2
                    XCTAssertEqual(baseline - pInk.minY, tall, accuracy: 1, "\(item.name): P drawn at 24 points (\(pInk))")
                    if item.name.hasSuffix("-shift") {
                        XCTAssertEqual(pInk.maxY - line, aInk.maxY - aLine, accuracy: 1,
                                       "\(item.name): P's baseline as A's (\(pInk) vs \(aInk))")
                    }
                    XCTAssertEqual(pInk.midX, pFace.midX, accuracy: 2.5, "\(item.name): P's ink centered (\(pInk) in \(pFace))")
                    XCTAssertGreaterThan(pInk.height, 10, "\(item.name): P drawn big (\(pInk))")
                } else {
                    XCTFail("\(item.name): no ink for P or A")
                }
                // the group as drawn (capitals, so the ink is the cap height): each letter its size, the small ones close
                // over and under the big one at the same distance, the group in the middle, nothing near the ends
                if item.name.hasSuffix("-shift") {
                    for index in 0..<7 {
                        let column = rig.column(index)
                        let columnFace = column.convert(column.caps[0].frame, to: rig.view)
                        let inks = column.labels.compactMap { label -> CGRect? in
                            let frame = column.convert(label.frame, to: rig.view)
                            let width = label.intrinsicContentSize.width + 2
                            return bitmap.ink(in: CGRect(x: frame.midX - width / 2, y: frame.minY, width: width,
                                                         height: frame.height), background: keyColor, threshold: 0.15)
                        }
                        let what = "\(item.name): \(column.letters.joined().uppercased())"
                        guard inks.count == 3 else {
                            XCTFail("\(what): three letters drawn (\(inks))")
                            continue
                        }
                        for (ink, label) in zip(inks, column.labels) where label.text != "Q" {
                            XCTAssertEqual(ink.height, label.font.capHeight, accuracy: 1.2, "\(what): \(label.text ?? "") its size")
                        }
                        XCTAssertGreaterThan(inks[1].height, 1.5 * inks[2].height, "\(what): the main letter stands out")
                        // from the main letter's baseline to the small one's cap height, by the fonts: about 9 points
                        // (Q's tail comes nearer)
                        for gap in [column.letters[0] == "q" ? 9 : inks[1].minY - inks[0].maxY, inks[2].minY - inks[1].maxY] {
                            XCTAssertEqual(gap, 9, accuracy: 1.5, "\(what): the letters close together (\(inks))")
                        }
                        let above = inks[0].minY - columnFace.minY
                        let below = columnFace.maxY - inks[2].maxY
                        XCTAssertEqual(above, below, accuracy: 1.5, "\(what): the group in the middle (\(inks) in \(columnFace))")
                        XCTAssertGreaterThan(min(above, below), 24, "\(what): nothing out at the ends")
                    }
                }
                let overP = CGRect(x: pFace.minX + 1.5, y: pFace.minY + 1.5, width: pFace.width - 3,
                                   height: mainBand(p).minY - pFace.minY - 1.5)
                XCTAssertNil(bitmap.ink(in: overP, background: keyColor), "\(item.name): no mark over P")
                // the digits: keys over the columns, the keyboard between them and the columns
                for (index, key) in rig.digitRow.keys.enumerated() {
                    let face = key.convert(key.cap.frame, to: rig.view)
                    assertColor(pixel(image, at: CGPoint(x: face.minX + 3, y: face.midY)), components(Palette.strip, traits),
                                tolerance: 0.05, "\(item.name): digit \(index) drawn as a quiet key")
                    let column = rig.column(index)
                    let columnTop = column.convert(column.caps[0].frame, to: rig.view).minY
                    assertColor(pixel(image, at: CGPoint(x: face.midX, y: (face.maxY + columnTop) / 2)),
                                components(Palette.background, traits), tolerance: 0.05,
                                "\(item.name): the keyboard between digit \(index) and its column")
                }
                // the ABC key's only ink is its label: no mark on the columns' old empty places
                let abcInside = abcFace.insetBy(dx: 7, dy: 2)
                if let ink = bitmap.ink(in: abcInside, background: components(Palette.special, traits)) {
                    XCTAssertTrue(abcLabel.insetBy(dx: -2, dy: -2).contains(ink),
                                  "\(item.name): only ABC drawn on its key (\(ink) in \(abcLabel))")
                }
            }
            if item.name.hasSuffix("-123") || item.name.hasSuffix("-symbols") {
                // every key drawn, the keyboard between it and the next, and its character inside its face
                guard let bitmap = Bitmap(image) else { return XCTFail("\(item.name): no pixels") }
                for row in rig.symbols.rows {
                    for (index, key) in row.enumerated() {
                        let what = "\(item.name): \(key.accessibilityIdentifier ?? "?")"
                        let face = rig.face(of: key, in: rig.view)
                        let color = components(key.style == .letter ? Palette.key : Palette.special, traits)
                        assertColor(pixel(image, at: CGPoint(x: face.minX + 2, y: face.midY)), color, tolerance: 0.05, what)
                        XCTAssertNotNil(bitmap.ink(in: face.insetBy(dx: 2.5, dy: 5), background: color, threshold: 0.2),
                                        "\(what) has its character drawn")
                        guard index + 1 < row.count else { continue }
                        let next = rig.face(of: row[index + 1], in: rig.view)
                        assertColor(pixel(image, at: CGPoint(x: (face.maxX + next.minX) / 2, y: face.midY)),
                                    components(Palette.background, traits), tolerance: 0.05, "\(what): apart from the next")
                    }
                }
            }
            if item.name.contains("-options") {
                // the words drawn inside their slots on the keyboard's own color, a thin line between them, no key; the
                // one pressed on a lit face
                guard let bitmap = Bitmap(image) else { return XCTFail("\(item.name): no pixels") }
                let row = rig.root.suggestions
                let grid = row.layout.digitsGrid
                let background = components(Palette.background, traits)
                for (index, label) in row.labels.enumerated() {
                    let slot = row.convert(grid.slot(index, of: 3), to: rig.view)
                    let face = CGRect(x: slot.minX + 4, y: grid.faceTop, width: slot.width - 8, height: grid.faceHeight)
                    let lit = row.pressedSlot == index
                    assertColor(pixel(image, at: CGPoint(x: face.minX + 1, y: face.midY)),
                                lit ? components(Palette.key, traits) : background, tolerance: 0.05,
                                "\(item.name): option \(index)'s color")
                    let ink = bitmap.ink(in: face.insetBy(dx: 1, dy: 1),
                                         background: lit ? components(Palette.key, traits) : background, threshold: 0.25)
                    XCTAssertEqual(ink != nil, label.text != nil, "\(item.name): option \(index) drawn (\(label.text ?? "none"))")
                    if label.text != nil {
                        XCTAssertLessThanOrEqual(label.intrinsicContentSize.width * label.minimumScaleFactor, label.bounds.width,
                                                 "\(item.name): \(label.text ?? "") not cut")
                    }
                }
                XCTAssertGreaterThanOrEqual(rig.options.count, item.name.contains("long") ? 1 : 2, item.name)
            }
            if item.name.hasSuffix("-abc") {
                XCTAssertFalse(rig.exact.isHidden, item.name)
                for key in rig.exact.rows.joined() {
                    let face = rig.face(of: key, in: rig.view)
                    let color = key is ExactLetterView ? Palette.key : Palette.special
                    assertColor(pixel(image, at: CGPoint(x: face.minX + 3, y: face.midY)), components(color, traits),
                                tolerance: 0.05, "\(item.name): \(key.accessibilityIdentifier ?? "?") drawn as a key")
                }
            }
        }
        print("screenshots: \(directory.path)")
    }
}
