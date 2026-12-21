// Time for the keyboard and its link to the PC: the main queue and the device's uptime on the phone, a hand-driven clock
// in the tests (ios/tests/TestSupport.swift), so timeouts, key repeat and reconnection are checked without waiting.
import Foundation

/// Work scheduled for later; cancelling it before it runs means it never runs.
final class Scheduled {
    private(set) var isCancelled = false
    private let onCancel: (() -> Void)?

    init(onCancel: (() -> Void)? = nil) {
        self.onCancel = onCancel
    }

    func cancel() {
        guard !isCancelled else { return }
        isCancelled = true
        onCancel?()
    }
}

protocol Scheduler: AnyObject {
    /// Seconds since the device booted: the clock the PC is told key times in.
    var now: TimeInterval { get }
    @discardableResult
    func after(_ seconds: TimeInterval, _ work: @escaping () -> Void) -> Scheduled
}

final class MainScheduler: Scheduler {
    static let shared = MainScheduler()

    var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    @discardableResult
    func after(_ seconds: TimeInterval, _ work: @escaping () -> Void) -> Scheduled {
        let item = DispatchWorkItem(block: work)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
        return Scheduled(onCancel: { item.cancel() })
    }
}
