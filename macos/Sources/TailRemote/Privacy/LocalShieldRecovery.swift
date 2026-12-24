import AppKit
import PrivacyCore

/// The guard's main thread may be wedged. This panel belongs to the host
/// and is shown only after remote input and sessions have been cut off.
@MainActor
final class LocalShieldRecovery: NSObject {
    private var panel: NSPanel?
    private var confirmUntil: ContinuousClock.Instant?
    private var releaseCover: (() -> Void)?

    func show(_ release: @escaping () -> Void) {
        guard !MacScreenLock.confirmed, let screen = NSScreen.screens.first else { return }
        if let panel {
            if panel.screen !== screen { place(panel, on: screen) }
            return
        }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 146),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        let warning = NSTextField(wrappingLabelWithString: lanText(
            "已停止远程控制，无法确认 Mac 锁屏。请先尝试 Control + Command + Q。强制解除会显示本机桌面。",
            "Remote control stopped. Mac lock unconfirmed. Try Control + Command + Q first. Forced removal reveals the desktop."))
        warning.frame = NSRect(x: 20, y: 64, width: 380, height: 66)
        let button = NSButton(title: lanText("强制解除遮罩…", "Force removal…"),
                              target: self, action: #selector(confirm(_:)))
        button.frame = NSRect(x: 20, y: 16, width: 380, height: 36)
        panel.contentView?.addSubview(warning)
        panel.contentView?.addSubview(button)
        self.panel = panel
        releaseCover = release
        place(panel, on: screen)
    }

    private func place(_ panel: NSPanel, on screen: NSScreen) {
        panel.setFrameOrigin(NSPoint(x: screen.frame.midX - panel.frame.width / 2,
                                     y: screen.frame.midY - panel.frame.height / 2))
        panel.orderFrontRegardless()
    }

    @objc private func confirm(_ sender: NSButton) {
        guard let confirmUntil, ContinuousClock.now < confirmUntil else {
            self.confirmUntil = .now.advanced(by: .seconds(10))
            sender.title = lanText("10 秒内再次点击，显示桌面", "Click again within 10 seconds to show desktop")
            return
        }
        releaseCover?()
    }

    func hide() {
        panel?.orderOut(nil)
        panel = nil
        confirmUntil = nil
        releaseCover = nil
    }
}
