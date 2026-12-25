import Darwin
import Foundation

/// Anonymous utuns may have no SystemConfiguration service. Their last-change
/// time is a traffic statistic, so it must never participate in authorization.
struct GatewayTunnelIdentity {
    private var tokens: [String: String] = [:]

    // XNU assigns a creation generation to distinguish reused interface names
    // and indices. The counter is local to a boot. No private SDK is required.
    static let boot: String? = {
        var bytes = [CChar](repeating: 0, count: 64)
        var count = bytes.count
        guard sysctlbyname("kern.bootsessionuuid", &bytes, &count, nil, 0) == 0,
              count > 1, count <= bytes.count, bytes[count - 1] == 0 else { return nil }
        return UUID(uuidString: String(cString: bytes))?.uuidString
    }()

    static func generation(_ name: String) -> UInt64? {
        // SIOCGIFGENERATIONID = _IOWR('i', 217, struct ifreq). Optional,
        // read-only XNU ioctl. Use only the known Darwin ifreq layout.
        guard MemoryLayout<ifreq>.size == 32, IFNAMSIZ == 16,
              !name.isEmpty, name.utf8.count < Int(IFNAMSIZ) else { return nil }
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var request = ifreq()
        return withUnsafeMutableBytes(of: &request) { raw -> UInt64? in
            raw.copyBytes(from: name.utf8CString.map { UInt8(bitPattern: $0) })
            guard ioctl(fd, UInt(0xc02069d9), raw.baseAddress!) == 0 else { return nil }
            let value = raw.loadUnaligned(fromByteOffset: Int(IFNAMSIZ), as: UInt64.self)
            return value == 0 ? nil : value
        }
    }

    // On older kernels keep a random identifier only across consecutive live
    // observations. A failed scan, service change or disappearance drops it.
    mutating func observe(name: String, index: UInt32, ip: String, mask: UInt32,
                          previous: Self, boot: String?, generation: UInt64?) -> String {
        if let boot, let generation, generation != 0 {
            return "instance:\(boot):\(generation)"
        }
        let key = "\(name) \(index) \(ip) \(mask)"
        let token = tokens[key] ?? previous.tokens[key] ?? UUID().uuidString
        tokens[key] = token
        return token
    }
}
