// A double-tap of the right Option key switches the keyboard on or off.
import Cocoa

final class DoubleTap {
    static var key: UInt16 { Keys.onOffOption(Keys.map.hand) }
    static let window: TimeInterval = 0.4
    private var monitor: Any?
    private var waiting: Timer?
    private var last: TimeInterval = 0
    private var down = false
    private let action: () -> Void

    init(_ action: @escaping () -> Void) { self.action = action }

    func start() {
        stop()
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] e in self?.seen(e) }
        if !AXIsProcessTrusted() {
            waiting = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] t in
                guard AXIsProcessTrusted() else { return }
                t.invalidate()
                self?.waiting = nil
                self?.start()
            }
        }
    }

    func stop() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        waiting?.invalidate()
        waiting = nil
    }

    private func seen(_ e: NSEvent) {
        if e.type == .keyDown { last = 0; return }
        guard e.keyCode == Self.key else { last = 0; return }
        let pressed = e.modifierFlags.contains(.option)
        guard pressed, !down else { down = pressed; return }
        down = true
        if last > 0 && e.timestamp - last <= Self.window {
            last = 0
            action()
        } else {
            last = e.timestamp
        }
    }
}
