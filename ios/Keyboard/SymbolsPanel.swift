// The view of the two panels of special characters (SymbolPlane), in the letter rows' places. The third row's keys stay
// when the panel turns, so a delete held goes on repeating; a key of the first two rows held then lets go.
import UIKit

final class SymbolsPanel: UIView {
    /// The first two rows of each panel, and the third row, the same on both.
    private let pages: [SymbolPage: [[KeyView]]]
    private let lastRow: [KeyView]
    let turnKey: KeyView
    var page: SymbolPage = .numbers {
        didSet {
            guard page != oldValue else { return }
            pages[oldValue]?.joined().forEach { $0.cancelPress() }
            showPage()
        }
    }
    var grid = KeyGrid(size: .zero, faceTop: 0, faceBottom: 0, columnGap: 6, rowGap: 11) {
        didSet { if grid != oldValue { setNeedsLayout() } }
    }
    var fontSize: CGFloat = 0 {
        didSet { if fontSize != oldValue { updateFonts() } }
    }

    init(makeKey: (SymbolPanelKey) -> KeyView) {
        pages = Dictionary(uniqueKeysWithValues: SymbolPage.allCases.map { page in
            (page, SymbolPlane.rows(page).map { $0.map { makeKey(.symbol($0)) } })
        })
        turnKey = makeKey(.turn)
        lastRow = [turnKey] + SymbolPlane.marks.map { makeKey(.symbol($0)) } + [makeKey(.delete)]
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        for page in SymbolPage.allCases { rows(of: page).prefix(2).joined().forEach { addSubview($0) } }
        lastRow.forEach { addSubview($0) }
        showPage()
    }

    required init?(coder: NSCoder) { nil }

    /// The three rows of the panel showing.
    var rows: [[KeyView]] { rows(of: page) }

    private func rows(of page: SymbolPage) -> [[KeyView]] { (pages[page] ?? []) + [lastRow] }

    /// The turning key says where it goes.
    private func showPage() {
        for (page, rows) in pages { rows.joined().forEach { $0.isHidden = page != self.page } }
        turnKey.setTitle(page == .numbers ? "#+=" : "123")
        turnKey.accessibilityLabel = page == .numbers ? "Mais símbolos" : "Números"
    }

    private func updateFonts() {
        for key in (SymbolPage.allCases.flatMap { rows(of: $0).prefix(2).joined() } + lastRow) where key.style == .letter {
            // R$ is two characters on one key: smaller, as on the iPhone's
            let size = (key.label.text?.count ?? 0) > 1 ? fontSize * 0.75 : fontSize
            key.label.font = .systemFont(ofSize: size, weight: .regular)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        for page in SymbolPage.allCases {
            for (r, keys) in rows(of: page).enumerated() {
                let band = grid.band(r)
                let slots = SymbolPlane.slots(row: r, page: page, width: bounds.width, gap: grid.columnGap)
                for (slot, key) in zip(slots, keys) {
                    key.frame = CGRect(x: slot.minX, y: band.lowerBound, width: slot.maxX - slot.minX,
                                       height: band.upperBound - band.lowerBound)
                    key.faceRect = CGRect(x: slot.faceMinX - slot.minX, y: grid.rowTop(r) - band.lowerBound,
                                          width: max(0, slot.faceMaxX - slot.faceMinX), height: grid.rowHeight)
                }
            }
        }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard !isHidden, isUserInteractionEnabled, self.point(inside: point, with: event) else { return nil }
        let r = grid.row(atY: point.y)
        let slots = SymbolPlane.slots(row: r, page: page, width: bounds.width, gap: grid.columnGap)
        return rows[r][ExactRows.index(atX: point.x, in: slots)]
    }

    func cancelPresses() { rows.joined().forEach { $0.cancelPress() } }
}
