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
        m.media(old, stream: UUID(), connected: true)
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

    func testRevokeTimedGrantFromOldRowAlsoEndsReplacementLogin() throws {
        let m = DirectSessionManager()
        issue(m, .timed)
        let first = try XCTUnwrap(m.admitTemporary("00112233", access: access, peer: peer, device: "Chrome"))
        let row = try XCTUnwrap(m.summaries().first)
        m.revoke(try XCTUnwrap(m.state(first.cookie, access: access, peer: peer)?.id))
        let next = try XCTUnwrap(m.admitTemporary("00112233", access: access, peer: peer, device: "Chrome"))
        XCTAssertNotEqual(m.summaries().first?.id, row.id)
        m.revokeGrant(try XCTUnwrap(row.grantID))
        XCTAssertNil(m.state(next.cookie, access: access, peer: peer))
        XCTAssertNil(m.pendingCode())
    }

    func testAdminCanPausePreviouslyLockedFixedLogin() throws {
        let m = DirectSessionManager()
        let key = try XCTUnwrap(m.create(access: access, peer: peer))
        let id = try XCTUnwrap(m.state(key, access: access, peer: peer)?.id)
        m.lockLogin(id)
        let row = try XCTUnwrap(m.summaries().first)
        XCTAssertTrue(row.locked)
        XCTAssertFalse(row.transfersSuspended)
        m.manage(row.id, end: false)
        XCTAssertEqual(m.summaries().first?.transfersSuspended, true)
        XCTAssertEqual(m.transferAccess(owner: row.id)?.suspended, true)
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

    func testLongLockRecoveryIsBoundToLoginAndNeverExtendsExpiry() throws {
        let clock = Clock()
        let m = DirectSessionManager(clock: { clock.now })
        m.configure(IdlePolicy(minutes: 10, warn: true))
        let key = try XCTUnwrap(m.create(access: access, peer: peer))
        let old = try XCTUnwrap(m.state(key, access: access, peer: peer))
        clock.step(600)
        XCTAssertTrue(try XCTUnwrap(m.state(key, access: access, peer: peer, heartbeat: true)).locked)
        clock.step(12 * 3600)
        let attempt = String(repeating: "a", count: 32)
        let next = try XCTUnwrap(m.unlock(key, access: access, peer: peer, candidate: "", fixedVerified: true, attempt: attempt))
        XCTAssertNil(m.state(key, access: access, peer: peer))
        XCTAssertNil(m.state(next, access: access, peer: "other"))
        let active = try XCTUnwrap(m.state(next, access: access, peer: peer))
        XCTAssertNotEqual(active.id, old.id)
        XCTAssertEqual(active.unlockAttempt, attempt)
        m.lockLogin(active.id)
        let relocked = try XCTUnwrap(m.state(next, access: access, peer: peer))
        XCTAssertTrue(relocked.locked)
        XCTAssertNil(relocked.unlockAttempt)
        clock.step(12 * 3600 - 600)
        XCTAssertNil(m.state(next, access: access, peer: peer, heartbeat: true))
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

    func testMediaGapIsNotRenewedByHeartbeatAndTracksOverlappingPeers() throws {
        for grace in IdlePolicy.graceChoices {
            let clock = Clock()
            let m = DirectSessionManager(clock: { clock.now })
            m.configure(IdlePolicy(minutes: 0, warn: false, grace: grace))
            issue(m, .single)
            let login = try XCTUnwrap(m.admitTemporary("00112233", access: access, peer: peer, device: "Chrome"))
            let id = try XCTUnwrap(m.state(login.cookie, access: access, peer: peer)?.id)
            let a = UUID(), b = UUID()
            m.media(id, stream: a, connected: true)
            m.media(id, stream: b, connected: true)
            m.media(id, stream: a, connected: false)
            XCTAssertTrue(try XCTUnwrap(m.lease(id)).streaming)
            XCTAssertEqual(m.lease(id)?.recovery, grace)
            m.media(id, stream: b, connected: false)
            clock.step(grace - 1)
            XCTAssertNotNil(m.state(login.cookie, access: access, peer: peer, heartbeat: true))
            XCTAssertEqual(m.lease(id)?.recovery, 1)
            XCTAssertTrue(try XCTUnwrap(m.summaries().first).reconnecting)
            clock.step(1)
            m.media(id, stream: a, connected: true)
            XCTAssertNil(m.lease(id))
        }
    }

    func testIdleLockCannotResetExistingGapOrExtendPendingNegotiation() throws {
        let clock = Clock()
        let m = DirectSessionManager(clock: { clock.now })
        m.configure(IdlePolicy(minutes: 5, warn: true, grace: 600))
        issue(m, .single)
        let guest = try XCTUnwrap(m.admitTemporary("00112233", access: access, peer: peer, device: "Chrome"))
        clock.step(300)
        XCTAssertTrue(try XCTUnwrap(m.state(guest.cookie, access: access, peer: peer, heartbeat: true)).locked)
        clock.step(300)
        XCTAssertNil(m.state(guest.cookie, access: access, peer: peer, heartbeat: true))
    }

    func testRecoveryAndFixedCodeIndependence() throws {
        let clock = Clock()
        let m = DirectSessionManager(clock: { clock.now })
        let fixed = try XCTUnwrap(m.create(access: access, peer: peer))
        let fixedID = try XCTUnwrap(m.state(fixed, access: access, peer: peer)?.id)
        let guest = try XCTUnwrap(m.create(access: access, peer: peer, invitation: true))
        let id = try XCTUnwrap(m.state(guest, access: access, peer: peer)?.id)
        let stream = UUID()
        m.media(id, stream: stream, connected: true)
        m.media(id, stream: stream, connected: false)
        clock.step(110)
        m.media(id, stream: UUID(), connected: true)
        XCTAssertNotNil(m.state(guest, access: access, peer: peer, heartbeat: true))
        clock.step(30)
        XCTAssertEqual(m.lease(id)?.recovery, 90)
        XCTAssertEqual(m.lease(fixedID)?.recovery, 460)
        XCTAssertEqual(m.lease(fixedID)?.grace, 0)
    }

    func testRotationCannotResurrectRevokedGrant() throws {
        let m = DirectSessionManager()
        issue(m, .rotating)
        let id = try XCTUnwrap(m.pendingCode()?.id)
        let login = try XCTUnwrap(m.admitTemporary("00112233", access: access, peer: peer, device: "Chrome"))
        XCTAssertEqual(m.rotation, .generating)
        m.rotationFailed(login.revision)
        XCTAssertEqual(m.rotation, .failed)
        m.revokeGrant(id)
        XCTAssertFalse(m.issue("66554433", mode: .rotating, seconds: 60, identity: identity, revision: login.revision))
        m.rotationFailed(login.revision)
        XCTAssertEqual(m.rotation, .idle)
        XCTAssertNil(m.pendingCode())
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
