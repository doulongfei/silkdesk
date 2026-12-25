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
    private var vpn = [(String, NSButton, NSTextField)]()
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
        let tunnels = Set(current.filter(\.isVPN).map(\.network) + saved.keys)
        heading(lanText("VPN 组网 · 仅 HTTPS", "VPN tunnels · HTTPS only"))
        if tunnels.isEmpty {
            note(lanText("未发现 VPN IPv4。请先连接 NetBird 等组网客户端，再重新打开此面板。",
                         "Connect a VPN such as NetBird, then reopen this panel to see its IPv4 address."))
        } else {
            note(lanText("按被控 Mac 的组网 IP 选择隧道。在下方填写允许访问的控制端 VPN IPv4，多个地址用逗号分隔。也可填写 /16 至 /32 的私有或共享网段。",
                         "Select the Mac’s VPN IP. Enter the controllers’ VPN IPv4 addresses below, separated by commas. Private or shared network prefixes /16 to /32 are also accepted."))
        }
        for key in tunnels.sorted() {
            let parts = key.split(separator: " ")
            guard parts.count == 4 else { continue }
            let label = "\(parts[1])  ·  \(parts[2])"
            let online = current.contains { $0.network == key }
            let changed = online && saved[key] == nil && saved.keys.contains { $0.hasPrefix("vpn " + String(parts[1]) + " ") }
            let suffix = changed ? lanText(" · 请重新核对", " · Review identity") : ""
            let button = toggle(label + suffix, enabled: saved[key] != nil, online: online)
            let field = NSTextField(string: (saved[key] ?? []).map {
                $0.hasSuffix("/32") ? String($0.dropLast(3)) : $0
            }.joined(separator: ", "))
            field.placeholderString = lanText("控制端 VPN IP，例如 100.85.2.7", "Controller VPN IP, e.g. 100.85.2.7")
            field.setAccessibilityLabel(lanText("允许的控制端地址", "Allowed controllers") + " · " + label)
            field.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            field.isEnabled = online
            field.widthAnchor.constraint(equalToConstant: width - 10).isActive = true
            stack.addArrangedSubview(field)
            vpn.append((key, button, field))
        }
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

    private func toggle(_ title: String, enabled: Bool, online: Bool) -> NSButton {
        let label = title + (online ? "" : lanText(" · 离线", " · Offline"))
        let button = NSButton(checkboxWithTitle: label, target: nil, action: nil)
        button.state = enabled ? .on : .off
        button.widthAnchor.constraint(lessThanOrEqualToConstant: width - 10).isActive = true
        button.cell?.lineBreakMode = .byTruncatingMiddle
        button.toolTip = label
        stack.addArrangedSubview(button)
        return button
    }

    func view() -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let doc = Document()
        stack.translatesAutoresizingMaskIntoConstraints = false
        doc.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.widthAnchor.constraint(equalToConstant: width),
            stack.leadingAnchor.constraint(equalTo: doc.leadingAnchor, constant: 2),
            stack.topAnchor.constraint(equalTo: doc.topAnchor, constant: 6)
        ])
        let height = ceil(stack.fittingSize.height) + 14
        doc.frame = NSRect(x: 0, y: 0, width: width + 4, height: height)
        scroll.frame = NSRect(x: 0, y: 0, width: width + 24, height: min(height, 344))
        scroll.documentView = doc
        return scroll
    }

    func selection() throws -> GatewayOptions {
        guard let number = UInt16(port.stringValue), DirectNetworkConfig.isValidPort(number) else {
            throw LANHTTPS.Failure(lanText("请填写有效的 HTTPS 端口。", "Enter a valid HTTPS port."))
        }
        let selected = lan.compactMap { $0.1.state == .on ? $0.0 : nil }
        var rules = [String: [String]]()
        for (key, button, field) in vpn where button.state == .on {
            let ip = String(key.split(separator: " ")[2].prefix { $0 != "/" })
            guard let sources = VPNPolicy.sources(field.stringValue, local: ip) else {
                throw LANHTTPS.Failure(button.title + "\n" + lanText(
                    "请填入 1 至 16 个控制端 VPN IPv4 或网段（例如 100.85.2.7 或 100.85.0.0/16）。请勿填写被控 Mac 自己的地址。",
                    "Enter 1–16 controller VPN IPs or networks (e.g. 100.85.2.7 or 100.85.0.0/16). Do not enter this Mac’s IP."))
            }
            rules[key] = sources
        }
        let settings = GatewayOptions(port: number, only: exclusive.state == .on, networks: selected,
                                      identity: previous?.identity ?? GatewayOptions.currentIdentity,
                                      vpn: rules.isEmpty ? nil : rules)
        let rows = GatewayAddress.discover().compactMap { $0.approved(by: settings) }
        for (key, sources) in rules where previous?.vpn?[key] != sources && !rows.contains(where: { $0.network == key }) {
            throw LANHTTPS.Failure(lanText("VPN 已变化，请重新打开管理网络并核对地址。",
                                         "VPN changed. Reopen Networks and verify the address."))
        }
        guard !rows.isEmpty || previous != nil else {
            throw LANHTTPS.Failure(lanText("请先选择一个在线网络。", "Select at least one online network."))
        }
        guard rows.count <= 128 else { throw LANHTTPS.Failure(lanText("最多支持 128 个地址。", "Select up to 128 addresses.")) }
        return settings
    }
}
