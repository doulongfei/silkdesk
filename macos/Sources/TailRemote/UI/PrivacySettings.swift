import AppKit
import ImageIO
import PrivacyCore
import UniformTypeIdentifiers

@MainActor
final class PrivacySettings: NSObject {
    private let manager: PrivacyScreenManager
    private let style = NSPopUpButton(frame: .zero, pullsDown: false)
    private let choose = NSButton()
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let allowed = NSButton(checkboxWithTitle: lanText("允许远程使用隐私屏", "Allow remote privacy screens"), target: nil, action: nil)
    private let auto = NSButton(checkboxWithTitle: lanText("连接成功后自动遮挡所有显示器", "Automatically cover all displays on connection"), target: nil, action: nil)
    private let idleHold = NSButton(checkboxWithTitle: lanText("远程登录锁定后保留遮罩 30 分钟", "Keep the cover for 30 minutes after viewer lock"), target: nil, action: nil)
    private let lock = NSButton(checkboxWithTitle: lanText("受保护的会话结束后先锁定 Mac", "Lock Mac before removing protection at session end"), target: nil, action: nil)
    private var imageData: Data?

    init(_ manager: PrivacyScreenManager) {
        self.manager = manager
        super.init()
    }

    func present() {
        let saved = PrivacyPreferences.read()
        let alert = NSAlert()
        alert.messageText = lanText("隐私屏", "Privacy screen")
        alert.informativeText = lanText("本机按 Control + Option + Shift + P 断开所有远程连接并锁屏。遮罩不会禁用本机键鼠，系统窗口可能覆盖遮罩。",
            "Press Control + Option + Shift + P on this Mac to disconnect all viewers and lock. Local input stays enabled. System windows may appear above the cover.")
        allowed.state = saved.allowed ? .on : .off
        auto.state = saved.automatic ? .on : .off
        idleHold.state = saved.holdWhileLocked ? .on : .off
        lock.state = saved.lockOnEnd ? .on : .off
        allowed.target = self
        allowed.action = #selector(update)
        style.addItems(withTitles: [lanText("黑色", "Black"), lanText("远程控制提示", "Session notice"), lanText("自定义图片", "Custom picture")])
        style.selectItem(at: ShieldStyle.allCases.firstIndex(of: saved.style) ?? 0)
        style.target = self
        style.action = #selector(update)
        choose.title = lanText("选择图片…", "Choose picture…")
        choose.bezelStyle = .rounded
        choose.target = self
        choose.action = #selector(selectPicture)
        detail.font = .systemFont(ofSize: 12)
        detail.widthAnchor.constraint(equalToConstant: 366).isActive = true
        let row = NSStackView(views: [style, choose])
        row.orientation = .horizontal
        let stack = NSStackView(views: [allowed, auto, lock, idleHold, row, detail])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.frame = NSRect(x: 0, y: 0, width: 376, height: 220)
        alert.accessoryView = stack
        alert.addButton(withTitle: lanText("保存", "Save"))
        alert.addButton(withTitle: lanText("取消", "Cancel"))
        update()
        while alert.runModal() == .alertFirstButtonReturn {
            let selected = ShieldStyle.allCases[style.indexOfSelectedItem]
            if selected == .picture && allowed.state == .on {
                if let imageData {
                    do {
                        let file = PrivacyPreferences.picture
                        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try imageData.write(to: file, options: .atomic)
                        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
                    } catch { fail(); continue }
                } else if !FileManager.default.isReadableFile(atPath: PrivacyPreferences.picture.path) {
                    selectPicture()
                    continue
                }
            }
            manager.configure(PrivacyPreferences(allowed: allowed.state == .on, automatic: auto.state == .on,
                                                 lockOnEnd: lock.state == .on, style: selected, holdWhileLocked: idleHold.state == .on))
            break
        }
    }

    @objc private func update() {
        let enabled = allowed.state == .on
        auto.isEnabled = enabled
        idleHold.isEnabled = enabled
        lock.isEnabled = enabled
        style.isEnabled = enabled
        choose.isEnabled = enabled && style.indexOfSelectedItem == 2
        detail.textColor = .secondaryLabelColor
        detail.stringValue = enabled ?
            lanText("样式下次开启时生效。图片仅保存在此 Mac。掉线时沿用空闲锁定中的重连宽限期。", "Style applies at next activation. Pictures stay on this Mac. Disconnects use the idle lock reconnect window.") :
            lanText("停用时，如正在遮挡，将断开所有连接并锁定 Mac。", "Disabling an active cover disconnects viewers and locks this Mac.")
    }

    private func fail() {
        detail.textColor = .systemOrange
        detail.stringValue = lanText("请选择可读取的 JPEG 或 PNG 图片，最大 8 MB。", "Choose a readable JPEG or PNG up to 8 MB.")
    }

    @objc private func selectPicture() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.jpeg, .png]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let file = panel.url else { return }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 4096]
        guard let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size <= 8 * 1024 * 1024,
              let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let data = NSBitmapImageRep(cgImage: thumb).representation(using: .jpeg, properties: [.compressionFactor: 0.9])
        else { fail(); return }
        imageData = data
        detail.textColor = .secondaryLabelColor
        detail.stringValue = lanText("已选择 ", "Selected ") + file.lastPathComponent
    }
}
