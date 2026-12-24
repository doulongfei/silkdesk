import XCTest
@testable import TailRemote

final class PermissionHistoryTests: XCTestCase {
    private func identity(_ build: String, dr: String? = "stable", path: String = "/Applications/TailRemote.app") -> PermissionIdentity {
        PermissionIdentity(bundleID: "com.reddawn.tailremote", teamID: nil, requirement: dr, path: path, build: build)
    }

    @MainActor private func scenario(_ body: (UserDefaults) -> Void) {
        let suite = "TailRemotePermissionTests." + UUID().uuidString
        let db = UserDefaults(suiteName: suite)!
        defer { db.removePersistentDomain(forName: suite) }
        body(db)
    }

    @MainActor func testOldPromptIsOnlyAHintAndCannotSuppressNewRequest() async {
        scenario { db in
            db.set(true, forKey: "TailRemote.screenPermissionPrompted")
            db.set(true, forKey: "TailRemote.controlPermissionPrompted")
            db.set("unchanged", forKey: "unrelated")
            let h = PermissionHistory(defaults: db, identity: identity("A"))
            h.observe(screen: false, control: false)
            XCTAssertEqual(h.status.screen, .recoverySuggested)
            XCTAssertNil(h.lastGrant(.screen))
            XCTAssertEqual(h.action(.screen, granted: false), .request)
            XCTAssertEqual(h.action(.control, granted: false), .request)
            XCTAssertNil(db.object(forKey: MacPermission.screen.legacyKey))
            XCTAssertNil(db.object(forKey: MacPermission.control.legacyKey))
            XCTAssertEqual(db.string(forKey: "unrelated"), "unchanged")
        }
    }

    @MainActor func testAsynchronousPromptAndManualRetryHaveBoundedWaiting() async {
        scenario { db in
            let h = PermissionHistory(defaults: db, identity: identity("A"))
            let start = ContinuousClock.now
            h.observe(screen: false, control: false, now: start)
            XCTAssertEqual(h.status.screen, .notRequested)
            XCTAssertEqual(h.action(.screen, granted: false, now: start), .request)
            h.observe(screen: false, control: true, now: start.advanced(by: .seconds(14)))
            XCTAssertEqual(h.status.screen, .requesting)
            XCTAssertEqual(h.action(.screen, granted: false, retry: true, now: start.advanced(by: .seconds(14))), .settings)
            let late = start.advanced(by: .seconds(15))
            h.observe(screen: false, control: true, now: late)
            XCTAssertEqual(h.status.screen, .restartSuggested)
            XCTAssertEqual(h.action(.screen, granted: false, retry: true, now: late), .request)
            h.observe(screen: true, control: true, now: late)
            XCTAssertTrue(h.status.missing.isEmpty)
            XCTAssertEqual(h.action(.screen, granted: true), .none)
        }
    }

    @MainActor func testSameSignatureNewBuildMayKeepActualGrants() async {
        scenario { db in
            let a = PermissionHistory(defaults: db, identity: identity("A"))
            a.observe(screen: true, control: true)
            let b = PermissionHistory(defaults: db, identity: identity("B"))
            b.observe(screen: true, control: false)
            XCTAssertEqual(b.status.screen, .granted)
            XCTAssertEqual(b.status.control, .recoverySuggested)
            XCTAssertEqual(b.lastGrant(.screen)?.build, "B")
            XCTAssertEqual(b.lastGrant(.control)?.build, "A")
            XCTAssertEqual(b.action(.control, granted: false), .settings)
            XCTAssertEqual(b.action(.control, granted: false, retry: true), .request)
        }
    }

    @MainActor func testChangedRequirementChecksCompatibilityAndCachesResult() async {
        scenario { db in
            PermissionHistory(defaults: db, identity: identity("A")).observe(screen: true, control: true)
            var checked: [String] = []
            let h = PermissionHistory(defaults: db, identity: identity("B", dr: "renewed"),
                                      satisfies: { checked.append($0); return true })
            for _ in 1...5 { h.observe(screen: false, control: false) }
            XCTAssertEqual(checked, ["stable"])
            XCTAssertEqual(h.status.screen, .recoverySuggested)
            XCTAssertEqual(h.action(.screen, granted: false), .settings)
        }
    }

    @MainActor func testIncompatibleSigningIdentityOnlyAffectsUnavailableRows() async {
        scenario { db in
            PermissionHistory(defaults: db, identity: identity("old")).observe(screen: true, control: true)
            let h = PermissionHistory(defaults: db, identity: identity("new", dr: "other"), satisfies: { _ in false })
            h.observe(screen: false, control: true)
            XCTAssertEqual(h.status.screen, .identityChanged)
            XCTAssertEqual(h.status.control, .granted)
            XCTAssertEqual(h.action(.screen, granted: false), .request)
            XCTAssertEqual(h.action(.control, granted: true, retry: true), .none)
        }
    }

    @MainActor func testMovedCopyOrUnknownRequirementCannotAssertSignatureChange() async {
        scenario { db in
            PermissionHistory(defaults: db, identity: identity("A")).observe(screen: true, control: true)
            let moved = identity("A", dr: nil, path: "/Users/test/Applications/TailRemote.app")
            let h = PermissionHistory(defaults: db, identity: moved, satisfies: { _ in nil })
            h.observe(screen: false, control: false)
            XCTAssertEqual(h.status.screen, .recoverySuggested)
            XCTAssertEqual(h.lastGrant(.control)?.path, "/Applications/TailRemote.app")
            XCTAssertEqual(h.action(.screen, granted: false), .request)
        }
    }

    @MainActor func testDenialSurvivesRelaunchUntilExplicitRetry() async {
        scenario { db in
            let first = PermissionHistory(defaults: db, identity: identity("A"))
            XCTAssertEqual(first.action(.control, granted: false), .request)
            let second = PermissionHistory(defaults: db, identity: identity("A"))
            second.observe(screen: true, control: false)
            XCTAssertEqual(second.status.control, .notGranted)
            XCTAssertEqual(second.action(.control, granted: false), .settings)
            XCTAssertEqual(second.action(.control, granted: false, retry: true), .request)
        }
    }

    func testCommandsAreScopedAndOnlyProvidedForMissingRows() {
        let all = PermissionStatus()
        XCTAssertEqual(all.missing, [.screen, .control])
        XCTAssertEqual(PermissionStatus(screen: .granted).commands, "/usr/bin/tccutil reset Accessibility com.reddawn.tailremote")
        XCTAssertEqual(PermissionStatus(control: .granted).commands, "/usr/bin/tccutil reset ScreenCapture com.reddawn.tailremote")
        XCTAssertTrue(PermissionStatus(screen: .granted, control: .granted).commands.isEmpty)
    }

    func testNonexistentUpdateCannotMeetAnInstalledRequirement() {
        XCTAssertFalse(PermissionIdentity.acceptsUpgrade(at: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
    }
}
