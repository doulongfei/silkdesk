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

struct GatewayLaunch: Encodable, Sendable {
    let cidrs: [String]
    let hostname: String
    let port: UInt16
    let backend: UInt16
    let directory: String
    let key: Data
    let secret: String
    let pin: Data?
}

final class GatewayProcess: @unchecked Sendable {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private struct Reply: Decodable { let root: Data?; let error: String? }

    init(binary: URL, launch: GatewayLaunch) throws {
        process.executableURL = binary
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.environment = ["HOME": NSHomeDirectory(), "GOMEMLIMIT": "96MiB"]
        var data = try JSONEncoder().encode(launch)
        data.append(10)
        try process.run()
        do { try input.fileHandleForWriting.write(contentsOf: data) }
        catch { process.terminate(); throw error }
    }

    var running: Bool { process.isRunning }
    func stop() async {
        try? input.fileHandleForWriting.close()
        await Task.detached { [self] in
            for _ in 0..<100 {
                if !process.isRunning { return }
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            if process.isRunning { process.terminate() }
            for _ in 0..<50 {
                if !process.isRunning { return }
                try? await Task.sleep(nanoseconds: 20_000_000)
            }
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }.value
    }

    func ready() async throws -> Data {
        let timeout = DispatchWorkItem { [weak self] in
            if let self, self.process.isRunning { self.process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: timeout)
        defer { timeout.cancel() }
        return try await Task.detached { [self] in
            var data = Data()
            while data.count < 16384 {
                let bytes = output.fileHandleForReading.availableData
                if bytes.isEmpty { break }
                data.append(bytes)
                if data.contains(10) { break }
            }
            let reply = try? JSONDecoder().decode(Reply.self, from: data)
            guard let root = reply?.root, SecCertificateCreateWithData(nil, root as CFData) != nil else {
                throw LANHTTPS.Failure("TailRemoteGateway · " + (reply?.error ?? "startup failed"))
            }
            return root
        }.value
    }
}
