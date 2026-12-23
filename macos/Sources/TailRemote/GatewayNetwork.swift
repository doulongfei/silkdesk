import Darwin
import Foundation
import SystemConfiguration

struct GatewayOptions: Codable, Equatable, Sendable {
    static let key = "directGateway.v1"
    var port: UInt16
    var only: Bool
    var networks: [String]
    var identity: UUID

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
    var cidr: String { "\(ip)/\(prefix)" }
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
        guard let a = Self.parse(ip), let b = Self.parse(peer), (1...32).contains(prefix) else { return false }
        return (a ^ b) >> (32 - prefix) == 0
    }

    static func discover() -> [Self] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let start = head else { return [] }
        defer { freeifaddrs(start) }
        var routers = [String: String]()
        if let store = SCDynamicStoreCreate(nil, "TailRemote" as CFString, nil, nil),
           let keys = SCDynamicStoreCopyKeyList(store, "State:/Network/Service/.*/IPv4" as CFString) as? [String] {
            for key in keys.sorted() {
                guard let values = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
                      let iface = values["InterfaceName"] as? String, let router = values["Router"] as? String else { continue }
                routers[iface] = router
            }
        }
        var addresses = [Self]()
        var cursor: UnsafeMutablePointer<ifaddrs>? = start
        while let row = cursor?.pointee {
            cursor = row.ifa_next
            let flags = Int32(row.ifa_flags)
            guard flags & (IFF_UP | IFF_RUNNING) == (IFF_UP | IFF_RUNNING),
                  flags & (IFF_LOOPBACK | IFF_POINTOPOINT) == 0,
                  let raw = row.ifa_addr, raw.pointee.sa_family == UInt8(AF_INET),
                  let mask = row.ifa_netmask else { continue }
            let name = String(cString: row.ifa_name)
            func value(_ p: UnsafeMutablePointer<sockaddr>) -> UInt32 {
                p.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            }
            if let entry = candidate(name: name, ip: dotted(value(raw)), mask: value(mask), router: routers[name] ?? "-"),
               !addresses.contains(where: { $0.ip == entry.ip }) { addresses.append(entry) }
        }
        return resolveAliases(addresses).sorted { $0.ip < $1.ip }
    }

    static func resolveAliases(_ addresses: [Self]) -> [Self] {
        addresses.compactMap { row in
            guard row.prefix == 32 else { return row }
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
        let rows = GatewayAddress.discover().filter { options.networks.contains($0.network) }
        let label = (SCDynamicStoreCopyLocalHostName(nil) as String?)?.lowercased() ?? ""
        let name = label + ".local"
        return Self(options: options, addresses: rows, hostname: !label.contains(".") && LANHTTPS.validHost(name) ? name : "")
    }

    var advertisedURL: String? {
        if !hostname.isEmpty { return "https://\(hostname):\(options.port)" }
        return addresses.count == 1 ? urls.first : nil
    }

    var urls: [String] {
        (addresses.map(\.ip) + (hostname.isEmpty ? [] : [hostname])).map { "https://\($0):\(options.port)" }
    }

    func accepts(host: String, address: String, peer: String) -> Bool {
        guard addresses.contains(where: { $0.ip == address && $0.contains(peer) }) else { return false }
        return host == "\(address):\(options.port)" || (!hostname.isEmpty && host == "\(hostname):\(options.port)")
    }
}

enum GatewayNetworkPolicy {
    // Revert an unavailable port, never revert an explicit access restriction.
    static func rollback(from old: GatewayOptions?, to target: GatewayOptions?) -> GatewayOptions? {
        guard let target else { return old }
        guard var previous = old else { return target }
        previous.only = previous.only || target.only
        previous.networks = previous.networks.filter { target.networks.contains($0) }
        if previous.identity != target.identity { previous.identity = target.identity }
        return previous
    }
}
