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

extension GatewayVPNEndpoint {
    @MainActor var statusText: String {
        needsReview ? lanText("待确认", "Review needed") : lanText("离线", "Offline")
    }
}

/// The app's existing coordinator is the single writer for network settings.
@MainActor
final class LANNetworkCard: NSObject {
    let view = HubTheme.makeStack(orientation: .vertical, alignment: .width, spacing: 8)
    let rows = NSStackView()
    let privacy = ModernButton(variant: .secondary, compact: true, fillsWidth: true)
    let retry = ModernButton(variant: .secondary, compact: true, fillsWidth: true)
    private weak var host: HostController?

    override init() {
        super.init()
        rows.translatesAutoresizingMaskIntoConstraints = false
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 10
        view.addArrangedSubview(privacy)
        retry.onClick = { [weak self] in self?.host?.lanMenu?.restartGateway() }
    }

    static func reason(_ reason: String) -> String {
        switch reason {
        case "bind": return lanText("端口占用", "Port busy")
        case "interface": return lanText("核对隧道", "Check VPN")
        case "self-connect": return lanText("监听自检失败", "Listener failed")
        case "tls-handshake": return lanText("TLS 握手失败", "Handshake failed")
        case "tls-identity": return lanText("证书校验失败", "Certificate failed")
        case "backend": return lanText("服务无响应", "Service unavailable")
        default: return reason
        }
    }

    func update(_ state: HubState, host: HostController) {
        self.host = host
        privacy.configure(title: host.media.privacy.statusTitle, leadingSymbol: "eye.slash", trailingSymbol: "chevron.right")
        let options = state.gatewayOptions
        let gateway = host.lanMenu?.coordinator
        retry.configure(title: lanText("修复 HTTPS", "Repair HTTPS"), leadingSymbol: "arrow.clockwise")
        retry.isHidden = options == nil || !state.directEnabled || GatewayFault.code(gateway?.lastError) == "no-network"
            || (state.directError == nil && state.gatewayIssues.isEmpty)
        rows.isHidden = false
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
            let tunnel = VPNPolicy.tunnelName(name)
            let text = HubTheme.makeLabel(tunnel ? "VPN" : (names[name] ?? name), size: 12.5, weight: .medium)
            text.lineBreakMode = .byTruncatingTail
            text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let id = HubTheme.makeLabel(!tunnel && names[name] == nil ? "" : name, size: 11, color: .secondaryLabelColor)
            let address = HubTheme.makeLabel(ip, size: 12, monospaced: true, color: .secondaryLabelColor)
            let note = HubTheme.makeLabel(info, size: 12, color: color)
            let wifi = (names[name] ?? "").lowercased().contains("wi-fi")
            let icon = HubTheme.makeSymbolView(tunnel ? "lock.shield" : (wifi ? "wifi" : "network"), size: 15, tint: .secondaryLabelColor)
            let stack = HubTheme.makeStack([icon, text, id, HubTheme.makeSpacer(), address, HubTheme.makeSpacer(minWidth: 10),
                                           HubTheme.makeDot(size: 6, color: color), note], orientation: .horizontal, alignment: .centerY, spacing: 8)
            rows.addArrangedSubview(stack)
            stack.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        }
        if state.directEnabled {
            if let options {
                let live = state.gatewayAddresses
                if gateway?.status == nil {
                    for item in live where item.approved(by: options) != nil {
                        row(item.name, item.ip, lanText("未就绪", "Not ready"), .systemOrange)
                    }
                }
                for (ip, reason) in state.gatewayIssues.sorted(by: { $0.key < $1.key }) {
                    let hint = Self.reason(reason)
                    row(live.first { $0.ip == ip }?.name ?? "LAN", ip, hint, .systemRed)
                }
                for endpoint in state.unavailableVPN {
                    row(endpoint.name, endpoint.address, endpoint.statusText,
                        endpoint.needsReview ? .systemOrange : .secondaryLabelColor)
                }
                for key in options.networks where !live.contains(where: { $0.network == key }) {
                    let fields = key.split(separator: " ")
                    row(fields.first.map(String.init) ?? "LAN", fields.dropFirst().first.map(String.init) ?? "", lanText("离线", "Offline"), .secondaryLabelColor)
                }
            }
        }
        rows.isHidden = rows.arrangedSubviews.isEmpty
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
    private var nextMode: TemporaryMode = .single
    private var nextMinutes = 10

    init(model: HubViewModel) {
        self.model = model
        super.init()
        method.target = self
        method.action = #selector(toggleMethod)
        generate.bezelStyle = .rounded
        generate.target = self
        generate.action = #selector(randomize)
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
        method.setLabel(lanText("随机生成", "Random"), forSegment: 0)
        method.setLabel(lanText("手动设置", "Custom"), forSegment: 1)
        confirm.placeholderString = lanText("确认授权码", "Confirm passcode")
        first.placeholderString = lanText("新授权码", "New passcode")
        generate.title = lanText("重新生成", "Regenerate")
        guard !saving else { return }
        let alert = NSAlert()
        let secure = GatewayOptions.saved?.only == true
        alert.messageText = lanText("固定授权码", "Fixed passcode")
        let warning = lanText("保存将结束固定码登录，撤销未使用的邀请。已连接的临时会话不受影响。",
                              "Saving ends fixed logins and unused invitations. Active guest sessions continue.")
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
            alert.informativeText = lanText("手动或随机设置的固定码长期有效，可登录和解锁。", "Both custom and generated fixed codes remain valid until changed.") + "\n" + warning
            alert.accessoryView = accessory(views, height: legacy ? 239 : 208)
            alert.window.initialFirstResponder = first
            if !host.directConfig.fixedDisabled {
                alert.addButton(withTitle: lanText("停用固定码", "Disable fixed login"))
            } else if !host.directConfig.fixedVerifier.isEmpty {
                alert.addButton(withTitle: lanText("恢复原固定码", "Re-enable previous code"))
            } else {
                alert.addButton(withTitle: lanText("保持停用", "Keep disabled"))
            }
            alert.addButton(withTitle: lanText("高级 · 切换到兼容随机码…", "Advanced · Use legacy code…"))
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
                if secure { toggleFixed() } else { host.lanMenu?.configureGateway() }
                return
            }
            if secure && choice.rawValue == NSApplication.ModalResponse.alertFirstButtonReturn.rawValue + 3 {
                if confirmAction(lanText("替换为兼容随机码？", "Replace with a legacy code?"), warning) {
                    model.rotateDirectToken()
                }
                return
            }
            guard choice == .alertFirstButtonReturn else { return }
            guard secure else { model.rotateDirectToken(); return }
            let manual = method.selectedSegment == 1
            let value = manual ? first.stringValue : generated.stringValue
            guard host.sessionManager?.conflicts(value) != true else {
                error.stringValue = lanText("请勿复用临时授权码。", "Choose a different code from any temporary code.")
                continue
            }
            guard DirectNetworkConfig.validNewCode(value) else {
                error.stringValue = lanText("请输入 4–128 个字符，首尾不含空白。", "Use 4–128 characters, without edge whitespace.")
                continue
            }
            guard !manual || DirectNetworkConfig.constantTimeEqual(value, confirm.stringValue) else {
                error.stringValue = lanText("两次输入不一致。", "Passcodes do not match.")
                continue
            }
            if manual && value.count < 8 && !confirmAction(
                lanText("使用较短的固定码？", "Use a short passcode?"),
                lanText("短码容易被猜中，建议使用至少 12 个字符的长密码。", "Short codes are easy to guess. Prefer at least 12 characters.")) {
                continue
            }
            saving = true
            Task { [self] in
                do {
                    let record = try await AccessCode.shared.process(value)
                    guard record.hasPrefix("tr-argon2id-v1:") else { throw LANHTTPS.Failure("Passcode storage failed") }
                    guard host.sessionManager?.conflicts(value) != true else { throw LANHTTPS.Failure("Temporary code in use") }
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

    private func confirmAction(_ title: String, _ detail: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: lanText("取消", "Cancel"))
        alert.addButton(withTitle: lanText("确认", "Confirm"))
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func toggleFixed() {
        let config = host.directConfig
        let next: String
        if config.fixedDisabled {
            guard !config.fixedVerifier.isEmpty else { return }
            next = config.fixedVerifier
        } else {
            guard confirmAction(lanText("停用固定码登录？", "Disable fixed login?"),
                lanText("结束固定码登录并撤销未使用邀请。临时码和新邀请仍可用。兼容码无法恢复。", "Ends fixed logins and unused invitations. New invites and temporary codes still work. Legacy codes cannot be restored.")) else { return }
            next = DirectNetworkConfig.disabledPrefix + (config.protectedCode ? config.token : "")
        }
        saving = true
        host.updateDirect(credential: next) { [self] result in
            saving = false
            model.refreshLocal()
            if case .failure(let error) = result { NSAlert(error: error).runModal() }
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
        alert.informativeText = lanText("各登录独立计时，键鼠和切屏重置计时。锁定后停止音视频与输入，Mac 保持运行。固定码已授权的文件任务可继续，访客任务暂停。", "Input or display switches reset each login’s timer. Lock stops media and input without locking macOS. Authorized fixed-code transfers may continue. Guest transfers pause.")
        let settings = IdlePolicy.saved
        let values = IdlePolicy.choices
        let duration = NSSegmentedControl(labels: values.map { $0 == 0 ? lanText("关闭", "Off") : "\($0)" + lanText(" 分", "m") }, trackingMode: .selectOne, target: nil, action: nil)
        duration.selectedSegment = values.firstIndex(of: settings.minutes) ?? 1
        let warn = NSButton(checkboxWithTitle: lanText("锁定前 30 秒提醒", "Warn 30 seconds before locking"), target: nil, action: nil)
        warn.state = settings.warn ? .on : .off
        let grace = NSPopUpButton(frame: .zero, pullsDown: false)
        for value in IdlePolicy.graceChoices {
            grace.addItem(withTitle: lanText("访客重连宽限期", "Guest reconnect window") + " · " + String(value / 60) + lanText(" 分钟", " min"))
        }
        grace.selectItem(at: IdlePolicy.graceChoices.firstIndex(of: settings.grace) ?? 1)
        alert.accessoryView = accessory([duration, warn, grace,
            NSTextField(wrappingLabelWithString: lanText("固定码和临时码使用原码解锁。邀请登录需新邀请或重新登录。最长 24 小时。",
                "Unlock with the original code. Invitations require a new login. Maximum 24 hours."))], height: 150)
        alert.addButton(withTitle: lanText("保存", "Save"))
        alert.addButton(withTitle: lanText("取消", "Cancel"))
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            let policy = IdlePolicy(minutes: values[duration.selectedSegment], warn: warn.state == .on,
                                    grace: IdlePolicy.graceChoices[grace.indexOfSelectedItem])
            host.sessionManager?.configure(policy)
            policy.save()
        default: return
        }
        model.refreshLocal()
        model.notifyChange()
    }
}

extension LANSettings {
    private func modeText(_ mode: TemporaryMode) -> String {
        switch mode {
        case .single: return lanText("单次会话", "Single session")
        case .timed: return lanText("指定时间内重复登录", "Reusable until deadline")
        case .rotating: return lanText("每次登录后自动换码", "Rotate after each login")
        }
    }

    private func durationText(_ seconds: Int) -> String {
        String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }

    func editTemporary() {
        guard !saving else { return }
        guard let server = host.lanMenu?.coordinator.server, GatewayViewModel.ready?.options.only == true else {
            if confirmAction(lanText("临时码需要仅 HTTPS", "HTTPS-only required"),
                             lanText("请先选择可信网络并启动仅 HTTPS。", "Select a trusted network and enable HTTPS only.")) {
                host.lanMenu?.configureGateway()
            }
            return
        }
        let manager = server.directSessions
        let alert = NSAlert()
        alert.messageText = lanText("临时授权码", "Temporary passcode")
        alert.informativeText = lanText("单次和自动换码模式只限制首次登录时间，锁定后原浏览器仍可用原码解锁。限时模式到期即断开，同时仅允许一个登录。生成新码会替换待用码，已连接会话继续有效。",
            "Single and rotating codes have a first-login deadline. Unlock in the same browser with the original code. Timed access allows one login at a time and ends at expiry. Replacing a pending code keeps active sessions.")
        let value = NSTextField(labelWithString: "")
        value.font = .monospacedDigitSystemFont(ofSize: 26, weight: .semibold)
        value.isSelectable = true
        let info = NSTextField(labelWithString: "")
        info.textColor = .secondaryLabelColor
        let mode = NSPopUpButton(frame: .zero, pullsDown: false)
        for item in TemporaryMode.allCases { mode.addItem(withTitle: modeText(item)) }
        let duration = NSPopUpButton(frame: .zero, pullsDown: false)
        let times = [10, 30, 60, 120, 480, 1440]
        for t in times {
            duration.addItem(withTitle: t < 60 ? String(t) + lanText(" 分钟", " min") : String(t / 60) + lanText(" 小时", " h"))
        }
        duration.addItem(withTitle: lanText("自定义分钟数", "Custom minutes"))
        mode.selectItem(at: nextMode.rawValue)
        duration.selectItem(at: times.firstIndex(of: nextMinutes) ?? times.count)
        let custom = NSTextField(string: times.contains(nextMinutes) ? "45" : String(nextMinutes))
        custom.placeholderString = "1–1440"
        custom.widthAnchor.constraint(equalToConstant: 70).isActive = true
        let controls = NSStackView(views: [duration, custom, NSTextField(labelWithString: lanText("自定义分钟", "custom min"))])
        controls.orientation = .horizontal
        alert.accessoryView = accessory([value, info, mode, controls], height: 146)
        alert.addButton(withTitle: lanText("关闭", "Close"))
        alert.addButton(withTitle: lanText("生成新码", "Generate"))
        let copy = alert.addButton(withTitle: lanText("复制临时码", "Copy code"))
        let revoke = alert.addButton(withTitle: lanText("撤销此码及其会话", "Revoke code and its session"))
        var displayed: TemporarySummary?
        func refresh() {
            displayed = manager.pendingCode()
            value.stringValue = displayed?.code ?? "—"
            copy.isEnabled = displayed != nil
            revoke.isEnabled = displayed != nil
            custom.isEnabled = duration.indexOfSelectedItem == times.count
            if let item = displayed {
                info.stringValue = modeText(item.mode) + " · " + durationText(item.remaining) +
                    (item.busy ? lanText(" · 使用中", " · In use") : lanText(" · 待登录", " · Ready"))
            } else {
                switch manager.rotation {
                case .generating: info.stringValue = lanText("正在生成下一枚临时码…", "Generating next code…")
                case .failed: info.stringValue = lanText("自动换码失败，请检查 HTTPS 后重新生成。", "Rotation failed. Check HTTPS and generate again.")
                case .idle: info.stringValue = lanText("暂无待用码。已使用的单次码请在会话管理中撤销。", "No pending code. Revoke used codes in Sessions.")
                }
            }
        }
        refresh()
        let timer = Timer(timeInterval: 1, repeats: true) { _ in
            MainActor.assumeIsolated { refresh() }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        let choice = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        timer.invalidate()
        if choice == 1 {
            let minutes = duration.indexOfSelectedItem == times.count ? custom.integerValue : times[duration.indexOfSelectedItem]
            guard (1...1440).contains(minutes) else {
                NSAlert(error: LANHTTPS.Failure(lanText("请输入 1–1440 分钟。", "Enter 1–1440 minutes."))).runModal()
                return
            }
            let selected = TemporaryMode.allCases[mode.indexOfSelectedItem]
            nextMode = selected
            nextMinutes = minutes
            let revision = manager.issueRevision
            saving = true
            Task { @MainActor [self] in
                let ok = await server.issueTemporary(mode: selected, seconds: minutes * 60, revision: revision)
                saving = false
                if ok { editTemporary() }
                else { NSAlert(error: LANHTTPS.Failure(lanText("状态已改变，请核对 HTTPS 后重试。", "State changed. Check HTTPS and try again."))).runModal() }
            }
        } else if let displayed, displayed.id == manager.pendingCode()?.id {
            if choice == 2 {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(displayed.code, forType: .string)
            } else if choice == 3 {
                manager.revokeGrant(displayed.id)
                host.pruneDirect()
            }
        }
    }

    private enum SessionAction {
        case lock(UUID), end(UUID), revoke(UUID), invites, lockAll, endAll
    }

    func manageSessions() {
        guard let manager = host.sessionManager else { return }
        while true {
            let rows = manager.summaries()
            let alert = NSAlert()
            alert.messageText = lanText("直连会话", "Direct sessions") + " · " + String(rows.count)
            alert.informativeText = lanText("设备名仅供参考。邀请登录锁定后需重新登录。撤销临时码会结束对应会话。",
                "Device names are informational. Locked invitations require a new login. Revoking a code ends its session.")
            var selected: SessionAction?
            func button(_ title: String, _ action: SessionAction) -> ModernButton {
                let b = ModernButton(variant: .secondary, compact: true, title: title)
                b.onClick = {
                    selected = action
                    NSApp.stopModal(withCode: .alertSecondButtonReturn)
                }
                return b
            }
            let list = HubTheme.makeStack(orientation: .vertical, alignment: .width, spacing: 10)
            if rows.isEmpty { list.addArrangedSubview(HubTheme.makeLabel(lanText("暂无会话", "No sessions"), size: 13)) }
            for row in rows {
                let kind = row.mode.map { modeText($0) } ?? (row.kind == .invitation ? lanText("邀请", "Invite") : lanText("固定", "Fixed"))
                let state: String
                if row.locked { state = lanText("已锁定", "Locked") }
                else if row.reconnecting { state = lanText("等待重连", "Reconnecting") }
                else if row.streaming { state = lanText("已连接", "Connected") }
                else { state = lanText("已登录，未连接画面", "Signed in, no stream") }
                let name = HubTheme.makeLabel(row.device + " · " + row.peer + " · " + String(row.id.uuidString.prefix(6)), size: 13, weight: .medium)
                name.toolTip = name.stringValue
                name.lineBreakMode = .byTruncatingMiddle
                name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                list.addArrangedSubview(name)
                let pause = row.locked && row.kind == .fixed && !row.transfersSuspended
                let lock = button(pause ? lanText("暂停传输", "Pause transfers") : lanText("锁定", "Lock"), .lock(row.id))
                lock.isEnabled = !row.locked || pause
                lock.toolTip = lanText("管理锁定会暂停本会话的传输。", "An administrative lock pauses transfers for this login.")
                let info = HubTheme.makeLabel(kind + " · " + state, size: 12, color: .secondaryLabelColor)
                info.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                info.toolTip = info.stringValue
                let actions = HubTheme.makeStack([info, HubTheme.makeSpacer(), lock, button(lanText("结束", "End"), .end(row.id))],
                                                 orientation: .horizontal, alignment: .centerY, spacing: 6)
                if let grant = row.grantID {
                    actions.addArrangedSubview(button(lanText("撤销码", "Revoke"), .revoke(grant)))
                }
                list.addArrangedSubview(actions)
                list.addArrangedSubview(HubTheme.makeDivider())
            }
            let scroll = NSScrollView()
            scroll.translatesAutoresizingMaskIntoConstraints = false
            scroll.drawsBackground = false
            scroll.hasVerticalScroller = true
            scroll.autohidesScrollers = true
            let document = ThemedView(flipped: true)
            scroll.documentView = document
            document.addSubview(list)
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true
            list.pinEdges(to: document, horizontal: 6, vertical: 6)
            let height = CGFloat(rows.isEmpty ? 40 : min(rows.count, 3) * 92)
            scroll.heightAnchor.constraint(equalToConstant: height).isActive = true
            let global = HubTheme.makeStack([button(lanText("撤销待用邀请", "Revoke invites"), .invites),
                HubTheme.makeSpacer(), button(lanText("锁定全部", "Lock all"), .lockAll), button(lanText("结束全部", "End all"), .endAll)],
                orientation: .horizontal, alignment: .centerY, spacing: 8)
            let container = NSView(frame: NSRect(x: 0, y: 0, width: 436, height: height + 40))
            let stack = HubTheme.makeStack([scroll, global], orientation: .vertical, alignment: .width, spacing: 12)
            container.addSubview(stack)
            stack.pinEdges(to: container)
            alert.accessoryView = container
            alert.addButton(withTitle: lanText("关闭", "Close"))
            alert.addButton(withTitle: lanText("刷新", "Refresh"))
            guard alert.runModal() == .alertSecondButtonReturn else { return }
            guard let selected else { continue }
            switch selected {
            case .lock(let id): manager.manage(id, end: false)
            case .end(let id):
                if confirmAction(lanText("结束此会话？", "End this session?"), lanText("将断开此登录，单次码失效。", "Disconnect this login and expire its single-use access.")) {
                    manager.manage(id, end: true)
                }
            case .revoke(let grant):
                if confirmAction(lanText("撤销临时码？", "Revoke temporary code?"), lanText("同时结束对应会话。", "This also ends the associated session.")) {
                    // A timed grant outlives the login shown when the list opened.
                    manager.revokeGrant(grant)
                }
            case .invites:
                if confirmAction(lanText("撤销全部待用邀请？", "Revoke all unused invitations?"), lanText("已登录会话不受影响。", "Existing logins are unaffected.")) {
                    manager.revokeInvites()
                }
            case .lockAll:
                if confirmAction(lanText("锁定全部直连会话？", "Lock all direct sessions?"),
                    lanText("暂停传输，撤销待用码和未使用的邀请。", "Pause transfers and revoke pending codes and unused invitations.")) { host.lockDirect() }
            case .endAll:
                if confirmAction(lanText("结束全部直连会话？", "End all direct sessions?"),
                    lanText("固定码保留，所有临时码和未使用的邀请失效。", "Keeps the fixed code and revokes temporary codes and invitations.")) { host.endAllDirect() }
            }
            host.pruneDirect()
            model.refreshLocal()
            model.notifyChange()
        }
    }
}
