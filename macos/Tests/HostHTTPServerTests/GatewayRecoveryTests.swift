import Foundation
import Security
import XCTest
@testable import TailRemote

final class GatewayRecoveryTests: XCTestCase {
    func testOneTimeKeychainApprovalSurvivesFailedCandidate() async throws {
        let old = UUID()
        let bytes = Data(repeating: 9, count: 32)
        let authorized = GatewayCertificateManager { id, _, interactive in
            guard id == old, interactive else { throw LANHTTPS.Failure("keychain-locked") }
            return GatewayVault(directory: FileManager.default.temporaryDirectory, key: bytes)
        }
        _ = try await authorized.unlock(old, interactive: true)
        let candidate = GatewayCertificateManager { _, _, _ in throw LANHTTPS.Failure("keychain-denied") }
        do {
            _ = try await candidate.unlock(UUID(), createKey: true, interactive: true)
            XCTFail("Denied candidate was accepted")
        } catch { XCTAssertEqual(error.localizedDescription, "keychain-denied") }
        let resumed = try await authorized.unlock(old)
        XCTAssertEqual(resumed.key, bytes)
        let report = await authorized.verify(old)
        XCTAssertEqual(report.error, "invalid-pin", "verification should reuse the authorized key")
        await authorized.lock()
        let afterLock = await authorized.verify(old)
        XCTAssertEqual(afterLock.error, "keychain-locked")
    }

    func testFaultClassification() {
        for cause in GatewayFault.persistent {
            XCTAssertTrue(GatewayFault.blocksRetry("TailRemoteGateway · " + cause))
            XCTAssertEqual(GatewayFault.code(cause), cause)
        }
        XCTAssertFalse(GatewayFault.blocksRetry("TailRemoteGateway · bind"))
        XCTAssertEqual(GatewayFault.code("sensitive /path"), "gateway-error")
        XCTAssertEqual(GatewayFault.advice("missing-root"), "verify-backup")
        XCTAssertEqual(GatewayVault.keyError(errSecUserCanceled), "keychain-denied")
        XCTAssertEqual(GatewayVault.keyError(errSecItemNotFound), "keychain-missing")
        XCTAssertEqual(GatewayVault.keyError(errSecInteractionNotAllowed), "keychain-locked")
        for command in ["doctor", "https", "permissions"] {
            XCTAssertTrue(TailRemoteCLI.shouldHandle(["tailremote", command]))
        }
    }

    @MainActor func testBuildHistoryPreservesV21Configuration() async throws {
        let suite = UUID().uuidString
        let store = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { store.removePersistentDomain(forName: suite) }
        let options = GatewayOptions(port: 7445, only: true, networks: ["lan"], identity: UUID())
        let data = try JSONEncoder().encode(options)
        store.set(data, forKey: GatewayOptions.key)
        for build in ["240.3.21", "240.3.22", "240.3.22"] { MacHealth.recordBuild(build, defaults: store) }
        XCTAssertEqual(store.data(forKey: GatewayOptions.key), data)
        XCTAssertEqual(store.string(forKey: "host.previousBuild"), "240.3.21")
    }

    @MainActor func testDiagnosticsLocalOnly() async throws {
        let host = HostController()
        host.directConfig = DirectNetworkConfig(enabled: true, port: 7444, token: "ABC123")
        for path in ["/api/doctor", "/api/permissions", "/api/https/status", "/api/https/verify", "/api/https/restart"] {
            for (local, direct) in [(true, false), (false, false), (false, true), (true, true)] {
                let reply = await host.handle(HostRequest(method: path.hasSuffix("/restart") ? "POST" : "GET",
                    path: path, body: Data(), local: local, direct: direct, directToken: nil,
                    clientIP: "127.0.0.1", hostHeader: "127.0.0.1:17581"))
                if !local || direct {
                    XCTAssertEqual(reply.status, 403)
                } else if path.hasSuffix("/restart") {
                    XCTAssertEqual(reply.status, 409)
                } else {
                    XCTAssertEqual(reply.status, 200)
                    let fields = try JSONDecoder().decode([String: String].self, from: reply.body)
                    XCTAssertFalse(fields.values.contains("ABC123"))
                    XCTAssertTrue(Set(fields.keys).isDisjoint(with: ["token", "identity", "url", "key", "directory"]))
                }
            }
        }
    }
}
