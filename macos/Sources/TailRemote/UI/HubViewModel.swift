import AppKit
import ServiceManagement

struct HubState: Equatable {
    enum AICopyTarget: Equatable {
        case tailscale, direct, discovery
    }

    let languageCode: String
    let deviceName: String
    let remoteURL: String?
    let networkError: String?
    let displayError: String?
    let screenRecording: Bool
    let accessibility: Bool
    let launchAtLogin: Bool
    let lockScreenAccess: Bool
    let connections: Int
    let peers: [DesktopPeer]
    let incomingPeerIDs: Set<String>
    let connectingPeerIDs: [String]
    let wakingPeerIDs: [String]
    let peerWakeFeedback: [String: HubViewModel.WakeFeedback]
    let copiedPeerID: String?
    let discovering: Bool
    let discoveryError: String?
    let copied: Bool
    let directEnabled: Bool
    let directPort: UInt16
    let directToken: String
    let directInterfaces: [DirectNetworkInterface]
    let selectedDirectAddress: String
    let directError: String?
    let directCopied: Bool
    let shareTab: HubViewModel.ShareTab
    let aiCopiedTarget: AICopyTarget?
    let updaterState: AppUpdater.State
    let appVersion: String
    var permissionStatus = PermissionStatus()
    var loginApproval = false
    var daemonApproval = false
    var loginBusy = false
    var daemonBusy = false
    var idle = IdlePolicy.saved
    var manualPort: UInt16? = nil
    var gatewayOptions: GatewayOptions? = nil
    var privacyTitle = ""
    var privacyPreferences = PrivacyPreferences()
    var loginCount = 0
    var gatewayAddresses: [GatewayAddress] = []
    var unavailableVPN: [GatewayVPNEndpoint] {
        guard let options = gatewayOptions, !options.tunnelKeys.isEmpty else { return [] }
        return GatewayVPNEndpoint.rows(saved: options, current: gatewayAddresses).filter {
            !$0.history.isEmpty && ($0.live == nil || $0.needsReview)
        }
    }

    enum DirectAvailability { case disabled, unavailable, partial, ready }
    var directAvailability: DirectAvailability {
        guard directEnabled else { return .disabled }
        guard !directInterfaces.isEmpty else { return .unavailable }
        return directError == nil && gatewayIssues.isEmpty && unavailableVPN.isEmpty ? .ready : .partial
    }
    var gatewayIssues: [String: String] = [:]

    static func activeDirectIP(
        enabled: Bool,
        token: String,
        interfaces: [DirectNetworkInterface],
        selectedAddress: String
    ) -> String? {
        guard enabled, !token.isEmpty else { return nil }
        return interfaces.first(where: { $0.address == selectedAddress })?.address
            ?? interfaces.first?.address
    }

    var directShareURL: String? {
        Self.activeDirectIP(
            enabled: directEnabled, token: directToken,
            interfaces: directInterfaces, selectedAddress: selectedDirectAddress
        ).flatMap { ip in
            directInterfaces.first { $0.address == ip }?.share(port: directPort, token: directToken)
        }
    }

    var directQRURL: String? {
        Self.activeDirectIP(
            enabled: directEnabled, token: directToken,
            interfaces: directInterfaces, selectedAddress: selectedDirectAddress
        ).flatMap { ip in
            directInterfaces.first { $0.address == ip }?.share(port: directPort, token: directToken, qr: true)
        }
    }
}

@MainActor
final class HubViewModel {
    let host: HostController
    let updater: AppUpdater
    private let onSyncTailnet: (@escaping @MainActor () -> Void) -> Void
    private let onOpenPeer: (DesktopPeer) -> Void
    private let onPeersUpdated: ([DesktopPeer]) -> Void
    private let readRecent: () -> [String: String]

    struct ServiceHooks {
        var launchAtLoginStatus: @MainActor () -> SMAppService.Status = { SMAppService.mainApp.status }
        var setLaunchAtLogin: @MainActor (Bool) async throws -> Void = { enabled in
            if enabled { try SMAppService.mainApp.register() }
            else { try await SMAppService.mainApp.unregister() }
        }
        var lockScreenStatus: @MainActor () -> SMAppService.Status = { PrivilegedDaemonService.service.status }
        var setLockScreen: @MainActor (Bool) throws -> Void = { try PrivilegedDaemonService.setEnabled($0) }
        var openLoginItemsSettings: @MainActor () -> Void = { SMAppService.openSystemSettingsLoginItems() }
        var presentError: @MainActor (
            _ tag: String,
            _ title: String,
            _ summary: String,
            _ context: String,
            _ rawError: String,
            _ status: String
        ) -> Void = NonModalAlert.presentError
    }
    var serviceHooks = ServiceHooks()

    var onChange: ((HubState) -> Void)?
    private var batchDepth = 0
    private var pendingChange = false

    var deviceName = "" {
        didSet { if deviceName != oldValue { notifyChange() } }
    }
    var remoteURL: String? {
        didSet { if remoteURL != oldValue { notifyChange() } }
    }
    var networkError: String? {
        didSet { if networkError != oldValue { notifyChange() } }
    }
    var displayError: String? {
        didSet { if displayError != oldValue { notifyChange() } }
    }
    let permissions = PermissionHistory()
    var screenRecording = false {
        didSet { if screenRecording != oldValue { notifyChange() } }
    }
    var accessibility = false {
        didSet { if accessibility != oldValue { notifyChange() } }
    }
    private var loginState: SMAppService.Status = .notRegistered {
        didSet { if loginState != oldValue { notifyChange() } }
    }
    private var daemonState: SMAppService.Status = .notRegistered {
        didSet { if daemonState != oldValue { notifyChange() } }
    }
    // Registration may return before the status has propagated to the UI.
    private var awaitingRegistration: [ServiceSetting: ContinuousClock.Instant] = [:]
    private var pendingChanges: Set<ServiceSetting> = [] {
        didSet { if pendingChanges != oldValue { notifyChange() } }
    }
    var launchAtLogin: Bool { loginState == .enabled }
    var lockScreenAccess: Bool { daemonState == .enabled }
    var connections = 0 {
        didSet { if connections != oldValue { notifyChange() } }
    }
    var peers: [DesktopPeer] = [] {
        didSet { if peers != oldValue { notifyChange() } }
    }
    var connectingPeerIDs: [String] = [] {
        didSet { if connectingPeerIDs != oldValue { notifyChange() } }
    }
    var wakingPeerIDs: [String] = [] {
        didSet { if wakingPeerIDs != oldValue { notifyChange() } }
    }
    struct WakeFeedback: Equatable {
        let message: String
        let isError: Bool
        var detail: String? = nil
    }
    var peerWakeFeedback: [String: WakeFeedback] = [:] {
        didSet { if peerWakeFeedback != oldValue { notifyChange() } }
    }
    var copiedPeerID: String? {
        didSet { if copiedPeerID != oldValue { notifyChange() } }
    }
    var aiCopiedTarget: HubState.AICopyTarget? {
        didSet { if aiCopiedTarget != oldValue { notifyChange() } }
    }
    var discovering = false {
        didSet { if discovering != oldValue { notifyChange() } }
    }
    var discoveryError: String? {
        didSet { if discoveryError != oldValue { notifyChange() } }
    }
    var copied = false {
        didSet { if copied != oldValue { notifyChange() } }
    }
    private var privacyTitle = "" {
        didSet { if privacyTitle != oldValue { notifyChange() } }
    }
    private var privacyPreferences = PrivacyPreferences() {
        didSet { if privacyPreferences != oldValue { notifyChange() } }
    }
    var directEnabled = false {
        didSet { if directEnabled != oldValue { notifyChange() } }
    }
    var directPort: UInt16 = DirectNetworkConfig.defaultPort {
        didSet { if directPort != oldValue { notifyChange() } }
    }
    var directToken = "" {
        didSet { if directToken != oldValue { notifyChange() } }
    }
    var directInterfaces: [DirectNetworkInterface] = [] {
        didSet { if directInterfaces != oldValue { notifyChange() } }
    }
    var selectedDirectAddress = "" {
        didSet { if selectedDirectAddress != oldValue { notifyChange() } }
    }
    var directError: String? {
        didSet { if directError != oldValue { notifyChange() } }
    }
    var directCopied = false {
        didSet { if directCopied != oldValue { notifyChange() } }
    }
    var shareTab: ShareTab = (UserDefaults.standard.string(forKey: "ShareTab") == "direct" ? .direct : .tailscale) {
        didSet {
            #if !TAILREMOTE_RELEASE_APP || TAILREMOTE_UI_TEST
            if !UITestHarness.isEnabled(CommandLine.arguments) {
                UserDefaults.standard.set(shareTab == .direct ? "direct" : "tailscale", forKey: "ShareTab")
            }
            #else
            UserDefaults.standard.set(shareTab == .direct ? "direct" : "tailscale", forKey: "ShareTab")
            #endif
            if shareTab != oldValue { notifyChange() }
        }
    }

    private var directInFlight = false
    private var desiredDirectEnabled: Bool?
    private var copyResetWork: DispatchWorkItem?
    private var peerCopyResetWork: DispatchWorkItem?
    private var aiCopyResetWork: DispatchWorkItem?

    enum ShareTab: Equatable {
        case tailscale, direct
    }

    var directShareURL: String? {
        HubState.activeDirectIP(
            enabled: directEnabled, token: directToken,
            interfaces: directInterfaces, selectedAddress: selectedDirectAddress
        ).flatMap { ip in
            directInterfaces.first { $0.address == ip }?.share(port: directPort, token: directToken)
        }
    }

    var directQRURL: String? {
        HubState.activeDirectIP(
            enabled: directEnabled, token: directToken,
            interfaces: directInterfaces, selectedAddress: selectedDirectAddress
        ).flatMap { ip in
            directInterfaces.first { $0.address == ip }?.share(port: directPort, token: directToken, qr: true)
        }
    }

    init(
        host: HostController,
        updater: AppUpdater? = nil,
        onSyncTailnet: @escaping (@escaping @MainActor () -> Void) -> Void,
        onOpenPeer: @escaping (DesktopPeer) -> Void,
        onPeersUpdated: @escaping ([DesktopPeer]) -> Void,
        readRecent: @escaping () -> [String: String]
    ) {
        self.host = host
        self.updater = updater ?? .shared
        self.onSyncTailnet = onSyncTailnet
        self.onOpenPeer = onOpenPeer
        self.onPeersUpdated = onPeersUpdated
        self.readRecent = readRecent
        refreshLocal()
    }

    deinit {
        copyResetWork?.cancel()
        peerCopyResetWork?.cancel()
        aiCopyResetWork?.cancel()
        for work in wakeFeedbackWork.values {
            work.cancel()
        }
    }

    func makeState() -> HubState {
        let incoming = Set(peers.compactMap { host.media.isControlled(by: $0.id) ? $0.id : nil })
        return HubState(
            languageCode: AppLanguage.shared.resolvedCode,
            deviceName: deviceName,
            remoteURL: remoteURL,
            networkError: networkError,
            displayError: displayError,
            screenRecording: screenRecording,
            accessibility: accessibility,
            launchAtLogin: launchAtLogin,
            lockScreenAccess: lockScreenAccess,
            connections: connections,
            peers: peers,
            incomingPeerIDs: incoming,
            connectingPeerIDs: connectingPeerIDs,
            wakingPeerIDs: wakingPeerIDs,
            peerWakeFeedback: peerWakeFeedback,
            copiedPeerID: copiedPeerID,
            discovering: discovering,
            discoveryError: discoveryError,
            copied: copied,
            directEnabled: directEnabled,
            directPort: directPort,
            directToken: directToken,
            directInterfaces: directInterfaces,
            selectedDirectAddress: selectedDirectAddress,
            directError: directError,
            directCopied: directCopied,
            shareTab: shareTab,
            aiCopiedTarget: aiCopiedTarget,
            updaterState: updater.state,
            appVersion: updater.currentVersion,
            permissionStatus: permissions.status,
            loginApproval: loginState == .requiresApproval,
            daemonApproval: daemonState == .requiresApproval,
            loginBusy: pendingChanges.contains(.launchAtLogin),
            daemonBusy: pendingChanges.contains(.remoteUnlock),
            idle: .saved,
            manualPort: host.lanMenu?.coordinator.manual?.port,
            gatewayOptions: GatewayOptions.saved,
            privacyTitle: privacyTitle,
            privacyPreferences: privacyPreferences,
            loginCount: sessionCount,
            gatewayAddresses: host.lanMenu?.coordinator.discovered ?? [],
            gatewayIssues: host.lanMenu?.coordinator.status?.issues ?? [:]
        )
    }

    func notifyChange() {
        if batchDepth > 0 {
            pendingChange = true
            return
        }
        onChange?(makeState())
    }

    func performBatch(_ updates: () -> Void) {
        batchDepth += 1
        updates()
        batchDepth -= 1
        if batchDepth == 0 && pendingChange {
            pendingChange = false
            onChange?(makeState())
        }
    }

    private var sessionCount = 0

    func refreshLocal() {
        performBatch {
            deviceName = Host.current().localizedName ?? "Mac"
            remoteURL = host.access?.url.absoluteString
            networkError = host.networkError
            displayError = host.displayError
            let perms = PlatformPermissions.snapshot(login: serviceHooks.launchAtLoginStatus(),
                                                     daemon: serviceHooks.lockScreenStatus())
            let previous = permissions.status
            permissions.observe(screen: perms.screen, control: perms.control)
            if previous != permissions.status { notifyChange() }
            screenRecording = perms.screen
            accessibility = perms.control
            loginState = perms.login
            daemonState = perms.daemon
            let newCount = host.sessionManager?.summaries().count ?? 0
            if sessionCount != newCount { sessionCount = newCount; notifyChange() }
            let prevConnections = connections
            connections = host.media.sessionCount
            privacyTitle = host.media.privacy.statusTitle
            privacyPreferences = PrivacyPreferences.read()
            if prevConnections == 0 && connections > 0 {
                updater.checkIfStale()
            }
            if !directInFlight {
                directEnabled = host.directConfig.enabled
            }
            directPort = host.directConfig.port
            directToken = host.directConfig.token
            directError = host.directError ?? GatewayViewModel.error
            let ifaces = host.directConfig.protectedCode && !GatewayViewModel.usingGateway ? [] : GatewayViewModel.interfaces()
            directInterfaces = ifaces
            if !ifaces.contains(where: { $0.address == selectedDirectAddress }) {
                selectedDirectAddress = ifaces.first?.address ?? ""
            }
        }
    }

    private var viewingEpoch: UInt64 = 0
    private var peerViewingUpdates: [String: (viewing: Bool, epoch: UInt64)] = [:]
    private var refreshInFlight = false

    func refreshPeers(
        skipSync: Bool = false,
        background: Bool = false,
        completion: (@MainActor () -> Void)? = nil
    ) {
        if background && host.access == nil && directEnabled {
            completion?()
            return
        }
        updater.checkIfStale()
        guard !refreshInFlight else {
            completion?()
            return
        }
        refreshInFlight = true
        let silentRetry = background && discoveryError != nil && peers.isEmpty
        let startEpoch = viewingEpoch
        if !silentRetry {
            performBatch {
                discovering = true
                discoveryError = nil
            }
        }
        let finish: @MainActor () -> Void = { [weak self] in
            self?.refreshInFlight = false
            self?.discovering = false
            completion?()
        }
        let afterSync: @MainActor () -> Void = { [weak self] in
            guard let self else {
                completion?()
                return
            }
            guard let access = self.host.access else {
                self.performBatch {
                    self.peers = []
                    self.discoveryError = self.host.networkError
                }
                self.onPeersUpdated([])
                finish()
                return
            }
            let onPartial: (@Sendable ([DesktopPeer]) -> Void)?
            if self.peers.isEmpty {
                onPartial = { [weak self] partial in
                    DispatchQueue.main.async {
                        guard let self, self.refreshInFlight, partial.count > self.peers.count else { return }
                        let merged = self.reconcileViewing(partial, since: startEpoch)
                        self.performBatch {
                            self.discoveryError = nil
                            self.peers = merged
                        }
                        self.onPeersUpdated(merged)
                    }
                }
            } else {
                onPartial = nil
            }
            PeerDiscovery.discover(
                recent: self.readRecent(),
                nodes: access.peers,
                onPartial: onPartial
            ) { [weak self] result in
                DispatchQueue.main.async {
                    guard let self else {
                        completion?()
                        return
                    }
                    switch result {
                    case .success(let found):
                        let merged = self.reconcileViewing(found, since: startEpoch)
                        self.performBatch {
                            self.discoveryError = nil
                            self.peers = merged
                        }
                        self.onPeersUpdated(merged)
                    case .failure(let error):
                        self.discoveryError = error.localizedDescription
                    }
                    finish()
                }
            }
        }
        if skipSync {
            afterSync()
        } else {
            onSyncTailnet {
                afterSync()
            }
        }
    }

    private func reconcileViewing(_ found: [DesktopPeer], since startEpoch: UInt64) -> [DesktopPeer] {
        guard viewingEpoch > startEpoch else { return found }
        return found.map { p in
            guard let recent = peerViewingUpdates[p.id], recent.epoch > startEpoch, recent.viewing != p.viewing else {
                return p
            }
            return DesktopPeer(
                id: p.id, name: p.name, available: p.available,
                latencyMs: p.latencyMs, networkPath: p.networkPath,
                viewing: recent.viewing, deviceType: p.deviceType, url: p.url,
                lan: p.lan, lastSeen: p.lastSeen
            )
        }
    }

    func copyURL() {
        guard let remoteURL else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(remoteURL, forType: .string)
        copied = true
        copyResetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.copied = false
        }
        copyResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }

    func setDirectEnabled(_ enabled: Bool) {
        directEnabled = enabled
        desiredDirectEnabled = enabled
        guard !directInFlight else { return }
        directInFlight = true
        drainDirectEnabled()
    }

    private func drainDirectEnabled() {
        guard let target = desiredDirectEnabled else {
            directInFlight = false
            refreshLocal()
            return
        }
        desiredDirectEnabled = nil
        host.updateDirect(enabled: target) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                self.performBatch {
                    self.directPort = self.host.directConfig.port
                    self.directToken = self.host.directConfig.token
                    self.directError = self.host.directError
                }
            case .failure(let error):
                NSLog("SilkDesk Direct Network: %@", error.localizedDescription)
                self.directError = error.localizedDescription
            }
            self.drainDirectEnabled()
        }
    }

    func rotateDirectToken() {
        host.updateDirect(rotateToken: true) { [weak self] result in
            if case .failure(let error) = result {
                NSLog("SilkDesk Direct Network: %@", error.localizedDescription)
            }
            self?.refreshLocal()
        }
    }

    func setDirectPort(_ port: UInt16, completion: @escaping @MainActor (String?) -> Void) {
        host.updateDirect(port: port) { [weak self] result in
            self?.refreshLocal()
            switch result {
            case .success: completion(nil)
            case .failure(let error): completion(error.localizedDescription)
            }
        }
    }

    func refreshInvitation(origin: String) {
        guard directEnabled, directInterfaces.contains(where: {
            $0.httpsPort != nil && $0.base(port: directPort) == origin
        }) else { return }
        host.sessionManager?.renewQR(origin)
        refreshLocal()
    }

    // A click belongs to one listener, even if its address disappears during refresh.
    @discardableResult
    func copyDirectURL(_ item: DirectNetworkInterface, port: UInt16) -> Bool {
        refreshLocal()
        guard directEnabled, !directToken.isEmpty,
              let live = directInterfaces.first(where: {
                  $0.name == item.name && $0.base(port: directPort) == item.base(port: port)
              }) else { return false }
        let link: String
        if GatewayViewModel.usingGateway {
            guard live.httpsPort != nil,
                  let row = GatewayViewModel.interfaces(copyAddress: live.address).first(where: {
                      $0.name == live.name && $0.address == live.address && $0.httpsPort == live.httpsPort
                  }), row.invitation != nil else { return false }
            link = row.share(port: directPort, token: directToken)
        } else {
            guard item.httpsPort == nil else { return false }
            link = live.share(port: directPort, token: directToken)
        }
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(link, forType: .string)
    }

    func copyPeerURL(_ peer: DesktopPeer) {
        guard let url = peer.url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
        copiedPeerID = peer.id
        peerCopyResetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.copiedPeerID = nil
        }
        peerCopyResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    func copyTroubleshootingForAI(_ target: HubState.AICopyTarget) {
        switch target {
        case .tailscale:
            guard let err = networkError else { return }
            let status = "tailscaleURL=\(remoteURL ?? "none"), directEnabled=\(directEnabled), directPort=\(directPort)"
            AITroubleshoot.copyPrompt(context: "Tailscale host setup", error: err, status: status)
        case .direct:
            guard let err = directError else { return }
            let status = "enabled=\(directEnabled), port=\(directPort), interfaces=\(directInterfaces.count)"
            AITroubleshoot.copyPrompt(context: "Direct Network (port \(directPort))", error: err, status: status)
        case .discovery:
            guard let err = discoveryError else { return }
            let status = "tailscaleURL=\(remoteURL ?? "none"), directEnabled=\(directEnabled)"
            AITroubleshoot.copyPrompt(context: "Tailscale peer discovery", error: err, status: status)
        }
        aiCopiedTarget = target
        aiCopyResetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.aiCopiedTarget == target else { return }
            self.aiCopiedTarget = nil
        }
        aiCopyResetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
    }

    func requestPermission(_ kind: MacPermission, retry: Bool = false) {
        PlatformPermissions.request(kind, history: permissions, retry: retry)
        refreshLocal()
    }

    func recheckPermissions() {
        PlatformStatusCache.shared.invalidate()
        refreshLocal()
    }

    var permissionMaintenanceAllowed: Bool {
        switch updater.state {
        case .downloading, .verifying, .installing: return false
        default: break
        }
        return host.media.sessionCount == 0 && !host.media.privacy.reservesExit &&
            host.media.privacy.state == .off && host.media.privacy.mayConnect
    }

    private enum ServiceSetting: Hashable {
        case launchAtLogin
        case remoteUnlock

        var logLabel: String {
            self == .launchAtLogin ? "SilkDesk login item" : "SilkDesk daemon"
        }
        var alertTag: String {
            self == .launchAtLogin ? "launch-at-login-error" : "remote-unlock-error"
        }
        var alertTitleKey: String {
            self == .launchAtLogin ? "alert.launchAtLoginFailed" : "alert.remoteUnlockFailed"
        }
        var alertSummaryKey: String {
            self == .launchAtLogin ? "alert.launchAtLoginSummary" : "alert.remoteUnlockSummary"
        }
        var aiContext: String {
            self == .launchAtLogin ? "Launch at Login (SMAppService.mainApp)" : "Remote Unlock (SMAppService.daemon)"
        }
        @MainActor var extraStatus: String {
            self == .launchAtLogin ? "" : ", plist=\(PrivilegedDaemonService.plistName)"
        }
    }

    static func serviceStatusName(_ status: SMAppService.Status) -> String {
        switch status {
        case .notRegistered: return "notRegistered"
        case .enabled: return "enabled"
        case .requiresApproval: return "requiresApproval"
        case .notFound: return "notFound"
        @unknown default: return "unknown(\(status.rawValue))"
        }
    }

    private func readStatus(_ setting: ServiceSetting) -> SMAppService.Status {
        setting == .launchAtLogin ? serviceHooks.launchAtLoginStatus() : serviceHooks.lockScreenStatus()
    }

    func openServiceApprovals() {
        refreshLocal()
        guard loginState == .requiresApproval || daemonState == .requiresApproval else { return }
        serviceHooks.openLoginItemsSettings()
    }

    // The Switch is a request, not the authoritative state. In particular a
    // registered service awaiting approval must not be registered a second time.
    private func changeService(_ setting: ServiceSetting, enabled: Bool) {
        guard !pendingChanges.contains(setting) else { return }
        pendingChanges.insert(setting)
        Task { [weak self] in
            guard let self else { return }
            defer {
                PlatformStatusCache.shared.invalidate()
                self.performBatch {
                    self.pendingChanges.remove(setting)
                    self.refreshLocal()
                }
            }
            let initial = self.readStatus(setting)
            if initial == .enabled || initial == .requiresApproval || !enabled {
                self.awaitingRegistration.removeValue(forKey: setting)
            } else if let until = self.awaitingRegistration[setting], until > .now {
                return
            }
            NonModalAlert.dismiss(tag: setting.alertTag)
            switch ServiceChange.plan(initial, enable: enabled) {
            case .unchanged: return
            case .approval:
                self.serviceHooks.openLoginItemsSettings()
                return
            case .apply: break
            }
            var failure: Error?
            do {
                switch setting {
                case .launchAtLogin: try await self.serviceHooks.setLaunchAtLogin(enabled)
                case .remoteUnlock: try self.serviceHooks.setLockScreen(enabled)
                }
            } catch { failure = error }
            let status = self.readStatus(setting)
            if enabled && failure == nil && (status == .notRegistered || status == .notFound) {
                self.awaitingRegistration[setting] = .now.advanced(by: .seconds(5))
            }
            // Some OS versions report EPERM even when the registration was
            // accepted. Preserve the error for diagnosis, and guide approval.
            if let failure { NSLog("%@: %@", setting.logLabel, failure.localizedDescription) }
            if enabled && status == .requiresApproval {
                self.serviceHooks.openLoginItemsSettings()
                return
            }
            guard let error = failure as NSError?,
                  ServiceChange.plan(status, enable: enabled) != .unchanged else { return }
            let installed = Bundle.main.bundleURL.standardizedFileURL.path.hasPrefix("/Applications/")
            let info = "action=\(enabled ? "enable" : "disable"), status=\(Self.serviceStatusName(status)), inApplications=\(installed)\(setting.extraStatus)"
            self.serviceHooks.presentError(
                setting.alertTag, AppLanguage.t(setting.alertTitleKey),
                AppLanguage.t(setting.alertSummaryKey), setting.aiContext,
                "\(error.domain) (\(error.code)): \(error.localizedDescription)", info
            )
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) { changeService(.launchAtLogin, enabled: enabled) }
    func setLockScreenAccess(_ enabled: Bool) { changeService(.remoteUnlock, enabled: enabled) }

    func setPeerViewing(id: String, viewing: Bool) {
        viewingEpoch &+= 1
        peerViewingUpdates[id] = (viewing, viewingEpoch)
        guard let idx = peers.firstIndex(where: { $0.id == id }), peers[idx].viewing != viewing else { return }
        let p = peers[idx]
        peers[idx] = DesktopPeer(
            id: p.id, name: p.name, available: p.available,
            latencyMs: p.latencyMs, networkPath: p.networkPath,
            viewing: viewing, deviceType: p.deviceType, url: p.url,
            lan: p.lan, lastSeen: p.lastSeen
        )
        onPeersUpdated(peers)
    }

    func refreshViewingPeers() {
        let targets = peers.compactMap { peer -> (String, URL)? in
            guard peer.available, peer.viewing, let url = peer.url else { return nil }
            return (peer.id, url)
        }
        guard !targets.isEmpty else { return }
        for (id, url) in targets {
            PeerDiscovery.probeViewing(url: url) { [weak self] viewing in
                guard let viewing else { return }
                DispatchQueue.main.async {
                    guard let self, !self.connectingPeerIDs.contains(id) else { return }
                    self.setPeerViewing(id: id, viewing: viewing)
                }
            }
        }
    }

    func isControlled(by peerID: String) -> Bool {
        host.media.isControlled(by: peerID)
    }

    func connect(to peer: DesktopPeer) {
        guard !connectingPeerIDs.contains(peer.id) else { return }
        onOpenPeer(peer)
    }

    private var wakeFeedbackWork: [String: DispatchWorkItem] = [:]

    func wake(peer: DesktopPeer) {
        guard !peer.available, !peer.lan.isEmpty, !wakingPeerIDs.contains(peer.id) else { return }
        let peerID = peer.id
        let targetLANs = peer.lan
        let onlineSnapshot = peers
        let localName = deviceName
        wakingPeerIDs.append(peerID)
        peerWakeFeedback[peerID] = nil
        wakeFeedbackWork[peerID]?.cancel()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let wakeResult = Result {
                try WakeOnLAN.wakeInterfaces(
                    targetLANs,
                    onlinePeers: onlineSnapshot,
                    localDeviceName: localName
                )
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.wakingPeerIDs.removeAll { $0 == peerID }
                switch wakeResult {
                case .success(let result):
                    let msg = AppLanguage.shared.t("devices.wakeSentVia", ["host": result.via])
                    self.peerWakeFeedback[peerID] = WakeFeedback(message: msg, isError: false)
                    let work = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        self.peerWakeFeedback[peerID] = nil
                        self.refreshPeers(skipSync: false, background: true)
                    }
                    self.wakeFeedbackWork[peerID] = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 4.0, execute: work)
                case .failure(let error):
                    let raw = error.localizedDescription
                    let key = (raw.contains("no online SilkDesk peer") || raw.contains("Not on "))
                        ? "devices.wakeNoRelay"
                        : "devices.wakeFailed"
                    let msg = AppLanguage.shared.t(key)
                    self.peerWakeFeedback[peerID] = WakeFeedback(
                        message: msg,
                        isError: true,
                        detail: raw.isEmpty ? nil : raw
                    )
                    let work = DispatchWorkItem { [weak self] in
                        self?.peerWakeFeedback[peerID] = nil
                    }
                    self.wakeFeedbackWork[peerID] = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 5.0, execute: work)
                }
            }
        }
    }
}
