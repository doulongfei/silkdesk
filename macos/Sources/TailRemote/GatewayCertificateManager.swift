import Foundation
import Security
import LocalAuthentication
import CryptoKit
import Darwin

struct GatewayVault: Sendable {
    let directory: URL
    let key: Data
    var pin: Data? = nil

    static func pinKey(_ id: UUID) -> String { "gatewayRoot." + id.uuidString }

    static func load(_ id: UUID, createKey: Bool, interactive: Bool) throws -> Self {
        let url = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                              appropriateFor: nil, create: createKey)
            .appendingPathComponent("TailRemote/Gateway/" + id.uuidString, isDirectory: true)
        let pin = UserDefaults.standard.data(forKey: pinKey(id))
        if UserDefaults.standard.object(forKey: pinKey(id)) != nil && pin?.count != 32 {
            throw LANHTTPS.Failure("invalid-pin")
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.reddawn.tailremote.gateway",
            kSecAttrAccount as String: id.uuidString
        ]
        var item: CFTypeRef?
        var lookup = query
        lookup[kSecReturnData as String] = true
        if !interactive {
            let context = LAContext()
            context.interactionNotAllowed = true
            lookup[kSecUseAuthenticationContext as String] = context
        }
        let result = SecItemCopyMatching(lookup as CFDictionary, &item)
        if result == errSecSuccess {
            guard let data = item as? Data, data.count == 32 else { throw LANHTTPS.Failure("keychain-invalid") }
            let pair = url.appendingPathComponent("pki/authorities/local")
            if pin == nil {
                guard FileManager.default.fileExists(atPath: pair.appendingPathComponent("root.crt").path),
                      FileManager.default.fileExists(atPath: pair.appendingPathComponent("root.key").path) else {
                    throw LANHTTPS.Failure("missing-root")
                }
                // An existing snapshot is evidence of a previously pinned CA.
                guard !FileManager.default.fileExists(atPath: url.path + ".recovery") else {
                    throw LANHTTPS.Failure("invalid-pin")
                }
            }
            return Self(directory: url, key: data, pin: pin)
        }
        guard result == errSecItemNotFound, createKey, pin == nil,
              !FileManager.default.fileExists(atPath: url.path),
              !FileManager.default.fileExists(atPath: url.path + ".recovery") else {
            throw LANHTTPS.Failure(Self.keyError(result))
        }
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        var create = query
        create[kSecValueData as String] = key
        create[kSecAttrLabel as String] = "TailRemote LAN (\(id.uuidString.prefix(8)))"
        let status = SecItemAdd(create as CFDictionary, nil)
        guard status == errSecSuccess else { throw LANHTTPS.Failure(Self.keyError(status)) }
        return Self(directory: url, key: key)
    }

    static func keyError(_ status: OSStatus) -> String {
        switch status {
        case errSecInteractionNotAllowed: return "keychain-locked"
        case errSecAuthFailed, errSecUserCanceled: return "keychain-denied"
        case errSecItemNotFound: return "keychain-missing"
        default: return "keychain-error"
        }
    }

    func check(restore: Bool, binary: URL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/TailRemoteGateway")) throws -> VaultReport {
        guard let pin else { throw LANHTTPS.Failure("invalid-pin") }
        let task = Process(), input = Pipe(), output = Pipe()
        task.executableURL = binary
        task.arguments = ["--vault"]
        task.standardInput = input
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        task.environment = ["HOME": NSHomeDirectory(), "GOMEMLIMIT": "96MiB"]
        let request = ["directory": directory.path, "action": restore ? "restore" : "verify",
                       "key": key.base64EncodedString(), "pin": pin.base64EncodedString()]
        let data = try JSONEncoder().encode(request)
        try task.run()
        let timeout = DispatchWorkItem { if task.isRunning { task.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 12, execute: timeout)
        defer { timeout.cancel() }
        let writer = input.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        do {
            try writer.write(contentsOf: data)
            try writer.close()
        } catch {
            try? writer.close()
            if task.isRunning { task.terminate() }
            throw error
        }
        let reply = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw LANHTTPS.Failure("helper-error") }
        return try JSONDecoder().decode(VaultReport.self, from: reply)
    }
}

struct VaultReport: Decodable, Sendable {
    let error: String
    let backup: String
    static func failed(_ error: Error) -> Self {
        Self(error: GatewayFault.code(error.localizedDescription), backup: "unknown")
    }
}

actor GatewayCertificateManager {
    private var cached: (UUID, GatewayVault)?
    typealias Loader = @Sendable (UUID, Bool, Bool) throws -> GatewayVault
    private let load: Loader

    init(load: @escaping Loader = { try GatewayVault.load($0, createKey: $1, interactive: $2) }) {
        self.load = load
    }

    func unlock(_ id: UUID, createKey: Bool = false, interactive: Bool = false) throws -> GatewayVault {
        if let (key, vault) = cached, key == id {
            guard vault.pin == UserDefaults.standard.data(forKey: GatewayVault.pinKey(id)) else {
                throw LANHTTPS.Failure("invalid-pin")
            }
            return vault
        }
        let vault = try load(id, createKey, interactive)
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

    func verify(_ id: UUID, restore: Bool = false, interactive: Bool = false) -> VaultReport {
        do {
            let vault: GatewayVault
            if cached?.0 == id || restore {
                vault = try unlock(id, interactive: interactive)
            } else {
                // A read-only diagnostic must not replace a staged identity.
                vault = try load(id, false, interactive)
            }
            return try vault.check(restore: restore)
        } catch { return .failed(error) }
    }

    func lock() { cached = nil }
}
