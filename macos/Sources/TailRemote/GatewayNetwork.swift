import Darwin
import Foundation
import SystemConfiguration

struct GatewayOptions: Codable, Equatable, Sendable {
    static let key = "directGateway.v1"
    var port: UInt16
    var only: Bool
    var networks: [String]
    var identity: UUID
    // Missing on v1.5.0. Old LAN selections never authorize tunnels.
    var vpn: [String: [String]]? = nil
    // Explicit opt-in. Missing, empty or invalid old lists never delegate.
    var delegatedVPN: [String]? = nil
    var vpnMedia: VPNMediaPorts? = nil

    var tunnelKeys: Set<String> {
        Set((vpn ?? [:]).keys).union(delegatedVPN ?? [])
    }

    var mediaPorts: VPNMediaPorts { vpnMedia ?? .standard }

    static var saved: Self? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    // A damaged gateway preference must never silently re-enable plaintext.
    static var httpEnabled: Bool {
        UserDefaults.standard.object(forKey: key) == nil || saved?.only == false
    }

    static func save(_ options: Self?) throws {
        let defaults = UserDefaults.standard
        if let options {
            defaults.set(try JSONEncoder().encode(options), forKey: key)
            defaults.set(options.identity.uuidString, forKey: "directGateway.identity")
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    static var currentIdentity: UUID {
        saved?.identity ?? UserDefaults.standard.string(forKey: "directGateway.identity").flatMap(UUID.init(uuidString:)) ?? UUID()
    }
}

struct GatewayAddress: Equatable, Sendable {
    let name: String
    let ip: String
    let prefix: Int
    let network: String
    var interfaceIndex: UInt32 = 0
    var sources: [String] = []
    var delegated = false
    var cidr: String { "\(ip)/\(isVPN ? 32 : prefix)" }
    var linkLocal: Bool { ip.hasPrefix("169.254.") }

    static func parse(_ ip: String) -> UInt32? {
        var value = in_addr()
        guard inet_pton(AF_INET, ip, &value) == 1 else { return nil }
        return UInt32(bigEndian: value.s_addr)
    }

    static func dotted(_ value: UInt32) -> String {
        [24, 16, 8, 0].map { String((value >> $0) & 255) }.joined(separator: ".")
    }

    static func candidate(name: String, ip: String, mask: UInt32, router: String) -> Self? {
        guard name.hasPrefix("en"), name.count > 2, name.dropFirst(2).allSatisfy({ $0.isNumber }),
              let address = parse(ip), mask != 0, (~mask & (~mask &+ 1)) == 0 else { return nil }
        let prefix = mask.nonzeroBitCount
        switch address {
        case 0x0a000000...0x0affffff where prefix >= 8,
             0xac100000...0xac1fffff where prefix >= 12,
             0xc0a80000...0xc0a8ffff where prefix >= 16,
             0xa9fe0000...0xa9feffff where prefix >= 16: break
        default: return nil
        }
        return Self(name: name, ip: ip, prefix: prefix,
                    network: "\(name) \(dotted(address & mask))/\(prefix) \(router)")
    }

    func contains(_ peer: String) -> Bool {
        if isVPN {
            if delegated {
                guard sources.isEmpty, peer != ip, let value = Self.parse(peer), Self.dotted(value) == peer else { return false }
                return VPNPolicy.privateOrShared(value)
            }
            return VPNPolicy.permits(peer, local: ip, sources: sources)
        }
        guard let a = Self.parse(ip), let b = Self.parse(peer), (1...32).contains(prefix) else { return false }
        return (a ^ b) >> (32 - prefix) == 0
    }

    // When neither a service nor a kernel timestamp exists, keep a random
    // identity only while the same address remains continuously visible.
    private final class Discovery: @unchecked Sendable {
        let lock = NSLock()
        var tokens = [String: String]()
    }
    private static let discovery = Discovery()

    static func discover() -> [Self] {
        discovery.lock.lock()
        var tokens = [String: String]()
        defer {
            discovery.tokens = tokens
            discovery.lock.unlock()
        }
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let start = head else { return [] }
        defer { freeifaddrs(start) }
        var routers = [String: String]()
        var services = [String: [String]]()
        if let store = SCDynamicStoreCreate(nil, "SilkDesk" as CFString, nil, nil),
           let keys = SCDynamicStoreCopyKeyList(store, "State:/Network/Service/.*/IPv4" as CFString) as? [String] {
            for key in keys.sorted() {
                guard let values = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
                      let iface = values["InterfaceName"] as? String else { continue }
                if let id = VPNPolicy.serviceID(key) { services[iface, default: []].append(id) }
                if let router = values["Router"] as? String { routers[iface] = router }
            }
        }
        // AF_LINK carries a kernel link timestamp even for many CLI tunnels
        // which publish no persistent SystemConfiguration service.
        var links = [String: String]()
        var link: UnsafeMutablePointer<ifaddrs>? = start
        while let row = link?.pointee {
            link = row.ifa_next
            guard row.ifa_addr?.pointee.sa_family == UInt8(AF_LINK), let data = row.ifa_data else { continue }
            let changed = data.assumingMemoryBound(to: if_data.self).pointee.ifi_lastchange
            if changed.tv_sec > 0 {
                links[String(cString: row.ifa_name)] = "\(changed.tv_sec).\(changed.tv_usec)"
            }
        }
        var addresses = [Self]()
        var owners = [String: Set<String>]()
        var cursor: UnsafeMutablePointer<ifaddrs>? = start
        while let row = cursor?.pointee {
            cursor = row.ifa_next
            let flags = Int32(row.ifa_flags)
            guard flags & (IFF_UP | IFF_RUNNING) == (IFF_UP | IFF_RUNNING),
                  flags & IFF_LOOPBACK == 0,
                  let raw = row.ifa_addr, raw.pointee.sa_family == UInt8(AF_INET),
                  let mask = row.ifa_netmask else { continue }
            let name = String(cString: row.ifa_name)
            func value(_ p: UnsafeMutablePointer<sockaddr>) -> UInt32 {
                p.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            }
            let ip = dotted(value(raw))
            owners[ip, default: []].insert(name)
            if VPNPolicy.tunnelName(name) {
                let index = if_nametoindex(row.ifa_name)
                let tokenKey = "\(name) \(index) \(ip) \(value(mask))"
                let token = links[name] ?? discovery.tokens[tokenKey] ?? UUID().uuidString
                if let row = VPNPolicy.candidate(name: name, index: index, ip: ip, mask: value(mask),
                                                 services: services[name] ?? [], link: token) {
                    if services[name] == nil && links[name] == nil { tokens[tokenKey] = token }
                    addresses.append(row)
                }
            } else if flags & IFF_POINTOPOINT == 0,
                      let entry = candidate(name: name, ip: ip, mask: value(mask), router: routers[name] ?? "-") {
                addresses.append(entry)
            }
        }
        return unambiguous(addresses.filter { owners[$0.ip]?.count == 1 })
    }

    static func unambiguous(_ addresses: [Self]) -> [Self] {
        let unique = Dictionary(grouping: addresses, by: \.ip).values.compactMap { rows -> Self? in
            guard let first = rows.first, rows.allSatisfy({ $0 == first }) else { return nil }
            return first
        }
        return resolveAliases(unique).sorted {
            if $0.isVPN != $1.isVPN { return !$0.isVPN }
            return $0.ip < $1.ip
        }
    }

    static func resolveAliases(_ addresses: [Self]) -> [Self] {
        addresses.compactMap { row in
            guard !row.isVPN, row.prefix == 32 else { return row }
            // A /32 alone has no reachable peer. Only inherit a covering
            // subnet on this exact interface, never a guessed /24.
            guard let parent = addresses.filter({
                $0.name == row.name && $0.prefix < 32 && $0.contains(row.ip)
            }).max(by: { $0.prefix < $1.prefix }) else { return nil }
            return Self(name: row.name, ip: row.ip, prefix: parent.prefix, network: parent.network)
        }
    }
}

struct GatewayPlan: Equatable, Sendable {
    let options: GatewayOptions
    let addresses: [GatewayAddress]
    let hostname: String

    static func current(_ options: GatewayOptions) -> Self {
        let rows = GatewayAddress.discover().compactMap { $0.approved(by: options) }
        let label = (SCDynamicStoreCopyLocalHostName(nil) as String?)?.lowercased() ?? ""
        let name = label + ".local"
        return Self(options: options, addresses: rows, hostname: rows.contains(where: { !$0.isVPN }) &&
                    !label.contains(".") && LANHTTPS.validHost(name) ? name : "")
    }

    func retaining(_ active: [GatewayAddress]) -> Self {
        Self(options: options, addresses: active, hostname: active.contains(where: { !$0.isVPN }) ? hostname : "")
    }

    // Never share a newly added route until its own TLS probe succeeds.
    func stillReady(for next: Self) -> Self? {
        guard options.identity == next.options.identity, options.port == next.options.port else { return nil }
        let shared = addresses.filter { next.addresses.contains($0) }
        guard !shared.isEmpty else { return nil }
        return Self(options: next.options, addresses: shared,
                    hostname: hostname == next.hostname && shared.contains(where: { !$0.isVPN }) ? hostname : "")
    }

    var advertisedURL: String? {
        guard addresses.contains(where: { !$0.isVPN }) else { return nil }
        if !hostname.isEmpty { return "https://\(hostname):\(options.port)" }
        return addresses.count == 1 ? urls.first : nil
    }

    var urls: [String] {
        (addresses.map(\.ip) + (hostname.isEmpty ? [] : [hostname])).map { "https://\($0):\(options.port)" }
    }

    func accepts(host: String, address: String, peer: String) -> Bool {
        guard let row = addresses.first(where: { $0.ip == address && $0.contains(peer) }) else { return false }
        return host == "\(address):\(options.port)" || (!row.isVPN && !hostname.isEmpty && host == "\(hostname):\(options.port)")
    }
}

enum GatewayNetworkPolicy {
    // Revert an unavailable port, never revert an explicit access restriction.
    static func rollback(from old: GatewayOptions?, to target: GatewayOptions?) -> GatewayOptions? {
        guard let target else { return old }
        guard var previous = old else { return target }
        previous.only = previous.only || target.only
        previous.networks = previous.networks.filter { target.networks.contains($0) }
        // A failed change to an allowlist must never restore broader access.
        previous.vpn = previous.vpn?.filter {
            target.vpn?[$0.key] == $0.value && target.delegatedVPN?.contains($0.key) != true
        }
        previous.delegatedVPN = previous.delegatedVPN?.filter {
            target.delegatedVPN?.contains($0) == true && target.vpn?[$0] == nil && old?.vpn?[$0] == nil
        }
        if previous.delegatedVPN?.isEmpty == true { previous.delegatedVPN = nil }
        if previous.vpn?.isEmpty == true { previous.vpn = nil }
        // New CA identities are committed only after a successful TLS probe.
        return previous
    }
}
