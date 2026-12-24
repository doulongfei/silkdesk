import AppKit
import CryptoKit
import UniformTypeIdentifiers

@MainActor
final class LANHTTPSMenu: NSObject {
    let coordinator = GatewayCoordinator()
    private var server: HostHTTPServer? { coordinator.server }
    private var active: LANHTTPS? {
        get { coordinator.manual }
        set { coordinator.manual = newValue; coordinator.onChange?() }
    }
    private var lastError: String? {
        get { coordinator.lastError }
        set { coordinator.lastError = newValue }
    }
    private var root: Data? { coordinator.status?.root }
    private var busy = false
    private var zh: Bool { AppLanguage.shared.resolvedCode.hasPrefix("zh") }
    private func tr(_ en: String, _ cn: String) -> String { zh ? cn : en }

    static func guidance(_ code: String) -> String {
        let message: String
        switch GatewayFault.advice(code) {
        case "verify-backup":
            message = lanText("根证书文件缺失或损坏。请到证书管理检查原证书备份。", "Missing or damaged CA. Check the backup in Certificates.")
        case "restore-key-file":
            message = lanText("请从备份恢复原来的 Security 密钥文件，再点「修复 HTTPS」。",
                              "Restore the original key file in Security from backup, then use Repair HTTPS.")
        case "check-key-file":
            message = lanText("检查磁盘空间和本机密钥权限。Security 目录应为 700，密钥文件应为 600。",
                              "Check free space and ownership. Use mode 700 for Security and 600 for key files.")
        case "unlock-keychain":
            message = lanText("请点「修复 HTTPS」，授权从旧钥匙串迁移到本地密钥文件。",
                              "Use Repair HTTPS to migrate the old keychain item to a local key file.")
        case "restore-keychain":
            message = lanText("请先恢复原钥匙串记录。备份需要原密钥。", "Restore the original keychain entry to use the backup.")
        case "review-networks":
            message = lanText("请在管理网络中检查已授权的局域网。", "Review trusted interfaces in Networks.")
        case "check-port":
            message = lanText("请检查 HTTPS 端口是否被占用。", "Check for an HTTPS port conflict.")
        case "check-clock-expiry":
            message = lanText("请检查系统时间和证书有效期。", "Check the clock and certificate validity.")
        case "check-storage":
            message = lanText("请检查证书目录权限和可用空间。", "Check storage permissions and available space.")
        default:
            message = lanText("请核对证书指纹和网关状态。", "Check the CA fingerprint and gateway status.")
        }
        return message + " · " + code
    }

    func showCertificate() {
        guard !busy else { return }
        guard let options = GatewayOptions.saved else {
            if active != nil && !GatewayViewModel.usingGateway { exportCertificate() }
            else { configureGateway() }
            return
        }
        busy = true
        Task { @MainActor in
            let report = await coordinator.verify(options.identity)
            busy = false
            guard options == GatewayOptions.saved else { return }
            showHealth(options, report: report)
        }
    }

    private func showHealth(_ options: GatewayOptions, report: VaultReport) {
        let alert = NSAlert()
        alert.messageText = tr("LAN certificates", "局域网证书管理")
        let current = coordinator.status
        let pin = UserDefaults.standard.data(forKey: GatewayVault.pinKey(options.identity))
        let fingerprint = pin.flatMap { bytes in
            bytes.count == 32 ? bytes.map { String(format: "%02X", $0) }.joined(separator: " ") : nil
        } ?? "—"
        var lines = [tr("Stored SHA-256", "已记录的 SHA-256") + "\n" + fingerprint,
                     tr("Expires (UTC)  ", "到期时间（UTC）  ") + (current?.expires ?? "—"),
                     tr("Encrypted backup  ", "加密备份  ") + report.backup]
        if report.error.isEmpty { lines.append(tr("CA, key and pin match", "证书、私钥和指纹一致")) }
        else { lines.append(Self.guidance(report.error)) }
        if pin == nil && ["missing-root", "keychain-missing"].contains(report.error) {
            lines.append(tr("Setup may be incomplete. Check the port and old backups before initializing a new CA.",
                            "初始化可能未完成。请先检查端口和原备份，确认无法恢复后再重新初始化。"))
        }
        if let lastError, GatewayFault.code(lastError) != report.error { lines.append(Self.guidance(GatewayFault.code(lastError))) }
        if server == nil { lines.append(tr("Enable Direct Network to repair HTTPS.", "开启直连网络后可修复 HTTPS。")) }
        alert.informativeText = lines.joined(separator: "\n\n")
        alert.addButton(withTitle: tr("Close", "关闭"))
        var actions: [() -> Void] = []
        func action(_ title: String, _ run: @escaping () -> Void) {
            alert.addButton(withTitle: title)
            actions.append(run)
        }
        if let root, pin == Data(SHA256.hash(data: root)) {
            action(tr("Export public CA…", "导出根证书…")) { self.exportRoot() }
        }
        if server != nil {
            action(tr("Repair HTTPS", "修复 HTTPS")) { self.coordinator.restart() }
            if report.backup == "ready" && GatewayFault.advice(report.error) == "verify-backup" {
                action(tr("Restore backup…", "恢复原证书…")) { self.confirmRestore(options.identity) }
            }
            let missing = pin == nil && ["missing-root", "keychain-missing"].contains(report.error)
            action(missing ? tr("Initialize a new CA…", "重新初始化根证书…") :
                tr("Replace root CA…", "更换根证书…")) { self.rotateRoot() }
        }
        let index = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue - 1
        if actions.indices.contains(index), options == GatewayOptions.saved { actions[index]() }
    }

    private func confirmRestore(_ id: UUID) {
        let alert = NSAlert()
        alert.messageText = tr("Restore the original LAN certificate?", "恢复原局域网证书？")
        alert.informativeText = tr("Restart HTTPS and repair damaged files only if the encrypted backup matches the stored fingerprint.",
                                    "将重启 HTTPS。仅当加密备份与原指纹一致时才修复损坏的文件，无需重新信任证书。")
        alert.addButton(withTitle: tr("Cancel", "取消"))
        alert.addButton(withTitle: tr("Restore", "恢复"))
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        coordinator.restart(restore: id)
    }

    @objc func configureGateway() {
        guard !busy else { return }
        guard server != nil else {
            NSAlert(error: LANHTTPS.Failure(tr("Enable Direct Network first", "请先开启直连网络"))).runModal()
            return
        }
        let previous = GatewayOptions.saved
        let alert = NSAlert()
        alert.messageText = tr("Automatic LAN HTTPS · Caddy", "自动局域网 HTTPS · Caddy")
        alert.informativeText = tr(
            "Select trusted networks only. Each entry matches the interface, subnet and router IP. Different Wi-Fi networks may share these values. Trust the exported root once per client. Dual mode accepts HTTP requests only from selected networks.",
            "仅勾选可信网络。按网卡、子网和网关 IP 匹配，不同 Wi-Fi 可能具有相同参数。每台客户端需核对并信任一次根证书。双协议模式仅允许所选网络访问 HTTP。")
        let port = NSTextField(string: String(previous?.port ?? LANHTTPS.saved?.port ?? 7445))
        let only = NSButton(checkboxWithTitle: tr("HTTPS only · disable HTTP", "仅 HTTPS，关闭 HTTP 入口"), target: nil, action: nil)
        only.state = (previous?.only ?? true) ? .on : .off
        if previous == nil && GatewayViewModel.usingGateway { only.isEnabled = false }
        let current = GatewayAddress.discover()
        let networks = Set(current.map(\.network) + (previous?.networks ?? [])).sorted()
        guard !networks.isEmpty else {
            NSAlert(error: LANHTTPS.Failure(tr("No private IPv4 network", "未找到局域网 IPv4 网卡"))).runModal()
            return
        }
        let stack = NSStackView(views: [NSTextField(labelWithString: tr("HTTPS port", "HTTPS 端口")), port, only])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        port.widthAnchor.constraint(equalToConstant: 120).isActive = true
        let toggles = networks.map { name -> NSButton in
            let online = current.contains { $0.network == name }
            let label = name + (online ? "" : tr(" · offline", " · 离线"))
            let button = NSButton(checkboxWithTitle: label, target: nil, action: nil)
            button.state = previous?.networks.contains(name) == true ? .on : .off
            stack.addArrangedSubview(button)
            return button
        }
        stack.frame = NSRect(x: 0, y: 0, width: 400, height: 90 + toggles.count * 26)
        alert.accessoryView = stack
        alert.addButton(withTitle: tr("Apply", "应用"))
        alert.addButton(withTitle: tr("Cancel", "取消"))
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let selected = zip(networks, toggles).compactMap { $0.1.state == .on ? $0.0 : nil }
        guard let number = UInt16(port.stringValue), DirectNetworkConfig.isValidPort(number),
              current.contains(where: { selected.contains($0.network) }) else {
            NSAlert(error: LANHTTPS.Failure(tr("Select a current network and a valid port", "请选择当前网络并填写有效端口"))).runModal()
            return
        }
        apply(GatewayOptions(port: number, only: only.state == .on, networks: selected, identity: GatewayOptions.currentIdentity))
    }

    @objc private func rotateRoot() {
        guard var options = GatewayOptions.saved else { return }
        let alert = NSAlert()
        alert.messageText = tr("Replace the LAN root CA?", "更换局域网根证书？")
        alert.informativeText = tr("Remove trust for the old root and install the new root on every client. The old encrypted files remain for recovery.",
            "每台客户端都需移除旧根证书的信任并安装新根证书。旧加密文件会保留供恢复。")
        alert.addButton(withTitle: tr("Cancel", "取消"))
        alert.addButton(withTitle: tr("Replace", "更换"))
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        options.identity = UUID()
        apply(options)
    }

    @objc private func resumeLegacy() { apply(nil) }
    @objc private func retry() { coordinator.restart() }

    private func apply(_ options: GatewayOptions?) {
        guard !busy else { return }
        busy = true
        coordinator.apply(options) { [weak self] error in
            guard let self else { return }
            self.busy = false
            // Return to the direct-update queue before opening any modal UI.
            Task { @MainActor [weak self] in
                if let error { NSAlert(error: error).runModal() }
                else if let options, self?.coordinator.status?.plan.options == options { self?.exportRoot() }
            }
        }
    }

    @objc private func exportRoot() {
        guard let root else { return }
        let fingerprint = SHA256.hash(data: root).map { String(format: "%02X", $0) }.joined()
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "SilkDesk-Root-\(fingerprint.prefix(8)).cer"
        panel.message = tr("Verify before trusting. Public certificate only.", "安装前请核对指纹。仅导出公开根证书。") + "\nSHA-256  " + fingerprint
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try root.write(to: url, options: .atomic) } catch { NSAlert(error: error).runModal() }
    }

    @objc private func copyGateway(_ sender: NSMenuItem) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(sender.title, forType: .string)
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
        entry(tr("Automatic HTTPS · Caddy…", "自动 HTTPS · Caddy…"), #selector(configureGateway))
        if GatewayViewModel.usingGateway {
            entry(GatewayOptions.httpEnabled ? "HTTPS + HTTP" : tr("HTTPS only", "仅 HTTPS"))
            for url in GatewayViewModel.ready?.urls ?? [] { entry(url, #selector(copyGateway(_:))) }
            for (ip, code) in (coordinator.status?.issues ?? [:]).sorted(by: { $0.key < $1.key }) {
                let reason = code == "bind" ? tr("Port busy or unavailable", "端口占用或不可用") : code
                entry("⚠ \(ip) · \(reason)")
            }
            if root != nil {
                entry(tr("Single-use links · 2 min", "分享链接和二维码单次有效 · 2 分钟"))
                entry(tr("Root certificate and SHA-256…", "导出根证书与查看 SHA-256…"), #selector(exportRoot))
            }
            entry(tr("Restart and verify", "重启并校验证书"), #selector(retry))
            entry(tr("Replace root CA…", "更换根证书…"), #selector(rotateRoot))
            sub.addItem(.separator())
            entry(LANHTTPS.saved == nil ? tr("Return to HTTP", "恢复 HTTP") : tr("Restore manual HTTPS + HTTP", "恢复手动 HTTPS 和 HTTP"), #selector(resumeLegacy))
            return
        }
        sub.addItem(.separator())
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
        panel.nameFieldStringValue = "SilkDesk-\(active.host).cer"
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
                await coordinator.sync(server, enabled: self.server === server)
                NSAlert(error: error).runModal()
            }
        }
    }
}
