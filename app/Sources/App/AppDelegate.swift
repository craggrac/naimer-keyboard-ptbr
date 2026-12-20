// The running app: the on/off state, the menu bar item shown while on, and the key engine.
import Cocoa

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var port: CFMessagePort?
    private var statusItem: NSStatusItem?
    private var engine: Engine?
    private var waitingForTrust: Timer?
    private var unlockObserver: NSObjectProtocol?
    private(set) var isOn = false
    private var toggle: DoubleTap?

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: ["layout": "qwerty", "decoder": "sent", "holdPinMs": 200,
                                                  "maxRewriteChars": 400, "rewriteWords": 50, "slips": true,
                                                  "chatNames": true, "wordDeleteByField": true])
        port = Control.serve { [weak self] cmd in self?.command(cmd) ?? "off" }
        Log.event("app-started", [("trusted", Permission.trusted ? 1 : 0)])
        let t = DoubleTap({ [weak self] in
            guard let self else { return }
            self.setOn(!self.isOn)
        }, thrice: { [weak self] in self?.changeKeys() })
        t.start()
        toggle = t
        onTrustLost = { [weak self] in self?.toggle?.start() }
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        signal(SIGTERM, SIG_IGN)
        term.setEventHandler { [weak self] in self?.quit() }
        term.resume()
        termSource = term
    }
    private var termSource: DispatchSourceSignal?

    private func command(_ cmd: String) -> String {
        switch cmd {
        case "--on": setOn(true)
        case "--off": setOn(false)
        case "--toggle": setOn(!isOn)
        case "--quit":
            DispatchQueue.main.async { self.quit() }
            return "off"
        case "--permission":
            return Permission.trusted ? "trusted" : "not trusted"
        case "--hand":
            return engine?.handState ?? ""
        case "--request-access":
            Log.event("access-requested")
            return Permission.request() ? "trusted" : "asked"
        default: break
        }
        return isOn ? "on" : "off"
    }

    private func setOn(_ on: Bool) {
        guard on != isOn else { return }
        if on {
            guard Permission.trusted else {
                Log.event("on-refused-not-trusted")
                waitForTrust()
                return
            }
            let e = engine ?? Engine()
            engine = e
            e.onDecoderFailed = { [weak self] in
                guard let self, self.isOn else { return }
                Log.event("off-decoder-not-ready")
                self.setOn(false)
                Banner.show("Naimer Keyboard is off", "its model did not load")
            }
            e.onModel = { [weak self] up in
                guard let self, self.isOn else { return }
                self.showLoading(!up)
            }
            e.onTrustLost = { [weak self] in self?.trustLost() }
            e.onHandOff = { [weak self] in
                guard let self, self.isOn else { return }
                Log.event("off-left-option-hand-alone")
                self.setOn(false)
            }
            guard e.start() else {
                Log.event("on-failed")
                retryAtUnlock()
                return
            }
            stopRetry()
            isOn = true
            showItem(true)
            showLoading(!e.modelUp)
            trustWatch = Timer.scheduledTimer(withTimeInterval: Self.trustEvery, repeats: true) { [weak self] _ in
                guard let self, self.isOn, !Permission.trusted else { return }
                self.trustLost()
            }
            Log.event("on")
        } else {
            waitingForTrust?.invalidate()
            waitingForTrust = nil
            trustWatch?.invalidate()
            trustWatch = nil
            stopRetry()
            engine?.stop()
            isOn = false
            showItem(false)
            Log.event("off")
        }
    }

    private func changeKeys() {
        let all = Keys.map.hand != .all
        Keys.keep(all: all)
        setOn(false)
        Keys.map = Keys.chosen()
        Log.event("keys-changed", [("keys", Double(Keys.map.homeKeys.count))])
        Banner.show(all ? "26 keys" : Keys.map.hand == nil ? "10 keys" : "One hand", "Naimer Keyboard", seconds: 1)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.setOn(true) }
    }

    private func waitForTrust() {
        waitingForTrust?.invalidate()
        var tries = 0
        waitingForTrust = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] t in
            tries += 1
            if Permission.trusted {
                t.invalidate()
                self?.waitingForTrust = nil
                self?.setOn(true)
            } else if tries >= 60 {
                t.invalidate()
                self?.waitingForTrust = nil
            }
        }
    }

    private func retryAtUnlock() {
        guard unlockObserver == nil else { return }
        unlockObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            guard let self, !self.isOn else { return }
            self.stopRetry()
            Log.event("on-retried-at-unlock")
            self.setOn(true)
        }
    }

    private func stopRetry() {
        if let o = unlockObserver { DistributedNotificationCenter.default().removeObserver(o) }
        unlockObserver = nil
    }

    private func trustLost() {
        guard isOn else { return }
        Log.event("off-not-trusted")
        setOn(false)
        Banner.show("Naimer Keyboard is off", "it no longer has the Accessibility permission")
        onTrustLost?()
    }
    private var trustWatch: Timer?
    static let trustEvery: TimeInterval = 2
    var onTrustLost: (() -> Void)?

    private func showLoading(_ loading: Bool) {
        statusItem?.button?.title = loading ? "N…" : "N"
        statusItem?.button?.toolTip = loading ? "Naimer Keyboard is on: its model is loading" : "Naimer Keyboard is on"
    }

    private func showItem(_ show: Bool) {
        if show {
            guard statusItem == nil else { return }
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.button?.title = "N"
            item.button?.font = NSFont.menuBarFont(ofSize: 0)
            item.button?.toolTip = "Naimer Keyboard is on"
            statusItem = item
        } else if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    private func quit() {
        engine?.stop()
        engine?.shutdown()
        Log.event("quit")
        Log.drain()
        exit(0)
    }
}
