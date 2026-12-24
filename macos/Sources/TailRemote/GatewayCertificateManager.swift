import Foundation
import Security
import LocalAuthentication
import CryptoKit
import Darwin

struct GatewayVault: Sendable {
    let directory: URL
    let key: Data
    var pin: Data? = nil
    var keyFile: GatewayKeyFile? = nil
    var pendingMigration = false

    static func pinKey(_ id: UUID) -> String { "gatewayRoot." + id.uuidString }

    static func load(_ id: UUID, createKey: Bool, interactive: Bool, home: URL? = nil,
                     legacy: (UUID, Bool) throws -> Data = readLegacyKey) throws -> Self {
        let base = try home ?? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                       appropriateFor: nil, create: createKey)
            .appendingPathComponent("SilkDesk", isDirectory: true)
        let url = base.appendingPathComponent("Gateway/" + id.uuidString, isDirectory: true)
        let file = GatewayKeyFile(home: base, id: id)
        let pin = UserDefaults.standard.data(forKey: pinKey(id))
        if UserDefaults.standard.object(forKey: pinKey(id)) != nil && pin?.count != 32 {
            throw LANHTTPS.Failure("invalid-pin")
        }
        let local = try file.read()
        if local == nil && UserDefaults.standard.bool(forKey: file.marker) {
            throw LANHTTPS.Failure("key-file-missing")
        }
        if pin == nil {
            // Absence of a recorded pin must never authorize replacing a previous CA.
            guard try !exists(url.path + ".recovery") else { throw LANHTTPS.Failure("invalid-pin") }
            if createKey, local == nil, try !exists(url.path) {
                let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
                try file.install(key)
                return Self(directory: url, key: key, keyFile: file)
            }
            let pair = url.appendingPathComponent("pki/authorities/local")
            guard try exists(pair.appendingPathComponent("root.crt").path),
                  try exists(pair.appendingPathComponent("root.key").path) else {
                throw LANHTTPS.Failure("missing-root")
            }
        }
        if let local { return Self(directory: url, key: local, pin: pin, keyFile: file) }

        // Pre-file installations only. Do not export a legacy key to disk
        // until the helper has actually authenticated the CA and its backup.
        let key = try legacy(id, interactive)
        guard key.count == 32 else { throw LANHTTPS.Failure("keychain-invalid") }
        return Self(directory: url, key: key, pin: pin, keyFile: file, pendingMigration: true)
    }

    private static func exists(_ path: String) throws -> Bool {
        var info = stat()
        if Darwin.lstat(path, &info) == 0 { return true }
        guard errno == ENOENT else { throw LANHTTPS.Failure("root-io") }
        return false
    }

    // Read-only compatibility with v1.2.0. Keep the original item for rollback.
    static func readLegacyKey(_ id: UUID, interactive: Bool) throws -> Data {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "org.eu.doufei.silkdesk.gateway",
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
        guard result == errSecSuccess else { throw LANHTTPS.Failure(keyError(result)) }
        guard let data = item as? Data else { throw LANHTTPS.Failure("keychain-invalid") }
        return data
    }

    static func keyError(_ status: OSStatus) -> String {
        switch status {
        case errSecInteractionNotAllowed: return "keychain-locked"
        case errSecAuthFailed, errSecUserCanceled: return "keychain-denied"
        case errSecItemNotFound: return "keychain-missing"
        default: return "keychain-error"
        }
    }

    func check(restore: Bool, binary: URL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/SilkDeskGateway")) throws -> VaultReport {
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
    private let load: Loader?

    init(load: Loader? = nil) {
        self.load = load
    }

    func unlock(_ id: UUID, createKey: Bool = false, interactive: Bool = false) throws -> GatewayVault {
        if let (key, vault) = cached, key == id {
            guard vault.pin == UserDefaults.standard.data(forKey: GatewayVault.pinKey(id)) else {
                throw LANHTTPS.Failure("invalid-pin")
            }
            // Never let a cached key conceal deletion, replacement or a change
            // in file permissions during a refresh, repair or diagnostic.
            if !vault.pendingMigration { try vault.keyFile?.validate(vault.key) }
            return vault
        }
        let vault = try load?(id, createKey, interactive)
            ?? GatewayVault.load(id, createKey: createKey, interactive: interactive)
        cached = (id, vault)
        return vault
    }

    func pin(_ root: Data, id: UUID, backup: String?) throws {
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
        if entry.1.pendingMigration, let file = entry.1.keyFile {
            guard backup == "ready" else { throw LANHTTPS.Failure("backup-unreadable") }
            try file.install(entry.1.key)
            entry.1.pendingMigration = false
            cached = entry
        }
    }

    func verify(_ id: UUID, restore: Bool = false, interactive: Bool = false) -> VaultReport {
        do {
            let vault: GatewayVault
            if cached?.0 == id || restore {
                vault = try unlock(id, interactive: interactive)
            } else {
                // Opening Certificates or running doctor after a denial must
                // neither ask for access again nor commit a staged identity.
                vault = try load?(id, false, interactive)
                    ?? GatewayVault.load(id, createKey: false, interactive: false) { _, _ in
                        throw LANHTTPS.Failure("keychain-pending")
                    }
            }
            return try vault.check(restore: restore)
        } catch { return .failed(error) }
    }

    func lock() { cached = nil }
}
