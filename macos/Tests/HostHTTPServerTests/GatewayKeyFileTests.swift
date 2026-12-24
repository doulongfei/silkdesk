import CryptoKit
import Darwin
import Foundation
import Security
import XCTest
@testable import TailRemote

final class GatewayKeyFileTests: XCTestCase {
    private let id = UUID()
    private let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private var file: GatewayKeyFile { GatewayKeyFile(home: home, id: id) }
    private let original = Data(repeating: 41, count: 32)
    private let cert = Data("mock certificate".utf8)

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: file.marker)
        UserDefaults.standard.removeObject(forKey: GatewayVault.pinKey(id))
        try? FileManager.default.removeItem(at: home)
        super.tearDown()
    }

    private func local(create: Bool = false) throws -> GatewayVault {
        try GatewayVault.load(id, createKey: create, interactive: false, home: home) { _, _ in
            XCTFail("Expected a file-only operation")
            throw LANHTTPS.Failure("keychain-error")
        }
    }

    private func mode(_ url: URL) throws -> Int {
        try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber).intValue
    }

    func testFreshKeyPersistsWithoutKeychainAndCannotBeOverwritten() throws {
        let first = try local(create: true)
        XCTAssertEqual(first.key.count, 32)
        XCTAssertEqual(try mode(file.directory), 0o700)
        XCTAssertEqual(try mode(file.url), 0o600)
        XCTAssertEqual(try file.read(), first.key)
        UserDefaults.standard.set(Data(SHA256.hash(data: cert)), forKey: GatewayVault.pinKey(id))
        XCTAssertEqual(try local().key, first.key)
        try file.install(first.key)
        XCTAssertThrowsError(try file.install(original))
        XCTAssertEqual(try file.read(), first.key)
        try FileManager.default.removeItem(at: file.url)
        XCTAssertThrowsError(try local(create: true)) { XCTAssertEqual($0.localizedDescription, "key-file-missing") }
        XCTAssertNil(try file.read())
    }

    func testCachedKeyDoesNotHideFileDamageDuringDiagnostics() async throws {
        let base = home
        let manager = GatewayCertificateManager { identity, create, interactive in
            try GatewayVault.load(identity, createKey: create, interactive: interactive, home: base) { _, _ in
                XCTFail("Unexpected keychain access")
                throw LANHTTPS.Failure("keychain-error")
            }
        }
        let first = try await manager.unlock(id, createKey: true)
        try await manager.pin(cert, id: id, backup: "ready")
        var changed = first.key
        changed[0] ^= 1
        try changed.write(to: file.url)
        let mismatch = await manager.verify(id)
        XCTAssertEqual(mismatch.error, "key-file-invalid")
        try first.key.write(to: file.url)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.url.path)
        let exposed = await manager.verify(id)
        XCTAssertEqual(exposed.error, "key-file-permissions")
        try FileManager.default.removeItem(at: file.url)
        let missing = await manager.verify(id)
        XCTAssertEqual(missing.error, "key-file-missing")
        XCTAssertEqual(GatewayFault.advice(missing.error), "restore-key-file")
        XCTAssertEqual(GatewayFault.advice(exposed.error), "check-key-file")
    }

    func testInvalidAndOverexposedFilesNeverFallBackOrRegenerate() throws {
        let fm = FileManager.default
        try file.install(original)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.url.path)
        XCTAssertThrowsError(try local(create: true)) { XCTAssertEqual($0.localizedDescription, "key-file-permissions") }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.url.path)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.directory.path)
        XCTAssertThrowsError(try local()) { XCTAssertEqual($0.localizedDescription, "key-file-permissions") }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.directory.path)
        try Data([1, 2]).write(to: file.url)
        XCTAssertThrowsError(try local(create: true)) { XCTAssertEqual($0.localizedDescription, "key-file-invalid") }
        XCTAssertEqual(try Data(contentsOf: file.url), Data([1, 2]))
    }

    func testRejectsSymlinksAndHardLinks() throws {
        let fm = FileManager.default
        try file.install(original)
        let other = home.appendingPathComponent("other")
        try fm.moveItem(at: file.url, to: other)
        try fm.createSymbolicLink(at: file.url, withDestinationURL: other)
        XCTAssertThrowsError(try local(create: true))
        try fm.removeItem(at: file.url)
        try fm.linkItem(at: other, to: file.url)
        XCTAssertThrowsError(try file.read())
        try fm.removeItem(at: file.directory)
        try fm.createSymbolicLink(at: file.directory, withDestinationURL: home)
        XCTAssertThrowsError(try file.install(original))
        XCTAssertEqual(try Data(contentsOf: other), original)
        XCTAssertFalse(fm.fileExists(atPath: home.appendingPathComponent(file.url.lastPathComponent).path))
    }

    func testExistingGatewayOrSnapshotPreventsReinitialization() throws {
        let dir = home.appendingPathComponent("Gateway/" + id.uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        XCTAssertThrowsError(try local(create: true)) { XCTAssertEqual($0.localizedDescription, "missing-root") }
        try FileManager.default.removeItem(at: dir)
        try Data([1]).write(to: URL(fileURLWithPath: dir.path + ".recovery"))
        XCTAssertThrowsError(try local(create: true)) { XCTAssertEqual($0.localizedDescription, "invalid-pin") }
        XCTAssertNil(try file.read())
    }

    func testMigrationRequiresOriginalCAAndReadyBackup() async throws {
        let pin = Data(SHA256.hash(data: cert))
        UserDefaults.standard.set(pin, forKey: GatewayVault.pinKey(id))
        let base = home, key = original
        let manager = GatewayCertificateManager { identity, create, interactive in
            try GatewayVault.load(identity, createKey: create, interactive: interactive, home: base) { _, allowed in
                guard allowed else { throw LANHTTPS.Failure("keychain-locked") }
                return key
            }
        }
        do {
            _ = try await manager.unlock(id)
            XCTFail("Locked legacy key was accepted")
        } catch { XCTAssertEqual(error.localizedDescription, "keychain-locked") }
        XCTAssertNil(try file.read())
        _ = try await manager.unlock(id, interactive: true)
        XCTAssertNil(try file.read())
        do {
            try await manager.pin(Data([0]), id: id, backup: "ready")
            XCTFail("Mismatched root accepted")
        } catch { XCTAssertEqual(error.localizedDescription, "Root identity changed") }
        do {
            try await manager.pin(cert, id: id, backup: "write-failed")
            XCTFail("Invalid backup accepted")
        } catch { XCTAssertEqual(error.localizedDescription, "backup-unreadable") }
        XCTAssertNil(try file.read())
        try await manager.pin(cert, id: id, backup: "ready")
        await manager.lock()
        let reopened = try local()
        XCTAssertFalse(reopened.pendingMigration)
        XCTAssertEqual(reopened.key, key)
        XCTAssertEqual(reopened.pin, pin)
    }

    // A synthetic, unique legacy record only on disposable macOS CI hosts.
    func testLegacyKeychainItemSurvivesMigrationOnHostedMac() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RUNNER_ENVIRONMENT"] == "github-hosted")
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "org.eu.doufei.silkdesk.gateway",
            kSecAttrAccount as String: id.uuidString
        ]
        var item = query
        item[kSecValueData as String] = original
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
            return XCTFail("Cannot seed synthetic gateway identity")
        }
        defer { XCTAssertEqual(SecItemDelete(query as CFDictionary), errSecSuccess) }
        UserDefaults.standard.set(Data(SHA256.hash(data: cert)), forKey: GatewayVault.pinKey(id))
        let base = home
        let manager = GatewayCertificateManager { identity, create, interactive in
            try GatewayVault.load(identity, createKey: create, interactive: interactive, home: base)
        }
        let previous = try await manager.unlock(id)
        XCTAssertEqual(previous.key, original)
        try await manager.pin(cert, id: id, backup: "ready")
        await manager.lock()
        XCTAssertEqual(try local().key, original)
        XCTAssertEqual(try GatewayVault.readLegacyKey(id, interactive: false), original)
    }

    func testReadOnlyDiagnosticDoesNotRequestLegacyAccess() async {
        // Random identity, no real keychain item or gateway files.
        UserDefaults.standard.set(Data(SHA256.hash(data: cert)), forKey: GatewayVault.pinKey(id))
        let report = await GatewayCertificateManager().verify(id)
        XCTAssertEqual(report.error, "keychain-pending")
        XCTAssertEqual(GatewayFault.advice(report.error), "unlock-keychain")
        XCTAssertFalse(UserDefaults.standard.bool(forKey: file.marker))
    }

    func testRefusedOrInvalidLegacyKeyDoesNotCreateAFile() throws {
        UserDefaults.standard.set(Data(SHA256.hash(data: cert)), forKey: GatewayVault.pinKey(id))
        XCTAssertThrowsError(try GatewayVault.load(id, createKey: true, interactive: true, home: home) { _, _ in
            throw LANHTTPS.Failure("keychain-denied")
        }) { XCTAssertEqual($0.localizedDescription, "keychain-denied") }
        XCTAssertThrowsError(try GatewayVault.load(id, createKey: true, interactive: true, home: home) { _, _ in
            Data([1])
        }) { XCTAssertEqual($0.localizedDescription, "keychain-invalid") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.path))
    }
}
