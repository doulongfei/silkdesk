import Foundation
import XCTest
@testable import TailRemote

final class TemporaryLoginTests: XCTestCase {
    private final class Clock: @unchecked Sendable {
        var now = ContinuousClock.now
        func step(_ seconds: Int) { now = now.advanced(by: .seconds(seconds)) }
    }
    private let identity = UUID()
    private let peer = "192.168.5.2"
    private var access: DirectAccess {
        DirectAccess(transport: .gateway, address: "192.168.5.1", network: "lan", identity: identity, authID: nil)
    }
    private func issue(_ manager: DirectSessionManager, _ mode: TemporaryMode, seconds: Int = 600,
                       code: String = "00112233") {
        XCTAssertTrue(manager.issue(code, mode: mode, seconds: seconds, identity: identity, revision: manager.issueRevision))
    }

    func testSingleUseSurvivesIdleButRequiresOriginalCookieAndScope() throws {
        let clock = Clock()
        let m = DirectSessionManager(clock: { clock.now })
        m.configure(IdlePolicy(minutes: 5, warn: true))
        issue(m, .single, seconds: 60)
        let key = try XCTUnwrap(m.admitTemporary("00112233", access: access, peer: peer, device: "Chrome")?.cookie)
        let selection = try XCTUnwrap(m.summaries().first?.id)
        let old = try XCTUnwrap(m.authenticated(key, access: access, peer: peer)?.authID)
        XCTAssertNil(m.pendingCode())
        XCTAssertNil(m.admitTemporary("00112233", access: access, peer: "other", device: "X"))
        for _ in 0..<5 {
            clock.step(60)
            XCTAssertNotNil(m.state(key, access: access, peer: peer, heartbeat: true))
        }
        XCTAssertNil(m.lease(old))
        XCTAssertFalse(m.activity(old))
        XCTAssertNil(m.authenticated(key, access: access, peer: peer))
        XCTAssertNil(m.unlock(key, access: access, peer: "other", candidate: "00112233", fixedVerified: false))
        XCTAssertNil(m.unlock("wrong", access: access, peer: peer, candidate: "00112233", fixedVerified: false))
        XCTAssertNil(m.unlock(key, access: access, peer: peer, candidate: "incorrect", fixedVerified: true))
        let new = try XCTUnwrap(m.unlock(key, access: access, peer: peer, candidate: "00112233", fixedVerified: false))
        XCTAssertNotEqual(new, key)
        XCTAssertNil(m.state(key, access: access, peer: peer))
        let id = try XCTUnwrap(m.authenticated(new, access: access, peer: peer)?.authID)
        XCTAssertNotEqual(id, old)
        XCTAssertFalse(m.activity(old))
        m.manage(selection, end: false)
        XCTAssertNil(m.lease(id))
        m.manage(selection, end: true)
        XCTAssertTrue(m.summaries().isEmpty)
        XCTAssertNil(m.admitTemporary("00112233", access: access, peer: peer, device: "Chrome"))
    }

    func testTimedOnlyOneLoginAndHardExpiry() throws {
        let clock = Clock()
        let m = DirectSessionManager(clock: { clock.now })
        issue(m, .timed, seconds: 90)
        let first = try XCTUnwrap(m.admitTemporary("00112233", access: access, peer: peer, device: "Chrome"))
        XCTAssertNil(m.admitTemporary("00112233", access: access, peer: "other", device: "X"))
        clock.step(40)
        m.revoke(try XCTUnwrap(m.state(first.cookie, access: access, peer: peer)?.id))
        let key = try XCTUnwrap(m.admitTemporary("00112233", access: access, peer: peer, device: "Chrome")?.cookie)
        let id = try XCTUnwrap(m.state(key, access: access, peer: peer)?.id)
        XCTAssertTrue(m.activity(id))
        XCTAssertEqual(m.lease(id)?.seconds, 50)
        clock.step(50)
        XCTAssertFalse(m.activity(id))
        XCTAssertNil(m.state(key, access: access, peer: peer))
        XCTAssertNil(m.pendingCode())
    }

    func testDisconnectDeadlineFixedIsolationAndRotation() throws {
        let clock = Clock()
        let m = DirectSessionManager(clock: { clock.now })
        let fixed = try XCTUnwrap(m.create(access: access, peer: peer))
        issue(m, .rotating)
        let rotated = try XCTUnwrap(m.admitTemporary("00112233", access: access, peer: peer, device: "Chrome"))
        XCTAssertEqual(rotated.rotate, 600)
        let revision = m.issueRevision
        issue(m, .single, code: "88228822")
        XCTAssertFalse(m.issue("55555555", mode: .rotating, seconds: 120, identity: identity, revision: revision))
        clock.step(119)
        XCTAssertNotNil(m.state(rotated.cookie, access: access, peer: peer, heartbeat: true))
        clock.step(120)
        XCTAssertNil(m.state(rotated.cookie, access: access, peer: peer, heartbeat: true))
        XCTAssertNotNil(m.authenticated(fixed, access: access, peer: peer))
        let next = try XCTUnwrap(m.admitTemporary("88228822", access: access, peer: peer, device: "X"))
        m.fixedChanged()
        XCTAssertNil(m.authenticated(fixed, access: access, peer: peer))
        XCTAssertNotNil(m.authenticated(next.cookie, access: access, peer: peer))
        m.revokeGrant(try XCTUnwrap(m.summaries().first?.grantID))
        XCTAssertTrue(m.summaries().isEmpty)
    }

    func testInvitationLockAndFixedHardLimit() throws {
        let clock = Clock()
        let m = DirectSessionManager(clock: { clock.now })
        m.configure(IdlePolicy(minutes: 0, warn: false))
        let fixed = try XCTUnwrap(m.create(access: access, peer: peer))
        let invite = try XCTUnwrap(m.create(access: access, peer: peer, invitation: true))
        issue(m, .timed)
        m.lockAll()
        XCTAssertNil(m.pendingCode())
        XCTAssertTrue(m.validIDs().isEmpty)
        XCTAssertNil(m.unlock(invite, access: access, peer: peer, candidate: "abc", fixedVerified: true))
        clock.step(86399)
        let new = try XCTUnwrap(m.unlock(fixed, access: access, peer: peer, candidate: "abc", fixedVerified: true))
        clock.step(1)
        XCTAssertNil(m.state(new, access: access, peer: peer))
    }

    func testDisabledFixedConfigAndNetworkRevocation() throws {
        let token = "tr-argon2id-v1:example"
        let config = DirectNetworkConfig(enabled: true, port: 7444, token: DirectNetworkConfig.disabledPrefix + token)
        let decoded = try XCTUnwrap(DirectNetworkConfig(dictionary: config.dictionary))
        XCTAssertEqual(decoded, config)
        XCTAssertTrue(decoded.fixedDisabled)
        XCTAssertEqual(decoded.fixedVerifier, token)
        XCTAssertEqual(config.dictionary["token"] as? String, "")
        let m = DirectSessionManager()
        issue(m, .timed)
        XCTAssertNotNil(m.admitTemporary("00112233", access: access, peer: peer, device: "X"))
        let row = GatewayAddress(name: "en0", ip: access.address, prefix: 24, network: "lan")
        let opts = GatewayOptions(port: 7445, only: false, networks: ["lan"], identity: identity)
        m.reconcile(GatewayPlan(options: opts, addresses: [row], hostname: ""))
        XCTAssertNil(m.pendingCode())
        XCTAssertTrue(m.summaries().isEmpty)
    }

    func testConcurrentSingleRedemption() {
        let m = DirectSessionManager()
        let scope = access
        issue(m, .single)
        DispatchQueue.concurrentPerform(iterations: 16) { n in
            _ = m.admitTemporary("00112233", access: scope, peer: String(n), device: "X")
        }
        XCTAssertEqual(m.summaries().count, 1)
        XCTAssertEqual(TemporaryCodeManager.generate().count, 8)
    }
}
