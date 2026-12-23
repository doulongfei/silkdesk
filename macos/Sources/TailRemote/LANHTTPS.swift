import Foundation
import Network
import Security
import CryptoKit

/// Persist only public certificates and the intended origin. macOS imports
/// the PKCS#12 private key into the user's login keychain.
struct LANHTTPS: Codable, Equatable, Sendable {
    static let settingsKey = "directHTTPS.v1"
    let host: String
    let port: UInt16
    let certificates: [Data]
    var authority: String { "\(host):\(port)" }
    var url: String { "https://" + authority }
    var fingerprint: String {
        SHA256.hash(data: certificates[0]).map { String(format: "%02X", $0) }.joined()
    }

    static func validHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.utf8.count <= 253 else { return false }
        if let address = IPv4Address(host) { return address.debugDescription == host }
        return host.contains(".") && host.utf8.contains(where: { (97...122).contains($0) })
            && host.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { part in
                !part.isEmpty && part.utf8.count <= 63 && part.first != "-" && part.last != "-"
                    && part.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
            }
    }

    static var saved: LANHTTPS? {
        guard let data = UserDefaults.standard.data(forKey: settingsKey),
              let value = try? JSONDecoder().decode(Self.self, from: data),
              validHost(value.host), DirectNetworkConfig.isValidPort(value.port),
              !value.certificates.isEmpty else { return nil }
        return value
    }

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }

    static func load(_ data: Data, password: String, host: String, port: UInt16) throws -> (LANHTTPS, LANIdentity) {
        guard validHost(host), DirectNetworkConfig.isValidPort(port) else { throw Failure("Invalid HTTPS host or port.") }
        var result: CFArray?
        let status = SecPKCS12Import(data as CFData, [kSecImportExportPassphrase as String: password] as CFDictionary, &result)
        guard status == errSecSuccess, let items = result as? [[String: Any]],
              items.count == 1, let value = items.first?[kSecImportItemIdentity as String] else {
            throw Failure("Cannot import the PKCS#12 identity (\(status)). Check its password and certificate chain.")
        }
        let identity = value as! SecIdentity
        var leaf: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &leaf) == errSecSuccess, let leaf else {
            throw Failure("Missing HTTPS certificate.")
        }
        let der = SecCertificateCopyData(leaf) as Data
        let chain = items[0][kSecImportItemCertChain as String] as? [SecCertificate] ?? []
        let extra = chain.map { SecCertificateCopyData($0) as Data }.filter { $0 != der }
        let settings = LANHTTPS(host: host, port: port, certificates: [der] + extra)
        return (settings, try LANIdentity(identity, chain: extra))
    }

    func restore() throws -> LANIdentity {
        guard let der = certificates.first, let cert = SecCertificateCreateWithData(nil, der as CFData) else {
            throw Failure("Invalid saved HTTPS certificate.")
        }
        var identity: SecIdentity?
        guard SecIdentityCreateWithCertificate(nil, cert, &identity) == errSecSuccess, let identity else {
            throw Failure("HTTPS identity unavailable. Unlock the login keychain or import the identity again.")
        }
        return try LANIdentity(identity, chain: Array(certificates.dropFirst()))
    }

    // A single non-CA server leaf for one LAN address. No trust settings
    // are changed. Only the public .cer can be exported from the UI.
    static func generate(host: String, port: UInt16) throws -> (LANHTTPS, LANIdentity) {
        guard validHost(host), DirectNetworkConfig.isValidPort(port) else { throw Failure("Invalid HTTPS host or port.") }
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: dir) }
        let san = IPv4Address(host) == nil ? "DNS" : "IP"
        let config = """
        [req]
        prompt = no
        distinguished_name = dn
        x509_extensions = server
        [dn]
        CN = TailRemote LAN
        [server]
        subjectAltName = \(san):\(host)
        basicConstraints = critical,CA:FALSE
        keyUsage = critical,digitalSignature,keyEncipherment
        extendedKeyUsage = serverAuth
        """
        try Data(config.utf8).write(to: dir.appendingPathComponent("request.cnf"))
        let password = UUID().uuidString + UUID().uuidString
        func openssl(_ arguments: [String]) throws {
            let process = Process()
            process.currentDirectoryURL = dir
            process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
            process.arguments = arguments
            let input = Pipe()
            process.standardInput = input
            process.standardError = FileHandle.nullDevice
            try process.run()
            input.fileHandleForWriting.write(Data("\(password)\n\(password)\n".utf8))
            input.fileHandleForWriting.closeFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw Failure("Certificate generation failed. Import a PKCS#12 file instead.") }
        }
        try openssl(["req", "-x509", "-newkey", "rsa:2048", "-sha256", "-days", "180",
                     "-config", "request.cnf", "-passout", "stdin", "-keyout", "key.pem", "-out", "cert.pem"])
        try openssl(["pkcs12", "-export", "-inkey", "key.pem", "-in", "cert.pem", "-name", "TailRemote LAN \(host)",
                     "-passin", "stdin", "-passout", "stdin", "-out", "server.p12"])
        return try load(Data(contentsOf: dir.appendingPathComponent("server.p12")), password: password, host: host, port: port)
    }
}

/// Immutable native identity passed to one Network.framework listener.
final class LANIdentity: @unchecked Sendable {
    let value: sec_identity_t
    init(_ identity: SecIdentity, chain: [Data]) throws {
        let certificates = chain.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
        guard certificates.count == chain.count, let result = certificates.isEmpty
            ? sec_identity_create(identity)
            : sec_identity_create_with_certificates(identity, certificates as CFArray)
        else { throw LANHTTPS.Failure("Cannot configure TLS identity.") }
        value = result
    }
    func parameters() -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_local_identity(options, value)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_add_tls_application_protocol(options, "http/1.1")
        return NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
    }
}
