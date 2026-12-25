import Foundation
import CTailRTC

struct VPNMediaPorts: Codable, Equatable, Sendable {
    let first: UInt16
    let last: UInt16
    static let standard = Self(first: 45000, last: 45100)
    var valid: Bool { first >= 1024 && last >= first && Int(last) - Int(first) < 1024 }
    var text: String { "\(first)-\(last)" }

    static func parse(_ raw: String) -> Self? {
        let pair = raw.split(separator: "-", omittingEmptySubsequences: false)
        guard pair.count == 2, let first = UInt16(pair[0].trimmingCharacters(in: .whitespaces)),
              let last = UInt16(pair[1].trimmingCharacters(in: .whitespaces)) else { return nil }
        let ports = Self(first: first, last: last)
        return ports.valid ? ports : nil
    }
}

struct VPNMediaRoute: Equatable, Sendable {
    let local: UInt32
    let peer: UInt32
    let index: UInt32
    let ports: VPNMediaPorts

    func apply(to config: inout tailrtc_config_t) {
        config.bind_ipv4 = local
        config.peer_ipv4 = peer
        config.interface_index = index
        config.port_first = ports.first
        config.port_last = ports.last
    }

    static func resolve(_ access: DirectAccess?, peer: String?, hosts: [String],
                        options: GatewayOptions? = GatewayOptions.saved,
                        discover: () -> [GatewayAddress] = GatewayAddress.discover) throws -> Self? {
        guard let access, access.transport == .gateway, access.network.hasPrefix("vpn ") else { return nil }
        guard let options, access.identity == options.identity, hosts == [access.address],
              let row = discover().compactMap({ $0.approved(by: options) }).first(where: {
                  $0.isVPN && $0.ip == access.address && $0.scope == access.network
              }), let peer, row.contains(peer), let client = GatewayAddress.parse(peer),
              let local = GatewayAddress.parse(row.ip) else {
            throw MediaError("VPN route changed. Reconnect. · VPN 网络已变化，请重新连接。")
        }
        return Self(local: local, peer: client, index: row.interfaceIndex, ports: options.mediaPorts)
    }
}
