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
        XCTAssertEqual(ServiceChange.plan(.requiresApproval, enable: false), .apply)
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
    private func settle(_ model: HubViewModel) async {
        for _ in 0..<100 {
            let state = model.makeState()
            if !state.loginBusy && !state.daemonBusy { return }
            await Task.yield()
        }
        XCTFail("Service action did not settle")
    }
}
