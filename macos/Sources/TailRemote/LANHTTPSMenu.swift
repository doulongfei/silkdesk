import AppKit
import UniformTypeIdentifiers

@MainActor
final class LANHTTPSMenu: NSObject {
    private var server: HostHTTPServer?
    private var active: LANHTTPS?
    private var lastError: String?
    private var busy = false
    private let zh = Locale.preferredLanguages.first?.hasPrefix("zh") == true
    private func tr(_ en: String, _ cn: String) -> String { zh ? cn : en }

    func sync(_ server: HostHTTPServer, enabled: Bool) async {
        self.server = enabled ? server : nil
        active = nil
        lastError = nil
        guard enabled, let saved = LANHTTPS.saved else { return }
        do {
            try await server.configureHTTPS(saved)
            active = saved
        } catch { lastError = error.localizedDescription }
    }

    func append(to menu: NSMenu) {
        let title = tr("LAN HTTPS", "局域网 HTTPS")
        let item = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
        let sub = NSMenu(title: title)
        item.submenu = sub
        func entry(_ label: String, _ action: Selector? = nil) {
            sub.addItem(withTitle: label, action: action, keyEquivalent: "").target = self
        }
        if busy { entry(tr("Configuring…", "正在配置…")); return }
        guard server != nil else { entry(tr("Enable Direct Network first", "请先开启直连网络")); return }
        if let lastError { entry(lastError) }
        if let active {
            entry(active.url, #selector(copyURL))
            entry(tr("Export public certificate…", "导出公有证书…"), #selector(exportCertificate))
            sub.addItem(.separator())
        }
        entry(tr("Create LAN certificate…", "生成局域网证书…"), #selector(create))
        entry(tr("Import PKCS#12…", "导入 PKCS#12 证书…"), #selector(importIdentity))
        if LANHTTPS.saved != nil { entry(tr("Disable HTTPS", "关闭 HTTPS"), #selector(disable)) }
    }

    @objc private func copyURL() {
        guard let active else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(active.url, forType: .string)
    }

    @objc private func exportCertificate() {
        guard let active else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "TailRemote-\(active.host).cer"
        panel.message = "\(active.url)\nSHA-256  \(active.fingerprint)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try active.certificates[0].write(to: url, options: .atomic) }
        catch { NSAlert(error: error).runModal() }
    }

    @objc private func disable() {
        guard let server else { return }
        busy = true
        Task {
            defer { busy = false }
            try? await server.configureHTTPS(nil)
            UserDefaults.standard.removeObject(forKey: LANHTTPS.settingsKey)
            active = nil
            lastError = nil
        }
    }

    @objc private func create() { setup(file: nil) }
    @objc private func importIdentity() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = ["p12","pfx"].compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setup(file: url)
    }

    private func setup(file: URL?) {
        guard let server, !busy else { return }
        let alert = NSAlert()
        alert.messageText = tr("Enable LAN HTTPS", "启用局域网 HTTPS")
        let existing = LANHTTPS.saved
        let host = NSTextField(string: existing?.host ?? DirectNetwork.interfaces().first?.address ?? "")
        let port = NSTextField(string: String(existing?.port ?? 7445))
        let pass = NSSecureTextField()
        pass.placeholderString = tr("PKCS#12 password", "证书密码")
        let fields = NSStackView(views: [host, port])
        fields.orientation = .vertical
        fields.alignment = .leading
        fields.frame = NSRect(x: 0, y: 0, width: 330, height: file == nil ? 60 : 94)
        if file != nil { fields.addArrangedSubview(pass) }
        for field in fields.arrangedSubviews { field.widthAnchor.constraint(equalToConstant: 330).isActive = true }
        alert.accessoryView = fields
        alert.window.initialFirstResponder = host
        alert.informativeText = tr("Enter the Mac's LAN IPv4 or DNS name and HTTPS port. The identity is added to your login keychain. HTTP stays available with the same passcode.",
            "填写 Mac 的局域网 IPv4 或域名，以及 HTTPS 端口。证书和私钥会加入登录钥匙串。原 HTTP 入口仍使用同一连接码。")
            + "\n" + (file == nil ? tr("The new certificate lasts 180 days. Windows needs to trust the exported public certificate.", "新证书有效期 180 天。需在 Windows 端核对并信任导出的公有证书。") :
                tr("Use a certificate whose SAN matches this address.", "请使用包含此地址的证书。"))
        alert.addButton(withTitle: tr("Enable", "启用"))
        alert.addButton(withTitle: tr("Cancel", "取消"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = host.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let number = UInt16(port.stringValue) ?? 0
        let password = pass.stringValue
        pass.stringValue = ""
        busy = true
        Task {
            defer { busy = false }
            do {
                let (config, identity) = try await Task.detached {
                    if let file {
                        return try LANHTTPS.load(Data(contentsOf: file), password: password, host: name, port: number)
                    }
                    return try LANHTTPS.generate(host: name, port: number)
                }.value
                guard self.server === server else { return }
                try await server.configureHTTPS(config, identity: identity)
                guard self.server === server else { return }
                UserDefaults.standard.set(try JSONEncoder().encode(config), forKey: LANHTTPS.settingsKey)
                active = config
                lastError = nil
                let info = NSAlert()
                info.messageText = config.url
                info.informativeText = "SHA-256\n\(config.fingerprint)"
                info.addButton(withTitle: tr("Copy address", "复制地址"))
                info.addButton(withTitle: tr("Export public certificate…", "导出公有证书…"))
                if info.runModal() == .alertFirstButtonReturn { copyURL() } else { exportCertificate() }
            } catch {
                await sync(server, enabled: self.server === server)
                NSAlert(error: error).runModal()
            }
        }
    }
}
