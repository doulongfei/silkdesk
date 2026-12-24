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

final class PrivacyContinuityTests: XCTestCase {
    private final class Clock: @unchecked Sendable {
        var now = ContinuousClock.now
        func advance(_ seconds: Int) { now = now.advanced(by: .seconds(seconds)) }
    }
    private let access = DirectAccess(transport: .gateway, address: "192.168.5.1", network: "lan",
                                      identity: UUID(), authID: nil)
    private let peer = "192.168.5.2"

    func testManualIntentSurvivesLongOutageAndLoginRotation() throws {
        for grace in IdlePolicy.graceChoices {
            let clock = Clock()
            let manager = DirectSessionManager(clock: { clock.now })
            manager.configure(IdlePolicy(minutes: 0, warn: true, grace: grace))
            let cookie = try XCTUnwrap(manager.create(access: access, peer: peer))
            let id = try XCTUnwrap(manager.authenticated(cookie, access: access, peer: peer)?.authID)
            let owner = try XCTUnwrap(manager.privacyOwner(id))
            guard case .login(let selection) = owner else { return XCTFail() }
            let a = UUID(), b = UUID()
            XCTAssertTrue(manager.media(id, stream: a, connected: true))
            XCTAssertTrue(manager.media(id, stream: b, connected: true))
            manager.setPrivacyIntent(.manual, for: [owner])
            XCTAssertEqual(manager.lease(id)?.recovery, grace)
            manager.media(id, stream: a, connected: false)
            clock.advance(grace)
            XCTAssertEqual(manager.lease(id)?.recovery, grace)
            manager.media(id, stream: b, connected: false)
            clock.advance(grace - 1)
            _ = manager.state(cookie, access: access, peer: peer, heartbeat: true)
            XCTAssertEqual(manager.lease(id)?.recovery, 1)
            clock.advance(1)
            XCTAssertNil(manager.lease(id))
            XCTAssertFalse(manager.media(id, stream: a, connected: true))
            guard case .ended = manager.privacyPresence(selection) else { return XCTFail("Gap renewed") }
            let rotated = try XCTUnwrap(manager.unlock(cookie, access: access, peer: peer, candidate: "", fixedVerified: true))
            let newID = try XCTUnwrap(manager.authenticated(rotated, access: access, peer: peer)?.authID)
            XCTAssertNotEqual(id, newID)
            XCTAssertEqual(manager.privacyOwner(newID), owner)
            XCTAssertEqual(manager.privacyIntent(for: owner), .manual)
            XCTAssertTrue(manager.media(newID, stream: a, connected: true))
            manager.setPrivacyIntent(.disabled, for: [owner])
            XCTAssertEqual(manager.lease(newID)?.grace, 0)
            manager.revoke(newID)
            XCTAssertEqual(manager.privacyIntent(for: owner), .disabled)
        }
    }

    func testTenMinuteIdleUsesRealActivityAndRetainsFrozenLockForThirtyMinutes() throws {
        let clock = Clock()
        let manager = DirectSessionManager(clock: { clock.now })
        let cookie = try XCTUnwrap(manager.create(access: access, peer: peer))
        let id = try XCTUnwrap(manager.authenticated(cookie, access: access, peer: peer)?.authID)
        let owner = try XCTUnwrap(manager.privacyOwner(id))
        guard case .login(let selection) = owner else { return XCTFail() }
        let stream = UUID()
        manager.media(id, stream: stream, connected: true)
        manager.setPrivacyIntent(.manual, for: [owner])
        clock.advance(599)
        XCTAssertTrue(manager.activity(id))
        clock.advance(599)
        _ = manager.state(cookie, access: access, peer: peer, heartbeat: true)
        XCTAssertEqual(manager.lease(id)?.seconds, 1)
        clock.advance(1)
        XCTAssertFalse(manager.activity(id))
        XCTAssertNil(manager.lease(id))
        XCTAssertTrue(manager.media(id, stream: stream, connected: false))
        XCTAssertFalse(manager.media(id, stream: stream, connected: true))
        XCTAssertEqual(manager.summaries().first?.streaming, false)
        clock.advance(1799)
        guard case .idle(let end) = manager.privacyPresence(selection) else { return XCTFail() }
        XCTAssertEqual(clock.now.duration(to: end), .seconds(1))
        guard case .ended = manager.privacyPresence(selection, holdWhileLocked: false) else { return XCTFail() }
        clock.advance(1)
        guard case .ended = manager.privacyPresence(selection) else { return XCTFail() }
        XCTAssertEqual(manager.privacyIntent(for: owner), .manual)
    }

    func testShortReconnectCancelsDeadlineAndEmergencyRevocationErasesIntent() throws {
        let clock = Clock()
        let manager = DirectSessionManager(clock: { clock.now })
        let cookie = try XCTUnwrap(manager.create(access: access, peer: peer))
        let id = try XCTUnwrap(manager.authenticated(cookie, access: access, peer: peer)?.authID)
        let owner = try XCTUnwrap(manager.privacyOwner(id))
        let stream = UUID()
        manager.media(id, stream: stream, connected: true)
        manager.setPrivacyIntent(.automatic, for: [owner])
        manager.media(id, stream: stream, connected: false)
        clock.advance(119)
        XCTAssertTrue(manager.media(id, stream: UUID(), connected: true))
        clock.advance(2)
        XCTAssertEqual(manager.lease(id)?.recovery, 120)
        manager.revokePrivacyOwners([owner])
        XCTAssertEqual(manager.privacyIntent(for: owner), .disabled)
        XCTAssertNil(manager.lease(id))
    }

    func testReleaseAndControlTrafficDoNotCountAsInput() {
        XCTAssertFalse(BinaryInputFrame.key(down: false, modifiers: 0, isRepeat: false, code: "KeyA").renewsIdleDeadline)
        XCTAssertTrue(BinaryInputFrame.key(down: true, modifiers: 0, isRepeat: false, code: "KeyA").renewsIdleDeadline)
        XCTAssertTrue(BinaryInputFrame.text("a").renewsIdleDeadline)
        XCTAssertFalse(BinaryInputFrame.wheel(modifiers: 0, isPixel: false, hasCoords: false, x: 0, y: 0, dx: 0, dy: 0).renewsIdleDeadline)
        XCTAssertFalse(PrivacyEndReason.replaced.allowsReconnect)
        XCTAssertFalse(PrivacyEndReason.explicit.allowsReconnect)
        XCTAssertFalse(PrivacyEndReason.emergency.allowsReconnect)
        XCTAssertTrue(PrivacyEndReason.transport.allowsReconnect)
    }

    func testMixedDPIAndRotatedNegativeOriginCannotUseTwoWindowsOnOneScreen() {
        let main = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let side = CGRect(x: -1080, y: -300, width: 1080, height: 1920)
        let desktops: [UInt32: CGRect] = [1: main, 2: side]
        let report = ShieldReport("ready", displays: [2, 1], windows: [11, 10], revision: 4, scales: [1, 2])
        XCTAssertEqual(report.verifiedDisplays(desktops: desktops, visible: [10: main, 11: side]), [1, 2])
        XCTAssertEqual(report.verifiedDisplays(desktops: desktops, visible: [10: main, 11: main]), [1])
        XCTAssertEqual(report.verifiedDisplays(desktops: desktops, visible: [10: main, 11: side.insetBy(dx: 1, dy: 0)]), [1])
        XCTAssertEqual(report.verifiedDisplays(desktops: [1: side, 2: main], visible: [10: main, 11: side]), [])
        XCTAssertEqual(report.verifiedDisplays(desktops: desktops, visible: [11: side]), [2])
        XCTAssertNotEqual(report, ShieldReport("ready", displays: [2, 1], windows: [11, 10], revision: 5, scales: [1, 2]))
    }

    func testUnplugUsesMainThenRemainingDesktopAndWaitsWhenNone() {
        XCTAssertEqual(ShieldReport.captureTarget(current: 2, main: 1, active: [1, 2]), 2)
        XCTAssertEqual(ShieldReport.captureTarget(current: 2, main: 1, active: [1, 3]), 1)
        XCTAssertEqual(ShieldReport.captureTarget(current: 2, main: 1, active: [3]), 3)
        XCTAssertNil(ShieldReport.captureTarget(current: 2, main: 1, active: []))
    }

    func testGuardianTimeoutRejectsBacklogAndAllowsFreshHeartbeats() {
        var supervisor = ShieldSupervisor(now: 1)
        XCTAssertEqual(supervisor.health(now: 6_000_000_000), .live)
        XCTAssertEqual(supervisor.health(now: 6_000_000_001), .stale)
        XCTAssertFalse(supervisor.receive(2, now: 10_000_000_001))
        XCTAssertEqual(supervisor.health(now: 10_000_000_001), .lost)
        XCTAssertTrue(supervisor.receive(11_000_000_000, now: 11_000_000_001))
        XCTAssertFalse(supervisor.receive(10_000_000_000, now: 11_000_000_002))
        XCTAssertEqual(supervisor.health(now: 11_000_000_002), .live)
    }

    func testMacLockRequiresPositiveConfirmationEvenAfterFallback() {
        var attempt = MacLockCoordinator()
        XCTAssertEqual(attempt.step(elapsed: .zero, confirmed: false), .wait)
        XCTAssertEqual(attempt.step(elapsed: .seconds(2), confirmed: false), .fallback)
        XCTAssertEqual(attempt.step(elapsed: .seconds(3), confirmed: false), .wait)
        XCTAssertEqual(attempt.step(elapsed: .seconds(5), confirmed: false), .unconfirmed)
        XCTAssertEqual(attempt.step(elapsed: .seconds(9), confirmed: true), .confirmed)
    }

    func testBrokenHeartbeatPipeIsNonblocking() throws {
        let pipe = Pipe()
        XCTAssertTrue(ShieldSupervisor.nonblocking(pipe.fileHandleForWriting))
        try pipe.fileHandleForReading.close()
        XCTAssertThrowsError(try pipe.fileHandleForWriting.write(contentsOf: Data("H 1\n".utf8)))
    }
}

/// Exercise Foundation.Process, both real pipes, the notice decoder and
/// shutdown without creating a window or attempting to lock the CI runner.
final class ShieldProcessTests: XCTestCase {
    @MainActor func testStandbyRoundTripAndExitNotification() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("shield-fixture-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let script = #"""
        #!/bin/sh
        while read -r verb stamp; do
          case "$verb" in
            H)
              last=$stamp
              printf '{"stamp":%s,"report":{"event":"ready","displays":[1,2],"windows":[10,11],"revision":1,"scales":[2,1]}}\n' "$stamp"
              ;;
            P)
              printf '{"stamp":%s,"report":{"event":"promoted","displays":[],"windows":[],"revision":0,"scales":[]}}\n' "$last"
              ;;
            D) exit 0 ;;
          esac
        done
        """#
        try Data(script.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        let helper = try ShieldProcess(executable: url, prefs: PrivacyPreferences(), standby: true)
        defer { if helper.running { helper.retire() } }
        var events: [String] = []
        helper.observe { source, report in
            guard let report else { events.append("exit"); return }
            switch report.event {
            case "ready":
                events.append("ready")
                XCTAssertTrue(source.standby)
                XCTAssertTrue(report.covers([1, 2]))
                source.report = report
                source.report = nil
                XCTAssertEqual(source.lastWindows, [10, 11])
                source.command("P")
            case "promoted":
                events.append("promoted")
                XCTAssertFalse(source.standby)
                source.command("D")
            default: break
            }
        }
        helper.ping()
        for _ in 0..<200 {
            if events.last == "exit" { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertEqual(events, ["ready", "promoted", "exit"])
        XCTAssertFalse(helper.running)
    }

    @MainActor func testMissingHelperFailsBeforeReportingCoverage() async {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        XCTAssertThrowsError(try ShieldProcess(executable: missing, prefs: PrivacyPreferences(), standby: false))
    }
}
