import AppKit
import SystemConfiguration

@MainActor
func lanText(_ zh: String, _ en: String) -> String {
    AppLanguage.shared.resolvedCode.hasPrefix("zh") ? zh : en
}

@MainActor
enum LANNames {
    static func names() -> [String: String] {
        var names: [String: String] = [:]
        for i in SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? [] {
            if let key = SCNetworkInterfaceGetBSDName(i) as String?,
               let value = SCNetworkInterfaceGetLocalizedDisplayName(i) as String? { names[key] = value }
        }
        return names
    }
}

/// The app's existing coordinator is the single writer for network settings.
@MainActor
final class LANNetworkCard {
    let view = HubTheme.makeStack(orientation: .vertical, alignment: .width, spacing: 8)
    private let manage = ModernButton(variant: .secondary, compact: true)
    private let mode = ModernButton(variant: .secondary, compact: true)
    private let certificate = ModernButton(variant: .secondary, compact: true)
    private let retry = ModernButton(variant: .secondary, compact: true)
    private let rows = NSStackView()
    private let heading = HubTheme.makeLabel("", size: 14, weight: .semibold)
    private weak var host: HostController?

    init() {
        view.addArrangedSubview(HubTheme.makeStack([heading, HubTheme.makeSpacer(), manage],
                                                  orientation: .horizontal, alignment: .centerY))
        let card = HubTheme.makeCard(cornerRadius: 14, hasShadow: false)
        let top = HubTheme.makeStack([HubTheme.makeSymbolView("checkmark.shield", size: 17, tint: .systemBlue),
                                     mode, HubTheme.makeSpacer(), retry], orientation: .horizontal, alignment: .centerY, spacing: 8)
        let cert = HubTheme.makeStack([HubTheme.makeSymbolView("doc.badge.gearshape", size: 17, tint: .systemBlue),
                                      certificate, HubTheme.makeSpacer()], orientation: .horizontal, alignment: .centerY, spacing: 8)
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 10
        let stack = HubTheme.makeStack([top, HubTheme.makeDivider(), rows, HubTheme.makeDivider(), cert],
                                       orientation: .vertical, alignment: .width, spacing: 10)
        card.addSubview(stack)
        stack.pinEdges(to: card, horizontal: 16, vertical: 12)
        view.addArrangedSubview(card)
        manage.onClick = { [weak self] in self?.host?.lanMenu?.configureGateway() }
        mode.onClick = manage.onClick
        retry.onClick = { [weak self] in self?.host?.lanMenu?.coordinator.restart() }
        certificate.onClick = { [weak self] in self?.host?.lanMenu?.showCertificate() }
    }

    func update(_ state: HubState, host: HostController) {
        self.host = host
        let options = state.gatewayOptions
        let gateway = host.lanMenu?.coordinator
        let manual = state.manualPort
        heading.stringValue = lanText("网络与安全", "Network & security")
        manage.configure(title: lanText("管理网络", "Networks"), leadingSymbol: "slider.horizontal.3")
        var title = "HTTP :\(state.directPort)"
        if let options {
            title = options.only ? lanText("仅 HTTPS", "HTTPS only") + " · \(options.port)" : "HTTPS :\(options.port)  +  " + title
        } else if GatewayViewModel.usingGateway {
            title = lanText("HTTPS 待配置", "Review HTTPS")
        } else if let manual {
            title = "HTTPS :\(manual)  +  " + title
        }
        mode.configure(title: title, trailingSymbol: "chevron.right")
        mode.isEnabled = state.directEnabled
        manage.isEnabled = state.directEnabled
        retry.configure(title: lanText("修复 HTTPS", "Repair HTTPS"), leadingSymbol: "arrow.clockwise")
        retry.isHidden = options == nil || !state.directEnabled || (state.directError == nil && state.gatewayIssues.isEmpty)
        certificate.configure(title: options == nil && manual != nil ? lanText("导出手动证书", "Export manual certificate") :
            lanText("证书管理", "Certificates"), trailingSymbol: "chevron.right")
        certificate.isEnabled = true
        for row in rows.arrangedSubviews { rows.removeArrangedSubview(row); row.removeFromSuperview() }
        if GatewayViewModel.usingGateway, let error = gateway?.lastError {
            let note = NSTextField(wrappingLabelWithString: LANHTTPSMenu.guidance(GatewayFault.code(error)))
            note.font = .systemFont(ofSize: 12)
            note.textColor = .systemOrange
            rows.addArrangedSubview(note)
            note.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        }
        let names = LANNames.names()
        func row(_ name: String, _ ip: String, _ info: String, _ color: NSColor) {
            let text = HubTheme.makeLabel(names[name] ?? name, size: 12.5, weight: .medium)
            text.lineBreakMode = .byTruncatingTail
            text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let id = HubTheme.makeLabel(names[name] == nil ? "" : name, size: 11, color: .secondaryLabelColor)
            let address = HubTheme.makeLabel(ip, size: 12, monospaced: true, color: .secondaryLabelColor)
            let note = HubTheme.makeLabel(info, size: 12, color: color)
            let wifi = (names[name] ?? "").lowercased().contains("wi-fi")
            let icon = HubTheme.makeSymbolView(wifi ? "wifi" : "network", size: 15, tint: .secondaryLabelColor)
            let stack = HubTheme.makeStack([icon, text, id, HubTheme.makeSpacer(), address, HubTheme.makeSpacer(minWidth: 10),
                                           HubTheme.makeDot(size: 6, color: color), note], orientation: .horizontal, alignment: .centerY, spacing: 8)
            rows.addArrangedSubview(stack)
            stack.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        }
        if state.directEnabled {
            for item in state.directInterfaces {
                row(item.name, item.address, item.httpsPort == nil ? "HTTP" : lanText("正常", "Ready"), item.httpsPort == nil ? .secondaryLabelColor : .systemGreen)
            }
            if let options {
                let live = GatewayAddress.discover()
                if gateway?.status == nil {
                    for item in live where options.networks.contains(item.network) {
                        row(item.name, item.ip, lanText("未就绪", "Not ready"), .systemOrange)
                    }
                }
                for (ip, reason) in state.gatewayIssues.sorted(by: { $0.key < $1.key }) {
                    row(live.first { $0.ip == ip }?.name ?? "LAN", ip, reason == "bind" ? lanText("端口占用", "Port busy") : reason, .systemOrange)
                }
                for key in options.networks where !live.contains(where: { $0.network == key }) {
                    let fields = key.split(separator: " ")
                    row(fields.first.map(String.init) ?? "LAN", fields.dropFirst().first.map(String.init) ?? "", lanText("离线", "Offline"), .secondaryLabelColor)
                }
            }
        }
        if rows.arrangedSubviews.isEmpty {
            rows.addArrangedSubview(HubTheme.makeLabel(state.directEnabled ? lanText("暂无可用地址", "No address available") :
                lanText("请先开启直连网络", "Enable Direct Network first"), size: 12, color: .secondaryLabelColor))
        }
    }
}

@MainActor
final class LANSettings: NSObject {
    private let model: HubViewModel
    private let method = NSSegmentedControl(labels: [lanText("随机生成", "Random"), lanText("手动设置", "Custom")],
                                           trackingMode: .selectOne, target: nil, action: nil)
    private let first = NSSecureTextField()
    private let confirm = NSSecureTextField()
    private let generated = NSTextField(labelWithString: "")
    private let generate = NSButton()
    private let error = NSTextField(wrappingLabelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private var host: HostController { model.host }
    private var saving = false

    init(model: HubViewModel) {
        self.model = model
        super.init()
        method.target = self
        method.action = #selector(toggleMethod)
        generate.title = lanText("重新生成", "Regenerate")
        generate.bezelStyle = .rounded
        generate.target = self
        generate.action = #selector(randomize)
        first.placeholderString = lanText("新授权码", "New passcode")
        confirm.placeholderString = lanText("确认授权码", "Confirm passcode")
        generated.font = .monospacedSystemFont(ofSize: 16, weight: .medium)
        generated.isSelectable = true
        error.textColor = .systemOrange
    }

    @objc private func randomize() {
        generated.stringValue = String(LocalKeyStore.generateKey().prefix(20))
    }

    @objc private func toggleMethod() {
        let manual = method.selectedSegment == 1
        generated.isHidden = manual
        generate.isHidden = manual
        first.isHidden = !manual
        confirm.isHidden = !manual
        detail.stringValue = manual ? lanText("4–128 个字符，区分大小写。短码容易被猜中，建议使用长密码。", "4–128 characters, case sensitive. Prefer a long passphrase.") :
            lanText("请在保存前记录新码，之后无法查看。", "Record this code now. It cannot be retrieved after saving.")
        error.stringValue = ""
    }

    private func accessory(_ fields: [NSView], height: CGFloat) -> NSView {
        let stack = NSStackView(views: fields)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 9
        stack.frame = NSRect(x: 0, y: 0, width: 376, height: height)
        for field in fields where field is NSTextField {
            if !field.constraints.contains(where: { $0.identifier == "LANSettings.width" }) {
                let width = field.widthAnchor.constraint(equalToConstant: 370)
                width.identifier = "LANSettings.width"
                width.isActive = true
            }
        }
        return stack
    }

    func editCode() {
        guard !saving else { return }
        let alert = NSAlert()
        let secure = GatewayOptions.saved?.only == true
        alert.messageText = lanText("设置授权码", "Set passcode")
        let warning = lanText("保存后将断开 \(host.media.directCount) 个直连会话，旧授权码和邀请失效。",
                              "Saving ends \(host.media.directCount) direct sessions and revokes previous codes and invitations.")
        let legacy = !host.directConfig.protectedCode && !host.directConfig.token.isEmpty
        var views = [NSView]()
        if legacy {
            let reveal = NSButton(title: lanText("复制当前兼容码", "Copy current legacy code"), target: self, action: #selector(copyLegacy))
            views += [reveal]
        }
        let save = alert.addButton(withTitle: secure ? lanText("保存更改", "Save") : lanText("重置随机码", "Reset random code"))
        alert.addButton(withTitle: lanText("取消", "Cancel"))
        if secure {
            method.selectedSegment = 1
            first.stringValue = ""
            confirm.stringValue = ""
            randomize()
            toggleMethod()
            views += [method, first, confirm, generated, generate, detail, error]
            alert.informativeText = lanText("固定地址登录和空闲解锁共用此授权码。", "Sign in and unlock with this passcode.") + "\n" + warning
            alert.accessoryView = accessory(views, height: legacy ? 239 : 208)
            alert.window.initialFirstResponder = first
            alert.addButton(withTitle: lanText("切换到兼容随机码", "Use legacy random code"))
        } else {
            alert.informativeText = lanText("手动授权码需在管理网络中开启「仅 HTTPS」。当前模式保留原有随机码。", "Choose HTTPS only in Networks to set a custom passcode. This mode uses legacy random codes.") + "\n" + warning
            if legacy { alert.accessoryView = accessory(views, height: 34) }
            alert.addButton(withTitle: lanText("管理网络…", "Networks…"))
        }
        save.keyEquivalent = ""
        defer { first.stringValue = ""; confirm.stringValue = ""; generated.stringValue = "" }
        while true {
            let choice = alert.runModal()
            if choice == .alertThirdButtonReturn {
                if secure { model.rotateDirectToken() } else { host.lanMenu?.configureGateway() }
                return
            }
            guard choice == .alertFirstButtonReturn else { return }
            guard secure else { model.rotateDirectToken(); return }
            let manual = method.selectedSegment == 1
            let value = manual ? first.stringValue : generated.stringValue
            guard DirectNetworkConfig.validNewCode(value) else {
                error.stringValue = lanText("请输入 4–128 个字符，首尾不含空白。", "Use 4–128 characters, without edge whitespace.")
                continue
            }
            guard !manual || DirectNetworkConfig.constantTimeEqual(value, confirm.stringValue) else {
                error.stringValue = lanText("两次输入不一致。", "Passcodes do not match.")
                continue
            }
            saving = true
            Task { [self] in
                do {
                    let record = try await AccessCode.shared.process(value)
                    guard record.hasPrefix("tr-argon2id-v1:") else { throw LANHTTPS.Failure("Passcode storage failed") }
                    host.updateDirect(credential: record) { [self] result in
                        saving = false
                        model.refreshLocal()
                        if case .failure(let error) = result { NSAlert(error: error).runModal() }
                    }
                } catch { saving = false; NSAlert(error: error).runModal() }
            }
            return
        }
    }

    @objc private func copyLegacy() {
        guard !host.directConfig.protectedCode else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(host.directConfig.token, forType: .string)
    }

    func editIdle() {
        let alert = NSAlert()
        alert.messageText = lanText("空闲锁定", "Idle lock")
        alert.informativeText = lanText("各浏览器登录会话独立计时。键鼠和切屏会重置计时。锁定后停止画面、声音、键鼠与文件传输，Mac 本机保持运行。", "Each browser login has a separate timer. Input and display switches restart it. Locking stops media, input and transfers without locking macOS.")
        let settings = IdlePolicy.saved
        let values = IdlePolicy.choices
        let duration = NSSegmentedControl(labels: values.map { $0 == 0 ? lanText("关闭", "Off") : "\($0)" + lanText(" 分", "m") }, trackingMode: .selectOne, target: nil, action: nil)
        duration.selectedSegment = values.firstIndex(of: settings.minutes) ?? 1
        let warn = NSButton(checkboxWithTitle: lanText("锁定前 30 秒提醒", "Warn 30 seconds before locking"), target: nil, action: nil)
        warn.state = settings.warn ? .on : .off
        alert.accessoryView = accessory([duration, NSTextField(labelWithString: lanText("解锁方式    当前 TailRemote 授权码", "Unlock with your TailRemote passcode")), warn], height: 96)
        alert.addButton(withTitle: lanText("保存", "Save"))
        alert.addButton(withTitle: lanText("取消", "Cancel"))
        alert.addButton(withTitle: lanText("立即锁定全部直连", "Lock all direct sessions"))
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            let policy = IdlePolicy(minutes: values[duration.selectedSegment], warn: warn.state == .on)
            host.sessionManager?.configure(policy)
            policy.save()
        case .alertThirdButtonReturn:
            host.lockDirect()
        default: return
        }
        model.refreshLocal()
        model.notifyChange()
    }
}
