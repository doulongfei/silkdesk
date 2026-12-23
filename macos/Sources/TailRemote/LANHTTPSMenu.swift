import AppKit
import CryptoKit
import UniformTypeIdentifiers

@MainActor
final class LANHTTPSMenu: NSObject {
    private var server: HostHTTPServer?
    private var active: LANHTTPS?
    private var lastError: String?
    private var busy = false
    private let zh = Locale.preferredLanguages.first?.hasPrefix("zh") == true
    private func tr(_ en: String, _ cn: String) -> String { zh ? cn : en }

    weak var host: HostController?
    var onChange: (() -> Void)?
    private var watch: Task<Void, Never>?
    private var debounce: Task<Void, Never>?
    private var generation = 0
    private var root: Data?
    private var blocked = false
    private var backoff: UInt64 = 2
    private var reconciling = false
    private var pending = false

    func networkChanged(wake: Bool = false) {
        guard GatewaySharing.usingGateway, server != nil else { return }
        debounce?.cancel()
        debounce = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
            await self?.reconcile(force: wake)
        }
    }

    private func publish(_ plan: GatewayPlan?, _ cert: Data?, _ failure: String? = nil) {
        GatewaySharing.ready = plan
        GatewaySharing.error = failure
        root = cert
        lastError = failure
        onChange?()
    }

    func sync(_ server: HostHTTPServer, enabled: Bool) async {
        generation += 1
        let revision = generation
        self.server = enabled ? server : nil
        watch?.cancel()
        debounce?.cancel()
        active = nil
        blocked = false
        backoff = 2
        guard enabled else { publish(nil, nil); return }
        if GatewaySharing.usingGateway {
            try? await server.configureHTTPS(nil)
            guard revision == generation else { return }
            await reconcile()
            guard revision == generation else { return }
            watch = Task { [weak self] in
                while let self, revision == self.generation {
                    let delay: UInt64 = GatewaySharing.ready == nil ? self.backoff : 8
                    do { try await Task.sleep(nanoseconds: delay * 1_000_000_000) } catch { return }
                    guard revision == self.generation else { return }
                    await self.reconcile()
                }
            }
        } else {
            await server.stopGateway()
            guard revision == generation else { return }
            publish(nil, nil)
            guard let saved = LANHTTPS.saved else { return }
            do {
                try await server.configureHTTPS(saved)
                if revision == generation { active = saved }
            } catch { lastError = error.localizedDescription }
        }
    }

    private func reconcile(force: Bool = false) async {
        guard let server, GatewaySharing.usingGateway else { return }
        if reconciling { pending = true; return }
        reconciling = true
        defer {
            reconciling = false
            if pending { pending = false; networkChanged() }
        }
        let revision = generation
        guard let options = GatewayOptions.saved else {
            await server.stopGateway()
            publish(nil, nil, tr("Reconfigure HTTPS", "请重新配置 HTTPS"))
            return
        }
        let plan = GatewayPlan.current(options)
        if !force, plan == GatewaySharing.ready, await server.gatewayIsReady(plan) { return }
        guard generation == revision else { return }
        publish(nil, nil)
        await server.stopGateway()
        guard generation == revision else { return }
        guard !plan.addresses.isEmpty else {
            publish(nil, nil, tr("No approved LAN. Check network selection.", "未匹配到已授权网络，请检查网卡选择"))
            backoff = 8
            return
        }
        if blocked {
            publish(nil, nil, tr("Check keychain access and retry", "请检查钥匙串权限并重试"))
            backoff = 60
            return
        }
        do {
            let vault: GatewayVault
            do {
                vault = try await Task.detached { try GatewayVault.load(options.identity) }.value
            } catch {
                blocked = true
                throw error
            }
            guard revision == generation else { return }
            let binary = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/TailRemoteGateway")
            let cert = try await server.startGateway(plan, vault: vault, binary: binary)
            guard revision == generation else { return }
            guard plan == GatewayPlan.current(options) else {
                await server.stopGateway()
                pending = true
                return
            }
            UserDefaults.standard.set(Data(SHA256.hash(data: cert)), forKey: GatewayVault.pinKey(options.identity))
            publish(plan, cert)
            backoff = 2
        } catch {
            guard revision == generation else { return }
            publish(nil, nil, error.localizedDescription)
            backoff = min(60, backoff * 2)
        }
    }

    @objc private func configureGateway() {
        guard !busy, server != nil else { return }
        let previous = GatewayOptions.saved
        let alert = NSAlert()
        alert.messageText = tr("Automatic LAN HTTPS · Caddy", "自动局域网 HTTPS · Caddy")
        alert.informativeText = tr(
            "Select trusted networks only. Each entry matches the interface, subnet and router IP. Different Wi-Fi networks may share these values. Trust the exported root once per client. Dual mode keeps HTTP available on all interfaces.",
            "仅勾选可信网络。按网卡、子网和网关 IP 匹配，不同 Wi-Fi 可能具有相同参数。每台客户端需核对并信任一次根证书。双协议模式会保留所有接口上的 HTTP。")
        let port = NSTextField(string: String(previous?.port ?? LANHTTPS.saved?.port ?? 7445))
        let only = NSButton(checkboxWithTitle: tr("HTTPS only · disable HTTP", "仅 HTTPS，关闭 HTTP 入口"), target: nil, action: nil)
        only.state = (previous?.only ?? true) ? .on : .off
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
    @objc private func retry() {
        blocked = false
        Task { await reconcile(force: true) }
    }

    private func apply(_ options: GatewayOptions?) {
        guard let host, !busy, host.directConfig.enabled else { return }
        guard host.directConfig.port != options?.port else {
            NSAlert(error: LANHTTPS.Failure(tr("HTTP and HTTPS need separate ports", "HTTP 与 HTTPS 必须使用不同端口"))).runModal()
            return
        }
        let previous = GatewayOptions.saved
        do { try GatewayOptions.save(options) }
        catch { NSAlert(error: error).runModal(); return }
        busy = true
        // Serialize with enable, disable, passcode rotation and port edits.
        host.updateDirect { [weak self] result in
            guard let self else { return }
            self.busy = false
            switch result {
            case .failure(let error):
                try? GatewayOptions.save(previous)
                host.updateDirect { _ in }
                NSAlert(error: error).runModal()
            case .success(let config):
                guard config.enabled else { return }
                if let error = self.lastError { NSAlert(error: LANHTTPS.Failure(error)).runModal() }
                else if options != nil { self.exportRoot() }
            }
        }
    }

    @objc private func exportRoot() {
        guard let root else { return }
        let fingerprint = SHA256.hash(data: root).map { String(format: "%02X", $0) }.joined()
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "TailRemote-Root-\(fingerprint.prefix(8)).cer"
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
        if GatewaySharing.usingGateway {
            entry(GatewayOptions.httpEnabled ? "HTTPS + HTTP" : tr("HTTPS only", "仅 HTTPS"))
            for url in GatewaySharing.ready?.urls ?? [] { entry(url, #selector(copyGateway(_:))) }
            if root != nil {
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
