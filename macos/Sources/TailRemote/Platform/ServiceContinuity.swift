import Foundation
import ServiceManagement

/// Service Management owns the grants. Local records are diagnostic only.
/// Never replay an earlier "on" value over a decision made in System Settings.
@MainActor
enum ServiceContinuity {
    private static let configured = "ConfiguredLoginItem"
    private static let snapshot = "host.servicesBeforeUpdate"

    static func atLaunch(build: String, defaults: UserDefaults = .standard,
                         app: URL = Bundle.main.bundleURL,
                         loginStatus: () -> SMAppService.Status = { SMAppService.mainApp.status },
                         register: () throws -> Void = { try SMAppService.mainApp.register() }) {
        let firstLaunch = defaults.object(forKey: "host.lastBuild") == nil &&
            defaults.object(forKey: configured) == nil && !build.isEmpty
        // Consume the first-launch opportunity before calling Service Management.
        // An error may mean a request was accepted and is now awaiting approval.
        if defaults.object(forKey: configured) == nil { defaults.set(true, forKey: configured) }
        MacHealth.recordBuild(build, defaults: defaults)
        guard firstLaunch, isInstalledCopy(app), loginStatus() == .notRegistered else { return }
        do { try register() }
        catch { NSLog("SilkDesk login item: %@", error.localizedDescription) }
        PlatformStatusCache.shared.invalidate()
    }

    static func isInstalledCopy(_ app: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let locations = [URL(fileURLWithPath: "/Applications/SilkDesk.app"),
                         home.appendingPathComponent("Applications/SilkDesk.app")]
        let path = app.resolvingSymlinksInPath().standardizedFileURL.path
        return locations.contains { $0.standardizedFileURL.path == path }
    }

    static func recordBeforeUpdate(to version: String, login: SMAppService.Status,
                                   daemon: SMAppService.Status, defaults: UserDefaults = .standard) {
        defaults.set(["version": version, "login": HubViewModel.serviceStatusName(login),
                      "daemon": HubViewModel.serviceStatusName(daemon)], forKey: snapshot)
    }

    static func diagnostics(version: String, defaults: UserDefaults = .standard) -> [String: String] {
        guard let data = defaults.dictionary(forKey: snapshot) as? [String: String],
              data["version"] == version else { return [:] }
        let known = ["notFound", "notRegistered", "enabled", "requiresApproval"]
        guard let login = data["login"], let daemon = data["daemon"],
              known.contains(login), known.contains(daemon) else { return [:] }
        return ["beforeUpdateLaunchAtLogin": login, "beforeUpdateRemoteUnlock": daemon]
    }
}
