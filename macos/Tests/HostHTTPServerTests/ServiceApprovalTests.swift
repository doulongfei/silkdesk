import Foundation
import ServiceManagement
import XCTest
@testable import TailRemote

final class ServiceApprovalTests: XCTestCase {
    func testRegistrationDecisions() {
        XCTAssertEqual(ServiceChange.plan(.enabled, enable: true), .unchanged)
        XCTAssertEqual(ServiceChange.plan(.requiresApproval, enable: true), .approval)
        XCTAssertEqual(ServiceChange.plan(.notRegistered, enable: true), .apply)
        XCTAssertEqual(ServiceChange.plan(.enabled, enable: false), .apply)
        XCTAssertEqual(ServiceChange.plan(.requiresApproval, enable: false), .approval)
        XCTAssertEqual(ServiceChange.plan(.notRegistered, enable: false), .unchanged)
        XCTAssertEqual(ServiceChange.plan(.notFound, enable: false), .unchanged)
    }

    @MainActor
    func testApprovalAndErrorRecovery() async throws {
        let model = HubViewModel(host: HostController(), onSyncTailnet: { _ in },
                                 onOpenPeer: { _ in }, onPeersUpdated: { _ in }, readRecent: { [:] })
        var login: SMAppService.Status = .requiresApproval
        var daemon: SMAppService.Status = .notRegistered
        var logins = 0, registrations = 0, settings = 0, errors = 0
        var hooks = HubViewModel.ServiceHooks()
        hooks.launchAtLoginStatus = { login }
        hooks.lockScreenStatus = { daemon }
        hooks.setLaunchAtLogin = { _ in logins += 1 }
        hooks.setLockScreen = { _ in
            registrations += 1
            if registrations == 1 { daemon = .requiresApproval }
            throw NSError(domain: "SMAppServiceErrorDomain", code: 1)
        }
        hooks.openLoginItemsSettings = { settings += 1 }
        hooks.presentError = { _, _, _, _, _, _ in errors += 1 }
        model.serviceHooks = hooks
        model.refreshLocal()
        XCTAssertTrue(model.makeState().loginApproval)
        XCTAssertFalse(model.makeState().daemonApproval)
        model.setLaunchAtLogin(true)
        model.setLockScreenAccess(true)
        model.setLockScreenAccess(true)
        await settle(model)
        XCTAssertEqual(settings, 2)
        XCTAssertEqual(logins, 0)
        XCTAssertEqual(registrations, 1)
        XCTAssertEqual(errors, 0)
        XCTAssertTrue(model.makeState().daemonApproval)
        model.setLockScreenAccess(true)
        await settle(model)
        XCTAssertEqual(registrations, 1)
        XCTAssertEqual(settings, 3)
        login = .enabled
        daemon = .enabled
        model.refreshLocal()
        XCTAssertTrue(model.launchAtLogin && model.lockScreenAccess)
        XCTAssertFalse(model.makeState().loginApproval || model.makeState().daemonApproval)
        model.openServiceApprovals()
        model.setLaunchAtLogin(true)
        model.setLockScreenAccess(true)
        await settle(model)
        XCTAssertEqual(logins, 0)
        XCTAssertEqual(registrations, 1)
        XCTAssertEqual(settings, 3)
        daemon = .notRegistered
        model.setLockScreenAccess(true)
        await settle(model)
        XCTAssertEqual(registrations, 2)
        XCTAssertEqual(errors, 1)
        XCTAssertFalse(model.makeState().daemonApproval)
    }

    @MainActor
    func testFirstLaunchAndUpgradeNeverReplayServiceGrants() async throws {
        let location = URL(fileURLWithPath: "/Applications/SilkDesk.app")
        for status: SMAppService.Status in [.enabled, .notRegistered, .notFound, .requiresApproval] {
            let suite = UUID().uuidString
            let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { prefs.removePersistentDomain(forName: suite) }
            var attempts = 0
            ServiceContinuity.atLaunch(build: "1.6.1", defaults: prefs, app: location,
                                       loginStatus: { status }, register: {
                attempts += 1
                throw NSError(domain: "test", code: 1)
            })
            for build in ["1.6.1", "1.7.1", "1.8.1"] {
                ServiceContinuity.atLaunch(build: build, defaults: prefs, app: location,
                                           loginStatus: { .notRegistered }, register: { attempts += 1 })
            }
            XCTAssertEqual(attempts, status == .notRegistered ? 1 : 0)
            XCTAssertEqual(prefs.string(forKey: "host.previousBuild"), "1.7.1")
        }
    }

    @MainActor
    func testUpgradeWithMissingPreferenceOrAnUninstalledCopyCannotBootstrapLogin() async throws {
        let suite = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        for (key, value) in [("host.lastBuild", "1.6.1"), ("ConfiguredLoginItem", "1")] {
            prefs.removePersistentDomain(forName: suite)
            prefs.set(value, forKey: key)
            ServiceContinuity.atLaunch(build: "1.7.1", defaults: prefs,
                                       app: URL(fileURLWithPath: "/Applications/SilkDesk.app"),
                                       loginStatus: { .notRegistered }, register: { XCTFail("duplicate login") })
        }
        prefs.removePersistentDomain(forName: suite)
        ServiceContinuity.atLaunch(build: "1.7.1", defaults: prefs,
                                   app: URL(fileURLWithPath: "/Volumes/Install/SilkDesk.app"),
                                   loginStatus: { .notRegistered }, register: { XCTFail("temporary copy") })
        XCTAssertTrue(ServiceContinuity.diagnostics(version: "1.0.1", defaults: prefs).isEmpty)
        ServiceContinuity.recordBeforeUpdate(to: "1.0.1", login: .enabled, daemon: .requiresApproval, defaults: prefs)
        XCTAssertEqual(ServiceContinuity.diagnostics(version: "1.0.1", defaults: prefs),
                       ["beforeUpdateLaunchAtLogin": "enabled", "beforeUpdateRemoteUnlock": "requiresApproval"])
        XCTAssertTrue(ServiceContinuity.diagnostics(version: "1.0.0", defaults: prefs).isEmpty)
    }

    @MainActor
    func testStaleToggleAndDelayedRegistrationDoNotRegisterAgain() async throws {
        let model = HubViewModel(host: HostController(), onSyncTailnet: { _ in },
                                 onOpenPeer: { _ in }, onPeersUpdated: { _ in }, readRecent: { [:] })
        var status = SMAppService.Status.notRegistered
        var calls = 0, settings = 0
        var hooks = HubViewModel.ServiceHooks()
        hooks.launchAtLoginStatus = { status }
        hooks.lockScreenStatus = { status }
        hooks.setLaunchAtLogin = { _ in calls += 1 }
        hooks.setLockScreen = { _ in calls += 1 }
        hooks.openLoginItemsSettings = { settings += 1 }
        model.serviceHooks = hooks
        for _ in 0...2 {
            model.setLaunchAtLogin(true)
            model.setLockScreenAccess(true)
            await settle(model)
        }
        XCTAssertEqual(calls, 2)
        status = .requiresApproval
        model.setLaunchAtLogin(false)
        model.setLockScreenAccess(false)
        await settle(model)
        XCTAssertEqual(settings, 2)
        XCTAssertEqual(calls, 2)
        status = .enabled
        model.refreshLocal()
        XCTAssertTrue(model.launchAtLogin && model.lockScreenAccess)
    }

    @MainActor
    private func settle(_ model: HubViewModel) async {
        for _ in 0..<100 {
            let state = model.makeState()
            if !state.loginBusy && !state.daemonBusy { return }
            await Task.yield()
        }
        XCTFail("Service action did not settle")
    }
}
