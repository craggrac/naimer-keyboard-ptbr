// The real keyboard controller (KeyboardViewController, its views, its session) in the iOS Simulator, hosted by the
// Naimer app: no keyboard to switch on in Settings. It types into a fake field and talks to a fake PC
// (ios/tests/TestSupport.swift), so every check is about what the controller itself does: hit testing at the top,
// middle, bottom and junctions of every column, one key per press, the PC's marks under K, L and P (shown, read as
// their column, gone when letters type themselves), answers, selection, Redigitar, layout at 428 points and narrower,
// light and dark. testScreenshots writes PNGs of the controller to $NAIMER_SHOTS (the CI uploads them).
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
    }

    func column(_ index: Int) -> ColumnKeyView { root.columns.keys[index] }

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
        let start = CFAbsoluteTimeGetCurrent()
        let output = inner.decode(keys, context: context, personal: personal)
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

    func testTenWholeColumnsFillTheThreeRowsAtEveryWidth() {
        for width in widths {
            for style in [UIUserInterfaceStyle.light, .dark] {
                let rig = ControllerRig(width: width, style: style)
                let name = "\(Int(width))pt \(style == .dark ? "dark" : "light")"
                let layout = rig.root.layout
                XCTAssertEqual(rig.view.bounds.width, width, name)
                XCTAssertFalse(rig.session.typesLiterally, "\(name): online")
                XCTAssertEqual(rig.root.columns.keys.count, 10, name)
                var previous: CGRect?
                for (index, key) in rig.root.columns.keys.enumerated() {
                    XCTAssertEqual(key.letters, NaimerColumns.columnLetters[index], name)
                    XCTAssertEqual(key.caps.count, 1, "\(name): column \(index) is one control with one face")
                    let face = key.convert(key.caps[0].frame, to: rig.view)
                    XCTAssertEqual(face.minY, layout.keysFaceTop, accuracy: 0.01, "\(name): column \(index) top")
                    XCTAssertEqual(face.maxY, layout.keysFaceBottom, accuracy: 0.01, "\(name): column \(index) bottom")
                    XCTAssertEqual(face.width, width / 10 - layout.columnGap, accuracy: 0.01, "\(name): width \(index)")
                    if let previous {
                        XCTAssertEqual(face.minX - previous.maxX, layout.columnGap, accuracy: 0.01,
                                       "\(name): one gap between columns \(index - 1) and \(index)")
                    } else {
                        XCTAssertEqual(face.minX, layout.columnGap / 2, accuracy: 0.01, "\(name): left margin")
                    }
                    previous = face
                    var lastY = -CGFloat.infinity
                    for (row, label) in key.labels.enumerated() {
                        let frame = key.convert(label.frame, to: rig.view)
                        XCTAssertEqual(label.text, NaimerColumns.columnLetters[index][row], name)
                        XCTAssertEqual(frame.midX, face.midX, accuracy: 0.01, "\(name): \(label.text ?? "") centered")
                        XCTAssertTrue(face.contains(CGPoint(x: frame.midX, y: frame.midY)),
                                      "\(name): \(label.text ?? "") inside its column")
                        XCTAssertGreaterThan(frame.midY, lastY + 30, "\(name): letters stacked in the rows' places")
                        lastY = frame.midY
                    }
                    for bottomKey in rig.root.bottom?.keys ?? [] {
                        let bottomFace = bottomKey.convert(bottomKey.cap.frame, to: rig.view)
                        XCTAssertGreaterThanOrEqual(bottomFace.minY - face.maxY, layout.rowGap - 0.01,
                                                    "\(name): the bottom row does not cut the columns")
                    }
                }
                XCTAssertEqual(previous?.maxX ?? 0, width - layout.columnGap / 2, accuracy: 0.01, "\(name): right margin")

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
    }

    /// The places of the PC's marks under K, L and P, in their columns' coordinates: (column, point, mark shown).
    private func markPlaces(_ rig: ControllerRig) -> [(column: Int, point: CGPoint, mark: String)] {
        NaimerColumns.marks.map { mark in
            let key = rig.column(mark.column)
            let pair = NaimerColumns.marks(column: mark.column, row: mark.row)
            let side = CGFloat(pair.firstIndex(of: mark) ?? 0)
            let x = key.bounds.width * (side + 0.5) / CGFloat(pair.count)
            return (mark.column, CGPoint(x: x, y: key.grid.rowCenterY(mark.row)), String(mark.plain))
        }
    }

    func testMarksFillThePlacesUnderKLAndPLikeThePC() {
        for width in widths {
            for style in [UIUserInterfaceStyle.light, .dark] {
                let rig = ControllerRig(width: width, style: style)
                for shifted in [false, true] {
                    let name = "\(Int(width))pt \(style == .dark ? "dark" : "light")\(shifted ? " Shift" : "")"
                    if shifted { rig.tap(rig.bottomKey(.shiftLeft)) }
                    rig.layout()
                    let reference = rig.column(0)
                    for column in 7..<10 {
                        let key = rig.column(column)
                        let marks = NaimerColumns.marks.filter { $0.column == column }
                        XCTAssertEqual(key.caps.count, 1, "\(name): column \(column) stays one face")
                        XCTAssertEqual(key.markLabels.map { $0.text ?? "" },
                                       marks.map { String(shifted ? $0.shifted : $0.plain) }, name)
                        let face = key.convert(key.caps[0].frame, to: rig.view)
                        var frames: [Int: [CGRect]] = [:]
                        for (mark, label) in zip(marks, key.markLabels) {
                            let frame = key.convert(label.frame, to: rig.view)
                            let text = label.text ?? ""
                            XCTAssertFalse(label.isHidden, "\(name): \(text) shown")
                            XCTAssertGreaterThanOrEqual(label.font.pointSize, rig.root.layout.letterFontSize,
                                                        "\(name): \(text) as large as the letters")
                            XCTAssertGreaterThanOrEqual(frame.width + 0.01, label.intrinsicContentSize.width,
                                                        "\(name): \(text) not cut")
                            XCTAssertTrue(face.insetBy(dx: 0.99, dy: 0).contains(frame),
                                          "\(name): \(text) inside its column (\(frame) in \(face))")
                            // on the baseline of the letters of its row: z x c v b n m, or k and l for ;
                            let letter = reference.convert(reference.labels[mark.row].frame, to: rig.view)
                            XCTAssertEqual(frame.midY, letter.midY, accuracy: 0.01, "\(name): \(text) on its row's line")
                            frames[mark.row, default: []].append(frame)
                        }
                        for (_, row) in frames {
                            if row.count == 1 {
                                XCTAssertEqual(row[0].midX, face.midX, accuracy: 0.51, "\(name): centered")
                            } else {
                                XCTAssertLessThan(row[0].maxX, row[1].minX, "\(name): side by side, apart")
                                XCTAssertEqual(face.midX - row[0].midX, row[1].midX - face.midX, accuracy: 0.51,
                                               "\(name): the pair centered on the column")
                                XCTAssertLessThan(row[1].midX - row[0].midX, face.width * 0.75,
                                                  "\(name): the pair close enough to read as one place")
                            }
                        }
                        let spoken = marks.map { ColumnKeyView.spokenMarks[shifted ? $0.shifted : $0.plain] ?? "?" }
                        XCTAssertTrue(spoken.allSatisfy { key.accessibilityLabel?.contains($0) == true },
                                      "\(name): VoiceOver says \(spoken) (\(key.accessibilityLabel ?? ""))")
                        XCTAssertNotNil(key.accessibilityHint, "\(name): and that it is one key")
                    }
                    XCTAssertTrue((0..<7).allSatisfy { rig.column($0).markLabels.isEmpty }, "\(name): marks only on IK, OL, P")
                    if shifted { rig.tap(rig.bottomKey(.shiftLeft)) }
                }
            }
        }
        // letters that type themselves: no mark where a touch types K, L or P
        for rig in [ControllerRig(width: 375, online: false), retypingRig()] {
            XCTAssertTrue(rig.session.typesLiterally)
            for column in 7..<10 {
                let key = rig.column(column)
                XCTAssertTrue(key.markLabels.allSatisfy(\.isHidden), "split: no mark on \(key.letters.joined())")
                XCTAssertEqual(key.accessibilityLabel, key.letters.joined(separator: " ").uppercased(),
                               "split: VoiceOver says only the letters")
            }
        }
    }

    private func retypingRig() -> ControllerRig {
        let rig = ControllerRig(width: 428, text: "a viação, ok")
        _ = rig.host.select("viação")
        rig.selectionChanged()
        rig.root.strip.retypeChip.sendActions(for: .touchUpInside)
        rig.layout()
        return rig
    }

    func testTheOldEmptyPlacesAreTheirColumnWithNoPreference() throws {
        for width in [428, 320] as [CGFloat] {
            for shifted in [false, true] {
                let rig = ControllerRig(width: width)
                let traits = rig.view.traitCollection
                var touched = ""
                for place in markPlaces(rig) {
                    let key = rig.column(place.column)
                    let name = "\(Int(width))pt \(place.mark)\(shifted ? " Shift" : "")"
                    let hit = rig.hit(place.point, in: key) as? ColumnKeyView
                    XCTAssertEqual(hit?.column, place.column, "\(name): the mark's place is its column")
                    if shifted { rig.session.shiftDown(PCKey.rightShift) }
                    key.begin("finger", at: place.point)
                    XCTAssertEqual(JSONValue.int(rig.pc.keys.last?["code"]), Int(NaimerColumns.pcCodes[place.column]),
                                   "\(name): the column's PC key")
                    XCTAssertEqual(JSONValue.int(rig.pc.keys.last?["mods"]), shifted ? 1 : 0, "\(name): Shift with it")
                    assertColor(components(key.caps[0].shownColor, traits), components(Palette.lit, traits),
                                "\(name): the whole column lights")
                    key.end("finger")
                    if shifted { rig.session.shiftUp(PCKey.rightShift) }
                    touched += shifted ? NaimerColumns.shifted(place.mark) : place.mark
                }
                XCTAssertEqual(rig.host.text, "", "\(Int(width))pt: nothing typed before the PC answers")
                rig.scheduler.advance(KeyboardSession.answerWait + 0.01)
                XCTAssertEqual(rig.host.text, touched, "\(Int(width))pt: unanswered, the marks touched")
            }
        }

        // the iPhone's decoder: the marks show at once, the decoder gets the columns' keys and its reading stands
        let worker = ManualWorker()
        let decoder = FakeDecoder()
        let rig = ControllerRig(width: 320, online: false, mode: .local,
                                localEngine: LocalEngine(worker: worker) { decoder })
        XCTAssertFalse(rig.session.typesLiterally)
        for place in markPlaces(rig) {
            rig.column(place.column).begin("finger", at: place.point)
            rig.column(place.column).end("finger")
        }
        XCTAssertEqual(rig.host.text, ",.;/'", "the marks touched, at once")
        try saveShot(rig.snapshot(), "320-light-local-marks")
        worker.runAll()
        XCTAssertEqual(decoder.calls.last?.keys, "iohhh", "their columns' keys, as for i, o and p")
        XCTAssertEqual(rig.host.text, "ioppp", "the decoder's reading replaces them: no preference for the marks")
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
            for index in 0..<10 {
                let slot = grid.slot(index)
                for x in [slot.minX + 0.5, slot.midX, slot.maxX - 0.5] {
                    for y in ys {
                        let hit = rig.hit(CGPoint(x: x, y: y), in: panel) as? ColumnKeyView
                        XCTAssertEqual(hit?.column, index, "\(Int(width))pt: (\(x), \(y)) is column \(index)")
                    }
                }
                if index > 0 {
                    let hit = rig.hit(CGPoint(x: slot.minX, y: grid.rowCenterY(1)), in: panel) as? ColumnKeyView
                    XCTAssertEqual(hit?.column, index, "\(Int(width))pt: the junction goes to column \(index)")
                }
            }
            XCTAssertEqual((rig.hit(CGPoint(x: 0, y: grid.rowCenterY(0)), in: panel) as? ColumnKeyView)?.column, 0)
            XCTAssertEqual((rig.hit(CGPoint(x: width - 0.01, y: grid.rowCenterY(2)), in: panel) as? ColumnKeyView)?.column, 9)
            // between the columns and the bottom row: no dead band
            let boundary = panel.frame.maxY
            XCTAssertTrue(rig.view.hitTest(CGPoint(x: width / 2, y: boundary - 0.5), with: nil) is ColumnKeyView)
            XCTAssertTrue(rig.view.hitTest(CGPoint(x: width / 2, y: boundary + 0.5), with: nil) is KeyView)
            XCTAssertTrue(rig.view.hitTest(CGPoint(x: width / 2, y: rig.view.bounds.height - 0.5), with: nil) is KeyView)
        }
    }

    func testATouchAnywhereLightsTheWholeColumnAndSendsItsKeyOnce() {
        let rig = ControllerRig(width: 428)
        let traits = rig.view.traitCollection
        for index in 0..<10 {
            let key = rig.column(index)
            let grid = key.grid
            for y in [1, grid.rowCenterY(0), grid.rowTop(1) - grid.splitGap / 2, grid.rowCenterY(2), key.bounds.height - 1] {
                let keys = rig.pc.keys.count
                let ups = rig.pc.current?.sent("up").count ?? 0
                key.begin("finger", at: CGPoint(x: key.bounds.midX, y: y))
                XCTAssertEqual(rig.pc.keys.count, keys + 1, "column \(index) at y \(y): one key")
                XCTAssertEqual(JSONValue.int(rig.pc.keys.last?["code"]), Int(NaimerColumns.pcCodes[index]),
                               "column \(index) at y \(y): the column's PC key")
                XCTAssertEqual(key.caps.count, 1)
                assertColor(components(key.caps[0].shownColor, traits), components(Palette.lit, traits),
                            "column \(index) at y \(y): the whole column lights")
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

    func testRedigitarTypesExactQWERTYLettersBeforeThePunctuation() {
        let rig = ControllerRig(width: 428, text: "a viação, ok")
        XCTAssertTrue(rig.host.select("viação,"))
        rig.selectionChanged()
        rig.root.strip.retypeChip.sendActions(for: .touchUpInside)
        rig.layout()
        XCTAssertTrue(rig.session.typesLiterally)
        XCTAssertFalse(rig.root.strip.endChip.isHidden, "Cancelar is offered")
        for key in rig.root.columns.keys {
            XCTAssertEqual(key.caps.count, key.letters.count, "retyping: \(key.letters.joined()) as separate keys")
        }
        let keysBefore = rig.pc.keys.count
        // v (RFV bottom), i (IK top), a (QAZ middle), d (EDC middle), a, o (OL top)
        for (column, row) in [(3, 2), (7, 0), (0, 1), (2, 1), (0, 1), (8, 0)] { rig.tap(column: column, row: row) }
        XCTAssertEqual(rig.host.text, "a viadao, ok", "the letters exactly as touched, the comma kept")
        XCTAssertEqual(rig.host.cursor, 8, "the cursor stays before the comma")
        XCTAssertEqual(rig.pc.keys.count, keysBefore, "nothing goes to the PC while retyping")
        XCTAssertEqual(rig.root.strip.endChip.title, "Concluir")
        rig.root.strip.endChip.sendActions(for: .touchUpInside)
        rig.layout()
        XCTAssertFalse(rig.session.typesLiterally, "Concluir: online again")
        XCTAssertFalse(rig.root.stripShown)
        XCTAssertEqual(rig.column(0).caps.count, 1, "the columns are whole again")
        XCTAssertEqual(rig.pc.current?.sent("above").last?["before"] as? String, "a viadao")
    }

    func testOfflineEveryLetterIsItsOwnKeyInTheSamePlace() {
        for width in [428, 375] as [CGFloat] {
            let rig = ControllerRig(width: width, online: false)
            XCTAssertTrue(rig.session.typesLiterally)
            var expected = ""
            for (index, letters) in NaimerColumns.columnLetters.enumerated() {
                XCTAssertEqual(rig.column(index).caps.count, letters.count)
                for row in 0..<3 {
                    rig.tap(column: index, row: row)
                    expected += letters[min(row, letters.count - 1)]
                }
            }
            XCTAssertEqual(rig.host.text, expected, "\(Int(width))pt: each row types its letter; the rows under K, L and P type K, L and P")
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
        XCTAssertEqual(rig.bottomKey(.plane).label.text, "ABC")
        let symbols = rig.root.symbols
        XCTAssertNotNil(symbols)
        let hit = rig.view.hitTest(CGPoint(x: 5, y: rig.root.layout.keysArea.midY), with: nil) as? KeyView
        XCTAssertNotNil(hit, "the 123 plane takes the touches")
        rig.tap(rig.bottomKey(.plane))
        XCTAssertFalse(rig.root.columns.isHidden)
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

    func testRealDecoderTypesAPhraseAndIsMeasured() throws {
        guard let url = Bundle(for: KeyboardControllerTests.self).url(forResource: "naimer", withExtension: "bin") else {
            throw XCTSkip("no tiny/naimer.bin in this build: the public workflow carries no weights")
        }
        let before = footprintMB()
        var timed: TimedDecoder?
        let engine = LocalEngine(worker: QueueWorker()) {
            let decoder = TimedDecoder(try TinyDecoder(modelURL: url))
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
                XCTAssertEqual(engine.state, .ready, "TinyDecoder(modelURL:) reads tiny/naimer.bin")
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
        let cases: [(name: String, width: CGFloat, style: UIUserInterfaceStyle, setup: (ControllerRig) -> Void)] = [
            ("428-light-online", 428, .light, { _ in }),
            ("428-light-shift", 428, .light, { rig in rig.tap(rig.bottomKey(.shiftLeft)) }),
            ("428-dark-online", 428, .dark, { _ in }),
            ("428-light-pressed", 428, .light, { $0.column(4).begin("finger", at: $0.point(column: 4, row: 1)) }),
            ("428-dark-pressed", 428, .dark, { $0.column(8).begin("finger", at: $0.point(column: 8, row: 2)) }),
            ("428-light-alternatives", 428, .light, { rig in
                rig.host.set("a viação, ok")
                _ = rig.host.select("viação")
                rig.selectionChanged()
            }),
            ("428-dark-retyping", 428, .dark, { rig in
                rig.host.set("a viação, ok")
                _ = rig.host.select("viação")
                rig.selectionChanged()
                rig.root.strip.retypeChip.sendActions(for: .touchUpInside)
            }),
            ("375-light-online", 375, .light, { _ in }),
            ("375-dark-online", 375, .dark, { _ in }),
            ("375-light-offline", 375, .light, { rig in rig.pc.current?.drop() }),
            ("375-dark-123", 375, .dark, { rig in rig.tap(rig.bottomKey(.plane)) }),
            ("320-light-online", 320, .light, { _ in }),
            ("320-light-shift", 320, .light, { rig in rig.tap(rig.bottomKey(.shiftLeft)) }),
            ("320-dark-online", 320, .dark, { _ in }),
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

            if item.name.hasSuffix("-online") {
                // a column's face between two letters is the key color; between two columns, the keyboard's
                let traits = rig.view.traitCollection
                let key = rig.column(5)
                let face = key.convert(key.caps[0].frame, to: rig.view)
                let between = CGPoint(x: face.minX + 4, y: (key.convert(key.labels[0].frame, to: rig.view).maxY
                                                             + key.convert(key.labels[1].frame, to: rig.view).minY) / 2)
                assertColor(pixel(image, at: between), components(Palette.key, traits), tolerance: 0.05,
                            "\(item.name): the column is one face between its letters")
                let gap = CGPoint(x: face.maxX + rig.root.layout.columnGap / 2, y: face.midY)
                assertColor(pixel(image, at: gap), components(Palette.background, traits), tolerance: 0.05,
                            "\(item.name): the keyboard shows between columns")
            }
        }
        print("screenshots: \(directory.path)")
    }
}
