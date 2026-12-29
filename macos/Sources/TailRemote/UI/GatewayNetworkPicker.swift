import AppKit

/// Separate the Mac's listening IP from the addresses of the allowed clients.
/// Keep offline selections visible so access can also be revoked while away.
@MainActor
final class GatewayNetworkPicker {
    private final class Document: NSView {
        override var isFlipped: Bool { true }
    }
    private let stack = NSStackView()
    private let port = NSTextField()
    private let exclusive = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private var lan = [(String, NSButton)]()
    @MainActor private struct Choice {
        let endpoint: GatewayVPNEndpoint
        let enabled: NSButton
        let mode: NSPopUpButton
        let sources: NSTextField
        let review: NSButton?
        var editable: Bool { endpoint.live != nil && (review == nil || review?.state == .on) }
    }
    private var vpn = [Choice]()
    private let media = NSTextField()
    private let document = Document()
    private let scroll = NSScrollView()
    private let previous: GatewayOptions?
    private let width: CGFloat = 448

    init(previous: GatewayOptions?, current: [GatewayAddress]) {
        self.previous = previous
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 9
        let header = NSStackView()
        header.orientation = .horizontal
        header.spacing = 10
        port.stringValue = String(previous?.port ?? LANHTTPS.saved?.port ?? 7445)
        port.widthAnchor.constraint(equalToConstant: 80).isActive = true
        exclusive.title = lanText("仅 HTTPS，关闭 HTTP 入口", "HTTPS only · disable HTTP")
        exclusive.state = (previous?.only ?? true) ? .on : .off
        if previous == nil && GatewayViewModel.usingGateway { exclusive.isEnabled = false }
        header.addArrangedSubview(NSTextField(labelWithString: lanText("HTTPS 端口", "HTTPS port")))
        header.addArrangedSubview(port)
        header.addArrangedSubview(exclusive)
        stack.addArrangedSubview(header)

        let names = LANNames.names()
        let keys = Set(current.filter { !$0.isVPN }.map(\.network) + (previous?.networks ?? []))
        if !keys.isEmpty { heading(lanText("局域网", "Local networks")) }
        for key in keys.sorted() {
            let matching = current.filter { $0.network == key }
            let name = key.split(separator: " ").first.map(String.init) ?? "LAN"
            let label = (names[name].map { $0 + " · " } ?? "") + key
            let button = toggle(label, enabled: previous?.networks.contains(key) == true, online: !matching.isEmpty)
            button.toolTip = matching.map(\.cidr).joined(separator: ", ")
            lan.append((key, button))
        }

        let saved = previous?.vpn ?? [:]
        let approved = previous?.tunnelKeys ?? []
        let tunnels = GatewayVPNEndpoint.rows(saved: previous, current: current)
        media.stringValue = (previous?.mediaPorts ?? .standard).text
        heading(lanText("VPN 组网 · 仅 HTTPS", "VPN tunnels · HTTPS only"))
        if tunnels.isEmpty {
            note(lanText("未发现 VPN IPv4。请先连接 NetBird 等组网客户端，再重新打开此面板。",
                         "Connect a VPN such as NetBird, then reopen this panel to see its IPv4 address."))
        } else {
            note(lanText("勾选被控 Mac 的 VPN 地址。使用 VPN 策略时，组网允许访问的设备均可打开登录页，控制仍需授权。请先核对组网权限。",
                         "Select this Mac’s VPN IP. With VPN policy, any peer allowed by the VPN can reach the login page. Check your VPN permissions. Control still requires authentication."))
            let title = lanText("VPN 媒体 UDP 端口", "VPN media UDP ports")
            media.setAccessibilityLabel(title)
            media.widthAnchor.constraint(equalToConstant: 136).isActive = true
            let portRow = NSStackView(views: [NSTextField(labelWithString: title), media])
            portRow.orientation = .horizontal
            stack.addArrangedSubview(portRow)
        }
        if tunnels.contains(where: { $0.needsReview }) {
            note(lanText("待确认的隧道不会开放。核对 VPN 和访问限制后点「重新确认」并应用，替换旧授权。取消勾选可撤销。",
                         "Pending tunnels stay closed. Check the VPN and access policy, then click Reconfirm and Apply to replace old approvals. Uncheck to revoke."))
        }
        for endpoint in tunnels {
            let label = "\(endpoint.name)  ·  \(endpoint.address)"
            let online = endpoint.live != nil
            let changedIP = online && endpoint.history.isEmpty && approved.contains { $0.hasPrefix("vpn \(endpoint.name) ") }
            let title = label + (changedIP ? lanText(" · 核对新地址", " · Check new address") : "")
            let button = toggle(title, enabled: !endpoint.history.isEmpty, online: online, attach: !endpoint.needsReview)
            var review: NSButton?
            if endpoint.needsReview {
                let confirm = NSButton(title: lanText("重新确认", "Reconfirm"), target: self, action: #selector(updateChoices))
                confirm.identifier = NSUserInterfaceItemIdentifier("vpn.review")
                confirm.setButtonType(.toggle)
                confirm.alternateTitle = lanText("已确认", "Confirmed")
                confirm.setAccessibilityLabel(confirm.title + " · " + label)
                let row = NSStackView(views: [button, confirm])
                row.orientation = .horizontal
                row.widthAnchor.constraint(lessThanOrEqualToConstant: width - 10).isActive = true
                stack.addArrangedSubview(row)
                review = confirm
            }
            if online && !endpoint.needsReview && endpoint.history.count > 1 {
                note(lanText("应用时只保留此地址当前身份的授权。", "Apply keeps only the current identity for this address."))
            }
            let restrictions = endpoint.restrictions(in: saved)
            let mode = NSPopUpButton(frame: .zero, pullsDown: false)
            mode.addItems(withTitles: [lanText("使用 VPN 自身的访问策略", "Use VPN access policy"),
                                        lanText("仅允许指定控制端 IP 或网段", "Restrict to controller IPs or subnets")])
            mode.setAccessibilityLabel(lanText("访问控制", "Access control") + " · " + label)
            mode.selectItem(at: restrictions == nil ? 0 : 1)
            mode.target = self
            mode.action = #selector(updateChoices)
            button.target = self
            button.action = #selector(updateChoices)
            stack.addArrangedSubview(mode)
            let field = NSTextField(string: (restrictions ?? []).map {
                $0.hasSuffix("/32") ? String($0.dropLast(3)) : $0
            }.joined(separator: ", "))
            field.placeholderString = lanText("控制端 VPN IP，例如 100.85.2.7", "Controller VPN IP, e.g. 100.85.2.7")
            field.setAccessibilityLabel(lanText("允许的控制端地址", "Allowed controllers") + " · " + label)
            field.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            field.widthAnchor.constraint(equalToConstant: width - 10).isActive = true
            stack.addArrangedSubview(field)
            if online && restrictions == [] {
                note(lanText("旧限制不一致或无效，请重新填写允许的控制端地址。", "Old limits conflict or are invalid. Enter allowed controller addresses again."))
            }
            vpn.append(Choice(endpoint: endpoint, enabled: button, mode: mode, sources: field, review: review))
        }
    }

    @objc private func updateChoices() {
        for row in vpn {
            let enabled = row.enabled.state == .on
            if let review = row.review {
                review.isEnabled = enabled
                if !enabled { review.state = .off }
                let label = row.endpoint.name + " · " + row.endpoint.address
                row.enabled.title = label + (row.editable ? "" : " · " + row.endpoint.statusText)
                row.enabled.toolTip = row.enabled.title
            }
            row.mode.isEnabled = enabled && row.editable
            row.sources.isEnabled = enabled && row.editable
            row.sources.isHidden = row.mode.indexOfSelectedItem != 1
        }
        stack.layoutSubtreeIfNeeded()
        let height = ceil(stack.fittingSize.height) + 14
        document.setFrameSize(NSSize(width: width + 4, height: height))
    }

    private func heading(_ text: String) {
        let divider = NSBox()
        divider.boxType = .separator
        divider.widthAnchor.constraint(equalToConstant: width - 10).isActive = true
        stack.addArrangedSubview(divider)
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        stack.addArrangedSubview(label)
    }

    private func note(_ text: String) {
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        label.preferredMaxLayoutWidth = width - 10
        label.widthAnchor.constraint(equalToConstant: width - 10).isActive = true
        stack.addArrangedSubview(label)
    }

    private func toggle(_ title: String, enabled: Bool, online: Bool, attach: Bool = true) -> NSButton {
        let label = title + (online ? "" : lanText(" · 离线", " · Offline"))
        let button = NSButton(checkboxWithTitle: label, target: nil, action: nil)
        button.state = enabled ? .on : .off
        button.widthAnchor.constraint(lessThanOrEqualToConstant: width - 10).isActive = true
        button.cell?.lineBreakMode = .byTruncatingMiddle
        button.toolTip = label
        if attach { stack.addArrangedSubview(button) }
        return button
    }

    func view() -> NSScrollView {
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let doc = document
        stack.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.widthAnchor.constraint(equalToConstant: width),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 2),
            stack.topAnchor.constraint(equalTo: doc.topAnchor, constant: 6)
        ])
        updateChoices()
        scroll.frame = NSRect(x: 0, y: 0, width: width + 24, height: vpn.isEmpty ? min(doc.frame.height, 344) : 344)
        scroll.documentView = doc
        return scroll
    }

    func selection(discover: () -> [GatewayAddress] = GatewayAddress.discover) throws -> GatewayOptions {
        guard let number = UInt16(port.stringValue), DirectNetworkConfig.isValidPort(number) else {
            throw LANHTTPS.Failure(lanText("请填写有效的 HTTPS 端口。", "Enter a valid HTTPS port."))
        }
        let selected = lan.compactMap { $0.1.state == .on ? $0.0 : nil }
        var rules = previous?.vpn ?? [:]
        var delegated = Set(previous?.delegatedVPN ?? [])
        guard let ports = VPNMediaPorts.parse(media.stringValue) else {
            throw LANHTTPS.Failure(lanText("UDP 范围示例 45000-45100。端口须在 1024 至 65535 之间，最多 1024 个。",
                                          "Enter a UDP range such as 45000-45100. Use up to 1024 ports within 1024–65535."))
        }
        for choice in vpn {
            let endpoint = choice.endpoint
            let enabled = choice.enabled.state == .on
            // Editing a LAN setting must neither accept a pending tunnel nor
            // erase an offline approval. Revocation removes the whole group.
            if enabled && !choice.editable { continue }
            for old in endpoint.history { rules.removeValue(forKey: old) }
            delegated.subtract(endpoint.history)
            guard enabled, let live = endpoint.live else { continue }
            let (key, button, field) = (live.network, choice.enabled, choice.sources)
            if choice.mode.indexOfSelectedItem == 0 {
                delegated.insert(key)
                continue
            }
            guard let sources = VPNPolicy.sources(field.stringValue, local: live.ip) else {
                throw LANHTTPS.Failure(button.title + "\n" + lanText(
                    "请填入 1 至 16 个控制端 VPN IPv4 或网段（例如 100.85.2.7 或 100.85.0.0/16）。请勿填写被控 Mac 自己的地址。",
                    "Enter 1–16 controller VPN IPs or networks (e.g. 100.85.2.7 or 100.85.0.0/16). Do not enter this Mac’s IP."))
            }
            rules[key] = sources
        }
        let settings = GatewayOptions(port: number, only: exclusive.state == .on, networks: selected,
                                      identity: previous?.identity ?? GatewayOptions.currentIdentity,
                                      vpn: rules.isEmpty ? nil : rules,
                                      delegatedVPN: delegated.isEmpty ? nil : delegated.sorted(),
                                      vpnMedia: ports == .standard ? nil : ports)
        let live = discover()
        let rows = live.compactMap { $0.approved(by: settings) }
        for key in settings.requiredLiveTunnels(replacing: previous) where !rows.contains(where: { $0.network == key }) {
            let name = String(key.split(separator: " ").dropFirst().first ?? "VPN")
            let changed = live.contains { $0.isVPN && $0.name == name }
            let reason = changed
                ? lanText("隧道身份或地址已更改。请取消并重新打开管理网络，核对后重新勾选。",
                          "Tunnel identity or address changed. Cancel and reopen Networks to review and select it again.")
                : lanText("找不到可用的隧道地址。请检查 VPN 连接和地址冲突，然后取消并重新打开管理网络。",
                          "No usable tunnel address. Check VPN connectivity and address conflicts, then cancel and reopen Networks.")
            throw LANHTTPS.Failure(name + " · " + reason)
        }
        guard !rows.isEmpty || previous != nil else {
            throw LANHTTPS.Failure(lanText("请先选择一个在线网络。", "Select at least one online network."))
        }
        guard rows.count <= 128 else { throw LANHTTPS.Failure(lanText("最多支持 128 个地址。", "Select up to 128 addresses.")) }
        return settings
    }
}
