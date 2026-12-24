import XCTest
import PrivacyCore
@testable import TailRemote

final class PrivacyTests: XCTestCase {
    func testEveryDesktopNeedsDistinctReadyWindow() {
        let both: Set<UInt32> = [1, 2]
        XCTAssertTrue(ShieldReport("ready", displays: [2, 1], windows: [10, 11]).covers(both))
        XCTAssertFalse(ShieldReport("ready").covers([]))
        XCTAssertFalse(ShieldReport("ready", displays: [1], windows: [10]).covers(both))
        XCTAssertFalse(ShieldReport("ready", displays: [1, 2], windows: [10, 10]).covers(both))
        XCTAssertFalse(ShieldReport("ready", displays: [1, 2], windows: [10, 0]).covers(both))
        XCTAssertFalse(ShieldReport("ready", displays: [1, 2], windows: [10, 11]).covers([1, 3]))
        XCTAssertFalse(ShieldReport("changing", displays: [1, 2], windows: [10, 11]).covers(both))
    }

    func testMacLockIsDistinctFromShutdownAndRequiresNewCoverage() {
        typealias State = PrivacyScreenManager.State
        XCTAssertEqual(State.protected.observingSystemLock(true), .systemLocked)
        XCTAssertEqual(State.covering.observingSystemLock(true), .systemLocked)
        XCTAssertEqual(State.systemLocked.observingSystemLock(false), .covering)
        for state in [State.locking, .lockFailed, .ending, .off] {
            XCTAssertEqual(state.observingSystemLock(true), state)
            XCTAssertEqual(state.observingSystemLock(false), state)
        }
    }

    func testOwnershipSurvivesRTCOverlapAndDisconnectGrace() {
        var peers = PrivacySession()
        let a = PrivacyOwner.login(UUID()), b = PrivacyOwner.login(UUID())
        let now = ContinuousClock.now
        peers.connect("stream", owner: a)
        peers.connect("tab", owner: a)
        peers.connect("guest", owner: b)
        peers.disconnect("stream", now: now, grace: 60)
        XCTAssertTrue(peers.waiting.isEmpty)
        XCTAssertFalse(peers.soleOwner("guest"))
        peers.disconnect("tab", now: now, grace: 60)
        peers.expire(now: now.advanced(by: .seconds(59))) { _ in .present }
        XCTAssertFalse(peers.soleOwner("guest"))
        peers.connect("resumed", owner: a)
        XCTAssertTrue(peers.waiting.isEmpty)
        peers.disconnect("guest", now: now, grace: 0)
        XCTAssertTrue(peers.soleOwner("resumed"))
        XCTAssertFalse(peers.soleOwner("guest"))
        peers.disconnect("resumed", now: now, grace: 60)
        peers.expire(now: now.advanced(by: .seconds(60))) { _ in .present }
        XCTAssertTrue(peers.empty)
    }

    func testLockedHeartbeatHoldsCoverAndRevocationEndsIt() {
        var peers = PrivacySession()
        let now = ContinuousClock.now
        peers.connect("rtc", owner: .login(UUID()))
        peers.disconnect("rtc", now: now, grace: 60)
        peers.expire(now: now.advanced(by: .seconds(61))) { _ in .idle(until: now.advanced(by: .seconds(100))) }
        XCTAssertFalse(peers.empty)
        peers.expire(now: now.advanced(by: .seconds(62))) { _ in .ended }
        XCTAssertTrue(peers.empty)
    }

    func testFixedUnlockKeepsPrivacyIdentityAndDoesNotAcceptOldID() throws {
        let sessions = DirectSessionManager()
        let access = DirectAccess(transport: .gateway, address: "192.168.5.1", network: "lan", identity: UUID(), authID: nil)
        let peer = "192.168.5.2"
        let key = try XCTUnwrap(sessions.create(access: access, peer: peer))
        let id = try XCTUnwrap(sessions.authenticated(key, access: access, peer: peer)?.authID)
        let owner = try XCTUnwrap(sessions.privacyOwner(id))
        sessions.lockLogin(id)
        XCTAssertNil(sessions.privacyOwner(id))
        let next = try XCTUnwrap(sessions.unlock(key, access: access, peer: peer, candidate: "local", fixedVerified: true))
        let renewed = try XCTUnwrap(sessions.authenticated(next, access: access, peer: peer)?.authID)
        XCTAssertEqual(sessions.privacyOwner(renewed), owner)
        XCTAssertNil(sessions.privacyOwner(id))
    }

    func testEmergencyRevokesParticipatingLoginsAndKeepsUnusedCodes() throws {
        let sessions = DirectSessionManager()
        let identity = UUID()
        let access = DirectAccess(transport: .gateway, address: "192.168.5.1", network: "lan", identity: identity, authID: nil)
        let peer = "192.168.5.2"
        let key = try XCTUnwrap(sessions.create(access: access, peer: peer))
        let other = try XCTUnwrap(sessions.create(access: access, peer: "other"))
        let id = try XCTUnwrap(sessions.authenticated(key, access: access, peer: peer)?.authID)
        let owner = try XCTUnwrap(sessions.privacyOwner(id))
        XCTAssertTrue(sessions.issue("93162122", mode: .single, seconds: 60, identity: identity, revision: sessions.issueRevision))
        sessions.revokePrivacyOwners([owner])
        XCTAssertNil(sessions.authenticated(key, access: access, peer: peer))
        XCTAssertNotNil(sessions.authenticated(other, access: access, peer: "other"))
        XCTAssertNotNil(sessions.pendingCode())
    }

    func testLockedInvitationCannotHoldProtection() throws {
        let sessions = DirectSessionManager()
        let access = DirectAccess(transport: .gateway, address: "192.168.5.1", network: "lan", identity: UUID(), authID: nil)
        let peer = "192.168.5.2"
        let key = try XCTUnwrap(sessions.create(access: access, peer: peer, invitation: true))
        let id = try XCTUnwrap(sessions.authenticated(key, access: access, peer: peer)?.authID)
        guard case let .login(selection)? = sessions.privacyOwner(id) else { return XCTFail() }
        sessions.lockLogin(id)
        guard case .ended = sessions.privacyPresence(selection) else { return XCTFail() }
    }

    func testPreferencesAreOptInAndPreserveUnrelatedDefaults() throws {
        let key = UUID().uuidString
        let db = try XCTUnwrap(UserDefaults(suiteName: key))
        defer { db.removePersistentDomain(forName: key) }
        db.set(300, forKey: "directIdle.grace")
        XCTAssertEqual(PrivacyPreferences.read(db), PrivacyPreferences())
        XCTAssertFalse(PrivacyPreferences.read(db).automatic)
        XCTAssertTrue(PrivacyPreferences.read(db).lockOnEnd)
        let next = PrivacyPreferences(allowed: true, automatic: true, lockOnEnd: false, style: .picture)
        next.save(db)
        XCTAssertEqual(PrivacyPreferences.read(db), next)
        XCTAssertEqual(db.integer(forKey: "directIdle.grace"), 300)
    }

    @MainActor func testMissingStreamCannotIssuePrivacyCommand() async throws {
        let host = HostController()
        for action in ["state", "enable", "disable", "lock", "mute", "disconnect"] {
            let response = await host.handle(HostRequest(method: "POST", path: "/api/sessions/missing/privacy",
                body: try JSONSerialization.data(withJSONObject: ["action": action]), local: false, direct: true, directToken: nil,
                clientIP: "192.168.5.2", hostHeader: "192.168.5.1:7444"))
            XCTAssertEqual(response.status, 403)
        }
    }
}
