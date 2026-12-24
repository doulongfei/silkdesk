import AppKit
import Carbon
import PrivacyCore

/// A child with no network listener, capture permission or input tap. The only
/// parent commands are heartbeat, promotion, dismissal and lock-before-dismissal.
/// Parent death closes stdin. The guard requests a system lock independently.
@main
@MainActor
final class Shield: NSObject {
    private var panels: [UInt32: NSPanel] = [:]
    private var hotKey: EventHotKeyRef?
    private var image: NSImage?
    private var emergency = false
    private var standby = CommandLine.arguments.contains("--standby")
    private var promote = false
    private var parent = ShieldSupervisor(now: 0)
    private var lockAttempt = MacLockCoordinator()
    private var revision: UInt64 = 0
    private var layout: [UInt32: CGRect] = [:]
    private var keyHeld = false
    private var lockStarted: ContinuousClock.Instant?
    private var orphaned = false
    private var showingRecovery = false
    private var lastReport: ShieldReport?
    private var lastSent = ContinuousClock.now
    private let zh = CommandLine.arguments.contains("--zh")
    private let style = ShieldStyle(rawValue: CommandLine.arguments.dropFirst().first ?? "") ?? .black
    private static let instance = Shield()

    static func main() {
        guard CommandLine.arguments.count >= 3, CommandLine.arguments[2] == "--guard" else { return }
        signal(SIGPIPE, SIG_IGN)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        instance.start()
        app.run()
    }

    private func send(_ report: ShieldReport) {
        guard !orphaned, let data = try? JSONEncoder().encode(ShieldNotice(report)) else { return }
        do {
            try FileHandle.standardOutput.write(contentsOf: data + Data([10]))
        } catch {
            parentGone()
        }
    }

    private func registerExit() -> Bool {
        var events = [UInt32(kEventHotKeyPressed), UInt32(kEventHotKeyReleased)].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: $0)
        }
        let result = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            DispatchQueue.main.async {
                let shield = Shield.instance
                if pressed && !shield.keyHeld { shield.localExit() }
                shield.keyHeld = pressed
            }
            return noErr
        }, 2, &events, nil, nil)
        guard result == noErr else { return false }
        return bindShortcut(standby)
    }

    // Register before releasing the standby key. Even while the previous
    // helper is being reaped, the new instance has an independent local exit.
    private func bindShortcut(_ alternate: Bool) -> Bool {
        let id = EventHotKeyID(signature: 0x54525348, id: alternate ? 2 : 1)
        var next: EventHotKeyRef?
        let key = alternate ? kVK_ANSI_R : kVK_ANSI_P
        guard RegisterEventHotKey(UInt32(key), UInt32(controlKey | optionKey | shiftKey),
                                  id, GetApplicationEventTarget(), 0, &next) == noErr else { return false }
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = next
        standby = alternate
        return true
    }

    private func start() {
        parent = ShieldSupervisor()
        guard ShieldSupervisor.nonblocking(.standardOutput), registerExit() else {
            send(ShieldReport("shortcutUnavailable"))
            exit(2)
        }
        if style == .picture, CommandLine.arguments.count > 3 {
            image = NSImage(contentsOfFile: CommandLine.arguments[3])
        }
        DispatchQueue.global(qos: .userInitiated).async {
            while let line = readLine() {
                if line == "D" || line == "L" || line == "P" || line.hasPrefix("H ") {
                    DispatchQueue.main.async { Shield.instance.command(line) }
                }
            }
            DispatchQueue.main.async { Shield.instance.parentGone() }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(changed),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        for name in [NSWorkspace.screensDidWakeNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(changed), name: name, object: nil)
        }
        let timer = Timer(timeInterval: 0.5, repeats: true) { _ in
            Task { @MainActor in Shield.instance.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        refresh()
    }

    @objc private func changed() {
        revision &+= 1
        lastReport = nil
        send(ShieldReport("changing"))
        refresh()
    }

    private func parentGone() {
        guard !orphaned else { return }
        orphaned = true
        startLock()
    }

    private func startLock() {
        guard lockStarted == nil else { return }
        lockStarted = .now
        MacScreenLock.request()
    }

    private func command(_ command: String) {
        if command.hasPrefix("H ") {
            if let stamp = UInt64(command.dropFirst(2)) { parent.receive(stamp) }
            return
        }
        if command == "P" { promote = true; return }
        if command == "D" && !emergency && lockStarted == nil { exit(0) }
        startLock()
    }

    private func localExit() {
        if emergency && showingRecovery {
            send(ShieldReport("forced"))
            exit(3)
        }
        emergency = true
        send(ShieldReport("emergency"))
        startLock()
        if showingRecovery { for panel in panels.values { stylePanel(panel) } }
    }

    private func makePanel(for screen: NSScreen) -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.backgroundColor = .black
        panel.isOpaque = true
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.setFrame(screen.frame, display: true)
        stylePanel(panel)
        return panel
    }

    private func stylePanel(_ panel: NSPanel) {
        guard let content = panel.contentView else { return }
        content.subviews.forEach { $0.removeFromSuperview() }
        if let image, !showingRecovery {
            let picture = NSImageView(frame: content.bounds)
            picture.imageScaling = .scaleProportionallyUpOrDown
            picture.autoresizingMask = [.width, .height]
            picture.image = image
            content.addSubview(picture)
        }
        let title = showingRecovery ? (zh ? "未能确认 Mac 已锁定" : "Mac lock not confirmed") :
            (zh ? "TailRemote 远程控制中" : "TailRemote session in progress")
        let recovery = emergency ? (zh ? "再次按 ⇧⌃⌥P 将显示桌面" : "Press ⇧⌃⌥P again to reveal desktop") :
            (zh ? "按 ⇧⌃⌥P 断开连接，再按一次将显示桌面" : "Press ⇧⌃⌥P to disconnect, again to reveal desktop")
        let action = showingRecovery ? recovery :
            (zh ? "本机按 ⇧⌃⌥P 断开并锁定" : "Press ⇧⌃⌥P here to disconnect and lock")
        let keyHint = standby ? action.replacingOccurrences(of: "⇧⌃⌥P", with: "⇧⌃⌥R") : action
        let label = NSTextField(wrappingLabelWithString: title + "   ·   " + keyHint)
        label.textColor = .white
        label.font = .systemFont(ofSize: style == .notice || showingRecovery ? 18 : 13, weight: .medium)
        label.drawsBackground = true
        label.backgroundColor = .black
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(label)
        let centre = style == .notice || showingRecovery
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            label.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, constant: -12),
            centre ? label.centerYAnchor.constraint(equalTo: content.centerYAnchor) :
                label.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -24)
        ])
    }

    private func refresh() {
        if lockStarted == nil && parent.health() == .lost {
            send(ShieldReport("emergency"))
            startLock()
        }
        if standby && promote && bindShortcut(false) {
            for panel in panels.values { stylePanel(panel) }
            send(ShieldReport("promoted"))
        }
        if let lockStarted {
            switch lockAttempt.step(elapsed: lockStarted.duration(to: .now), confirmed: MacScreenLock.confirmed) {
            case .confirmed:
                send(ShieldReport("locked"))
                exit(0)
            case .fallback: MacScreenLock.fallback()
            case .unconfirmed where !showingRecovery:
                showingRecovery = true
                for panel in panels.values { stylePanel(panel) }
                send(ShieldReport("lockFailed"))
            default: break
            }
        }
        let current = ShieldReport.desktopBounds()
        if current != layout {
            layout = current
            revision &+= 1
            lastReport = nil
            send(ShieldReport("changing"))
        }
        var scales: [CGFloat] = []
        var displays: [UInt32] = []
        var windows: [UInt32] = []
        let screens = NSScreen.screens
        for screen in screens {
            guard let id = ShieldReport.screenID(screen) else { continue }
            let panel = panels[id] ?? makePanel(for: screen)
            panels[id] = panel
            if panel.frame != screen.frame { panel.setFrame(screen.frame, display: true) }
            if !panel.isVisible || !panel.isOnActiveSpace || lastReport == nil { panel.orderFrontRegardless() }
            displays.append(id)
            scales.append(screen.backingScaleFactor)
            if panel.isVisible && panel.isOnActiveSpace && panel.frame == screen.frame &&
                panel.screen.flatMap(ShieldReport.screenID) == id && panel.windowNumber > 0 {
                windows.append(UInt32(panel.windowNumber))
            }
        }
        let report = ShieldReport("ready", displays: displays, windows: windows, revision: revision, scales: scales)
        let valid = displays.count == screens.count && layout == ShieldReport.desktopBounds() &&
            report.covers(Set(layout.keys))
        if valid {
            for id in Array(panels.keys) where !displays.contains(id) {
                panels.removeValue(forKey: id)?.orderOut(nil)
            }
        }
        let next = valid ? report : ShieldReport("changing", revision: revision)
        if next != lastReport || lastSent.duration(to: .now) >= .seconds(2) {
            lastSent = .now
            lastReport = next
            send(next)
        }
    }
}
