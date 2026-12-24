import AppKit
import Carbon
import PrivacyCore

/// A child with no network listener, capture permission or input tap. The only
/// parent commands are clean dismissal (D) and lock-before-dismissal (L).
/// Parent death closes stdin. The guard requests a system lock independently.
@main
@MainActor
final class Shield: NSObject {
    private var panels: [UInt32: NSPanel] = [:]
    private var hotKey: EventHotKeyRef?
    private var image: NSImage?
    private var emergency = false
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
        guard !orphaned, let data = try? JSONEncoder().encode(report) else { return }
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
        let id = EventHotKeyID(signature: 0x54525348, id: 1)
        return RegisterEventHotKey(UInt32(kVK_ANSI_P), UInt32(controlKey | optionKey | shiftKey),
                                   id, GetApplicationEventTarget(), 0, &hotKey) == noErr
    }

    private func start() {
        guard registerExit() else {
            send(ShieldReport("shortcutUnavailable"))
            exit(2)
        }
        if style == .picture, CommandLine.arguments.count > 3 {
            image = NSImage(contentsOfFile: CommandLine.arguments[3])
        }
        DispatchQueue.global(qos: .userInitiated).async {
            while let line = readLine() {
                if line == "D" || line == "L" {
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
        lastReport = nil
        send(ShieldReport("changing"))
        refresh()
    }

    private func parentGone() {
        orphaned = true
        startLock()
    }

    private func startLock() {
        guard lockStarted == nil else { return }
        lockStarted = .now
        MacScreenLock.request()
    }

    private func command(_ command: String) {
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
        let label = NSTextField(labelWithString: title + "   ·   " + action)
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
        if let lockStarted {
            if MacScreenLock.confirmed {
                send(ShieldReport("locked"))
                exit(0)
            }
            if !showingRecovery && lockStarted.duration(to: .now) >= .seconds(4) {
                showingRecovery = true
                for panel in panels.values { stylePanel(panel) }
                send(ShieldReport("lockFailed"))
            }
        }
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
            if panel.isVisible && panel.isOnActiveSpace && panel.frame == screen.frame && panel.windowNumber > 0 {
                windows.append(UInt32(panel.windowNumber))
            }
        }
        let report = ShieldReport("ready", displays: displays, windows: windows)
        let valid = displays.count == screens.count && report.covers(ShieldReport.desktopIDs())
        if valid {
            for id in Array(panels.keys) where !displays.contains(id) {
                panels.removeValue(forKey: id)?.orderOut(nil)
            }
        }
        let next = valid ? report : ShieldReport("changing")
        if next != lastReport || lastSent.duration(to: .now) >= .seconds(2) {
            lastSent = .now
            lastReport = next
            send(next)
        }
    }
}
