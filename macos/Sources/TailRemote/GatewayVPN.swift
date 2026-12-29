import CryptoKit
import Foundation

/// The interface identifies a local socket. It does not define a trust boundary
/// for routed peers. Tunnel masks may even be /32 on point-to-point networks.
struct GatewayTunnel: Encodable, Equatable, Sendable {
    let name: String
    let index: UInt32
    let sources: [String]
    let delegated: Bool
    let binding: String
}

enum VPNPolicy {
    static func tunnelName(_ name: String) -> Bool {
        guard name.utf8.count <= 15 else { return false }
        return ["utun", "tun", "tap", "wg", "zt"].contains { prefix in
            name.hasPrefix(prefix) && name.count > prefix.count &&
                name.utf8.dropFirst(prefix.count).allSatisfy { (48...57).contains($0) }
        }
    }

    static func privateOrShared(_ value: UInt32) -> Bool {
        switch value {
        case 0x0a000000...0x0affffff, 0xac100000...0xac1fffff, 0xc0a80000...0xc0a8ffff,
             0x64400000...0x647fffff: return true
        default: return false
        }
    }

    // A single host is the default. Do not silently broaden misaligned input.
    static func parse(_ input: String) -> (base: UInt32, bits: Int)? {
        let pair = input.split(separator: "/", omittingEmptySubsequences: false)
        guard (1...2).contains(pair.count), let ip = GatewayAddress.parse(String(pair[0])),
              GatewayAddress.dotted(ip) == String(pair[0]), privateOrShared(ip) else { return nil }
        if pair.count == 1 { return (ip, 32) }
        guard let bits = Int(pair[1]), (16...32).contains(bits), String(bits) == String(pair[1]),
              ip == (ip & (UInt32.max << (32 - bits))) else { return nil }
        return (ip, bits)
    }

    static func sources(_ text: String, local: String) -> [String]? {
        let parts = text.split { $0 == "," || $0 == "，" || $0 == ";" || $0.isWhitespace }
        guard (1...16).contains(parts.count) else { return nil }
        var result = Set<String>()
        for entry in parts {
            guard let rule = parse(String(entry)) else { return nil }
            let host = GatewayAddress.dotted(rule.base)
            guard rule.bits != 32 || host != local else { return nil }
            result.insert("\(host)/\(rule.bits)")
        }
        return result.sorted()
    }

    static func permits(_ peer: String, local: String, sources: [String]) -> Bool {
        guard peer != local, let address = GatewayAddress.parse(peer), privateOrShared(address) else { return false }
        return sources.contains {
            guard let rule = parse($0) else { return false }
            return (address ^ rule.base) >> (32 - rule.bits) == 0
        }
    }

    static func serviceID(_ key: String) -> String? {
        let parts = key.split(separator: "/")
        guard parts.count == 5, parts[0] == "State:", parts[1] == "Network",
              parts[2] == "Service", parts[4] == "IPv4" else { return nil }
        return UUID(uuidString: String(parts[3]))?.uuidString
    }

    static func candidate(name: String, index: UInt32, ip: String, mask: UInt32, services: [String],
                          link: String? = nil) -> GatewayAddress? {
        guard tunnelName(name), index > 0, let value = GatewayAddress.parse(ip),
              privateOrShared(value), GatewayAddress.dotted(value) == ip,
              mask != 0, (~mask & (~mask &+ 1)) == 0 else { return nil }
        let bits = mask.nonzeroBitCount
        // Pin the configured service when macOS publishes one. CLI-created
        // utuns often have no SC service. Never infer a vendor from utunN.
        let anchor: String
        if services.isEmpty {
            guard let link, !link.isEmpty else { return nil }
            anchor = "link:\(index):\(link)"
        } else {
            anchor = "service:" + services.sorted().joined(separator: "\n")
        }
        let signature = SHA256.hash(data: Data(anchor.utf8))
            .prefix(16).map { String(format: "%02x", $0) }.joined()
        return GatewayAddress(name: name, ip: ip, prefix: bits,
                              network: "vpn \(name) \(ip)/\(bits) \(signature)", interfaceIndex: index)
    }
}

/// Group only for display and explicit replacement. Authorization, session
/// scope and media bindings always use the complete identity key.
struct GatewayVPNEndpoint: Equatable {
    let name: String
    let address: String
    let history: Set<String>
    let live: GatewayAddress?

    let needsReview: Bool

    static func endpoint(_ key: String) -> String {
        key.split(separator: " ").prefix(3).joined(separator: " ")
    }

    static func rows(saved: GatewayOptions?, current: [GatewayAddress]) -> [Self] {
        let approved = saved?.tunnelKeys ?? []
        let tunnels = current.filter(\.isVPN)
        let keys = approved.union(tunnels.map(\.network))
        let groups = Dictionary(grouping: keys, by: endpoint)
        return groups.keys.sorted().compactMap { endpoint in
            let parts = endpoint.split(separator: " ")
            guard parts.count == 3, parts[0] == "vpn", let identities = groups[endpoint] else { return nil }
            let matches = tunnels.filter { identities.contains($0.network) }
            let live = matches.count == 1 ? matches.first : nil
            let history = approved.intersection(identities)
            let pending = !history.isEmpty && live != nil && saved.flatMap { live?.approved(by: $0) } == nil
            return Self(name: String(parts[1]), address: String(parts[2]), history: history,
                        live: live, needsReview: pending)
        }
    }

    // A matched identity owns its own policy. When replacing a different
    // identity, never union conflicting lists or default a list to delegation.
    func restrictions(in saved: [String: [String]]) -> [String]? {
        if let live, history.contains(live.network) { return saved[live.network] }
        let lists = Set(history.compactMap { saved[$0] })
        return lists.count > 1 ? [] : lists.first
    }
}

extension GatewayOptions {
    // Recheck new or edited grants and the surviving identity of a cleanup.
    // Unchanged offline groups and revocations never require a live tunnel.
    func requiredLiveTunnels(replacing old: Self?) -> Set<String> {
        let prior = old?.tunnelKeys ?? []
        let removed = Set(prior.subtracting(tunnelKeys).map(GatewayVPNEndpoint.endpoint))
        return tunnelKeys.filter { key in
            !prior.contains(key) || removed.contains(GatewayVPNEndpoint.endpoint(key))
                || vpn?[key] != old?.vpn?[key]
                || (delegatedVPN?.contains(key) == true) != (old?.delegatedVPN?.contains(key) == true)
        }
    }

    // A new link must be selected explicitly. If a previous identity at this
    // endpoint had a list, require confirmation before delegating to the VPN.
    func needsDelegationConfirmation(previous: Self?) -> Bool {
        guard let previous, let restricted = previous.vpn else { return false }
        return (delegatedVPN ?? []).contains { key in
            guard vpn?[key] == nil, previous.delegatedVPN?.contains(key) != true || restricted[key] != nil else { return false }
            let endpoint = GatewayVPNEndpoint.endpoint(key)
            return restricted.keys.contains { GatewayVPNEndpoint.endpoint($0) == endpoint }
        }
    }
}

extension GatewayAddress {
    var isVPN: Bool { interfaceIndex != 0 }
    var binding: String {
        SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    var scope: String {
        guard isVPN else { return network }
        let policy = delegated ? "vpn" : "list:" + sources.joined(separator: ",")
        return "\(network) #\(interfaceIndex) \(policy)"
    }

    func approved(by options: GatewayOptions) -> Self? {
        guard isVPN else { return options.networks.contains(network) ? self : nil }
        guard options.mediaPorts.valid else { return nil }
        if options.delegatedVPN?.contains(network) == true {
            guard options.vpn?[network] == nil else { return nil }
            var row = self
            row.delegated = true
            row.sources = []
            return row
        }
        guard let saved = options.vpn?[network],
              let rules = VPNPolicy.sources(saved.joined(separator: ","), local: ip), rules == saved else { return nil }
        var row = self
        row.delegated = false
        row.sources = rules
        return row
    }
}

extension GatewayPlan {
    // The authenticated helper attests which listener accepted this TLS
    // connection. Never reuse a keep-alive from a previous tunnel policy.
    func matchesBinding(address: String, binding: String?) -> Bool {
        guard let row = addresses.first(where: { $0.ip == address }) else { return false }
        return row.isVPN ? binding == row.binding : binding == nil
    }

    var tunnels: [String: GatewayTunnel] {
        var result = [String: GatewayTunnel]()
        for row in addresses where row.isVPN {
            result[row.ip] = GatewayTunnel(name: row.name, index: row.interfaceIndex, sources: row.sources,
                                           delegated: row.delegated, binding: row.binding)
        }
        return result
    }
}
