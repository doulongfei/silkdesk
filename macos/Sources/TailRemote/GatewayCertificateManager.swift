import Foundation
import Security
import CryptoKit

struct GatewayVault: Sendable {
    let directory: URL
    let key: Data
    var pin: Data? = nil

    static func pinKey(_ id: UUID) -> String { "gatewayRoot." + id.uuidString }

    static func load(_ id: UUID) throws -> Self {
        let url = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                              appropriateFor: nil, create: true)
            .appendingPathComponent("TailRemote/Gateway/" + id.uuidString, isDirectory: true)
        let pin = UserDefaults.standard.data(forKey: pinKey(id))
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.reddawn.tailremote.gateway",
            kSecAttrAccount as String: id.uuidString
        ]
        var item: CFTypeRef?
        var lookup = query
        lookup[kSecReturnData as String] = true
        let result = SecItemCopyMatching(lookup as CFDictionary, &item)
        if result == errSecSuccess, let data = item as? Data, data.count == 32 {
            return Self(directory: url, key: data, pin: pin)
        }
        guard result == errSecItemNotFound, pin == nil, !FileManager.default.fileExists(atPath: url.path) else {
            throw LANHTTPS.Failure("Unlock the login keychain or restore the gateway key (\(result)).")
        }
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        var create = query
        create[kSecValueData as String] = key
        create[kSecAttrLabel as String] = "TailRemote LAN (\(id.uuidString.prefix(8)))"
        let status = SecItemAdd(create as CFDictionary, nil)
        guard status == errSecSuccess else { throw LANHTTPS.Failure("Gateway keychain error (\(status)).") }
        return Self(directory: url, key: key)
    }
}


actor GatewayCertificateManager {
    private var cached: (UUID, GatewayVault)?

    func unlock(_ id: UUID) throws -> GatewayVault {
        if let (key, vault) = cached, key == id { return vault }
        let vault = try GatewayVault.load(id)
        cached = (id, vault)
        return vault
    }

    func pin(_ root: Data, id: UUID) throws {
        let fingerprint = Data(SHA256.hash(data: root))
        guard var entry = cached, entry.0 == id,
              entry.1.pin == nil || entry.1.pin == fingerprint else {
            throw LANHTTPS.Failure("Root identity changed")
        }
        if entry.1.pin == nil {
            UserDefaults.standard.set(fingerprint, forKey: GatewayVault.pinKey(id))
            entry.1.pin = fingerprint
            cached = entry
        }
    }

    func lock() { cached = nil }
}
