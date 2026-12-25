import AppKit
import IOKit

@MainActor
final class HostController {
    static let localDeviceType: String = {
        let battery = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        if battery != IO_OBJECT_NULL {
            IOObjectRelease(battery)
            return "laptop"
        }
        return "desktop"
    }()
    let displays: PlatformDisplays
    let transfer = PlatformTransfer()
    let transfers = TransferManager()
    let dropProbe = DropTargetProbe()
    var nativeFileDrag = NativeFileDrag()

    init(displays: PlatformDisplays? = nil) {
        self.displays = displays ?? PlatformDisplays()
    }
    lazy var pasteAtAction: @MainActor (_ normX: Double, _ normY: Double, _ displayID: CGDirectDisplayID) async -> Bool = { [weak self] normX, normY, displayID in
        guard let self else { return false }
        return await self.dropProbe.pasteAt(normX: normX, normY: normY, displayID: displayID)
    }
    var deviceName: String { Host.current().localizedName ?? "Mac" }
    var access: TSAccess?
    var peersDiscoverer: (@Sendable ([TSAccess.Node]) async throws -> [[String: Any]])?
    var networkError: String?
    var displayError: String?
    var directConfig: DirectNetworkConfig = SettingsStore.loadDirectNetwork()
    private var directListening = false
    private var allowedPlan: GatewayPlan?
    private(set) var sessionManager: DirectSessionManager?
    private var idleTask: Task<Void, Never>?
    weak var lanMenu: LANHTTPSMenu?

    func monitorDirect(_ manager: DirectSessionManager) {
        sessionManager = manager
        manager.configure(.saved)
        media.sessionManager = manager
        idleTask?.cancel()
        idleTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                guard let self else { return }
                self.transfers.prune()
                if self.directConfig.enabled {
                    self.media.enforceDirectAccess(plan: self.allowedPlan, validIDs: manager.validIDs())
                }
            }
        }
    }

    func lockDirect() {
        sessionManager?.lockAll()
        media.endDirectViewers()
    }

    func endAllDirect() {
        sessionManager?.reset()
        media.endDirectViewers()
    }

    func pruneDirect() {
        media.enforceDirectAccess(plan: allowedPlan, validIDs: sessionManager?.validIDs() ?? [])
    }

    func enforceDirectAccess(_ plan: GatewayPlan?, manager: DirectSessionManager) {
        allowedPlan = plan
        sessionManager = manager
        media.enforceDirectAccess(plan: plan, validIDs: manager.validIDs())
    }

    func allowsDirectOffer(_ access: DirectAccess?) -> Bool {
        guard let access else { return allowedPlan == nil }
        return access.canContinue(plan: allowedPlan, validIDs: sessionManager?.validIDs() ?? [])
    }
    var directError: String?
    var onDirectConfigChanged: ((DirectNetworkConfig, @escaping @MainActor (Error?) -> Void) -> Void)?
    private var directUpdating = false
    private var directWaiters: [@MainActor () -> Void] = []
    var restoreTask: Task<Void, Never>?
    private var restoreTaskID: UInt64 = 0
    var displayRestoreDelay: Duration = .seconds(3)
    lazy var media: MediaEngine = {
        let engine = MediaEngine()
        engine.onEmergencyDisconnect = { [weak self] in self?.transfers.cancelAll() }
        engine.onAllSessionsClosed = { [weak self] in
            self?.scheduleDisplayRestore()
        }
        engine.onSessionCountChanged = { [weak self] count in
            if count > 0 { self?.cancelDisplayRestore() }
            self?.transfer.setWatching(count > 0)
        }
        engine.onCopyShortcut = { [weak self] in self?.transfer.copyShortcut() }
        engine.onClipboardRevoked = { [weak self] id in
            self?.transfer.grants.revoke(id)
            self?.transfers.retireGesture(id)
        }
        transfer.onClipboardEvent = { [weak engine] frame in engine?.notifyClipboardChange(frame) }
        AppUpdater.shared.onStateChanged = { [weak engine] update in
            if let frame = BinaryControlFrame.encodeHostUpdate(from: update) {
                engine?.broadcastBinary(frame)
            }
        }
        return engine
    }()

    private func cancelDisplayRestore() {
        restoreTask?.cancel()
    }

    func waitForCancelledDisplayRestore() async {
        while let task = restoreTask {
            task.cancel()
            await task.value
        }
    }

    func scheduleDisplayRestore() {
        let previous = restoreTask
        previous?.cancel()
        restoreTaskID &+= 1
        let id = restoreTaskID
        let delay = displayRestoreDelay
        restoreTask = Task { @MainActor [weak self] in
            defer {
                if self?.restoreTaskID == id { self?.restoreTask = nil }
            }
            if let previous { await previous.value }
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled, self.restoreTaskID == id, self.media.sessionCount == 0 else { return }
            await self.displays.restoreMatchedModes()
        }
    }

    @inline(never)
    private func buildNextDirectConfig(enabled: Bool?, port: UInt16?, rotateToken: Bool) throws -> DirectNetworkConfig {
        var next = directConfig
        if let enabled { next.enabled = enabled }
        if let port {
            guard DirectNetworkConfig.isValidPort(port) else {
                throw PlatformError("Direct port must be between 1024 and 65535 (excluding 7443 and 17581).", status: 400)
            }
            guard port != GatewayOptions.saved?.port else {
                throw PlatformError("Choose a different port for HTTP and HTTPS.", status: 400)
            }
            next.port = port
        }
        if rotateToken || (next.enabled && next.token.isEmpty) {
            next.token = DirectNetworkConfig.generateToken()
        }
        return next
    }

    func updateDirect(
        enabled: Bool? = nil,
        port: UInt16? = nil,
        rotateToken: Bool = false,
        credential: String? = nil,
        completion: @escaping @MainActor (Result<DirectNetworkConfig, Error>) -> Void
    ) {
        if directUpdating {
            directWaiters.append { [weak self] in
                guard let self else {
                    completion(.failure(PlatformError("Host unavailable.", status: 500)))
                    return
                }
                self.runUpdateDirect(enabled: enabled, port: port, rotateToken: rotateToken, credential: credential, completion: completion)
            }
            return
        }
        directUpdating = true
        runUpdateDirect(enabled: enabled, port: port, rotateToken: rotateToken, credential: credential, completion: completion)
    }

    func performGatewayChange(_ operation: @escaping @MainActor () async -> Void) {
        let start: @MainActor () -> Void = { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                defer { self.finishDirectUpdate() }
                await operation()
            }
        }
        if directUpdating { directWaiters.append(start) }
        else { directUpdating = true; start() }
    }

    private func finishDirectUpdate() {
        if directWaiters.isEmpty {
            directUpdating = false
        } else {
            let next = directWaiters.removeFirst()
            next()
        }
    }

    private func runUpdateDirect(
        enabled: Bool?,
        port: UInt16?,
        rotateToken: Bool,
        credential: String?,
        completion: @escaping @MainActor (Result<DirectNetworkConfig, Error>) -> Void
    ) {
        let next: DirectNetworkConfig
        do {
            var prepared = try buildNextDirectConfig(enabled: enabled, port: port, rotateToken: rotateToken)
            if let credential {
                guard GatewayOptions.saved?.only == true, (credential.hasPrefix("tr-argon2id-v1:") || credential.hasPrefix(DirectNetworkConfig.disabledPrefix)) else {
                    throw LANHTTPS.Failure("Enable HTTPS only · 请先启用仅 HTTPS 模式")
                }
                prepared.token = credential
            }
            next = prepared
        } catch {
            directError = error.localizedDescription
            finishDirectUpdate()
            completion(.failure(error))
            return
        }
        let applySave: @MainActor (Error?) -> Void = { [weak self] changeError in
            guard let self else {
                completion(.failure(changeError ?? PlatformError("Host unavailable.", status: 500)))
                return
            }
            if let changeError {
                self.directError = changeError.localizedDescription
                self.finishDirectUpdate()
                completion(.failure(changeError))
                return
            }
            do {
                try SettingsStore.saveDirectNetwork(next)
                if !next.enabled {
                    self.media.endDirectViewers()
                } else if next.token != self.directConfig.token {
                    self.pruneDirect()
                }
                self.directListening = next.enabled
                self.directConfig = next
                self.directError = nil
                self.finishDirectUpdate()
                completion(.success(next))
            } catch {
                let saveError = error
                let rollbackDone: @MainActor (Error?) -> Void = { [weak self] _ in
                    self?.directError = saveError.localizedDescription
                    self?.finishDirectUpdate()
                    completion(.failure(saveError))
                }
                if let onChanged = self.onDirectConfigChanged {
                    onChanged(self.directConfig, rollbackDone)
                } else {
                    rollbackDone(nil)
                }
            }
        }
        if let onChanged = onDirectConfigChanged {
            onChanged(next, applySave)
        } else {
            applySave(nil)
        }
    }

    func directStatusPayload(includeToken: Bool) -> [String: Any] {
        let ifaces = directConfig.protectedCode && !GatewayViewModel.usingGateway ? [] :
            GatewayViewModel.interfaces(includeInvitations: includeToken)
        let addresses = ifaces.map { iface -> [String: Any] in
            var row: [String: Any] = [
                "interface": iface.name,
                "address": iface.address,
                "label": iface.label,
                "url": iface.base(port: directConfig.port)
            ]
            if includeToken && !directConfig.token.isEmpty {
                row["shareUrl"] = iface.share(port: directConfig.port, token: directConfig.token)
                row["qrUrl"] = iface.share(port: directConfig.port, token: directConfig.token, qr: true)
            }
            return row
        }
        var payload: [String: Any] = [
            "enabled": directConfig.enabled,
            "listening": directListening && (GatewayOptions.httpEnabled || GatewayViewModel.ready != nil),
            "httpEnabled": GatewayOptions.httpEnabled,
            "httpsPort": Int(GatewayViewModel.ready?.options.port ?? 0),
            "port": Int(directConfig.port),
            "addresses": addresses
        ]
        if let failure = directError ?? GatewayViewModel.error { payload["error"] = failure }
        if includeToken && !directConfig.token.isEmpty {
            if !directConfig.protectedCode { payload["token"] = directConfig.token }
            payload["urls"] = ifaces.map { $0.share(port: directConfig.port, token: directConfig.token) }
        }
        return payload
    }

    func isSameDeviceRequest(_ req: HostRequest) -> Bool {
        if req.local { return true }
        if req.direct { return false }
        return req.clientIP.map { access?.addresses.contains($0) == true } == true
    }

    func handle(_ req: HostRequest) async -> HostResponse {
        do {
            if TransferAPI.matches(req.path) { return await transferResponse(req) }
            if let id = req.directAccess?.authID, sessionManager?.lease(id) == nil {
                return .error("Session locked.", status: 401, code: "direct-locked", authRequired: true)
            }
            if !req.local && media.privacy.inputPaused &&
                (req.path.hasPrefix("/api/clipboard") || req.path == "/api/drop-target") {
                throw PlatformError("Privacy transition in progress.", status: 409)
            }
            if req.path == "/api/clipboard" || req.path.hasPrefix("/api/clipboard/") {
                return try await clipboardResponse(req)
            }
            if let syncPayload = try handleSyncRoute(req) {
                return try .json(syncPayload)
            }
            let response: Any
            switch (req.method, req.path) {
            case ("GET", "/api/doctor"), ("GET", "/api/permissions"), ("GET", "/api/https/status"),
                 ("GET", "/api/https/verify"), ("POST", "/api/https/restart"):
                response = try await diagnosticPayload(req)
            case ("GET", "/api/status"):
                let system = await PlatformStatusCache.shared.snapshot()
                let sessions = await media.sessionSummaries()
                response = buildStatusPayload(req, sessions: sessions, system: system)
            case ("GET", "/api/peers"):
                guard !req.direct else { throw PlatformError("Tailnet access required.", status: 403) }
                guard let access, access.online else {
                    response = [[String: Any]]()
                    break
                }
                if let peersDiscoverer {
                    response = try await peersDiscoverer(access.peers)
                } else {
                    response = try await PeerDiscovery.discoverJSONPayload(nodes: access.peers)
                }
            case ("POST", "/api/wake"):
                response = try await handleWake(req)
            case ("POST", "/api/update/check"):
                guard req.local else { throw PlatformError("Local access required.", status: 403) }
                let checkError: String? = await withCheckedContinuation { cont in
                    AppUpdater.shared.checkForUpdates(manual: true, showAlerts: false) { cont.resume(returning: $0) }
                }
                var payload: [String: Any] = ["ok": checkError == nil, "update": AppUpdater.shared.remoteStatusPayload()]
                if let checkError { payload["error"] = checkError }
                response = payload
            case ("POST", "/api/direct"):
                let parsed = try parseDirectPost(req)
                if parsed.rotateToken && directConfig.protectedCode {
                    throw PlatformError("Change this passcode in the Mac app.", status: 409)
                }
                _ = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<DirectNetworkConfig, Error>) in
                    updateDirect(enabled: parsed.enabled, port: parsed.port, rotateToken: parsed.rotateToken) { cont.resume(with: $0) }
                }
                response = directStatusPayload(includeToken: true)
            case ("POST", "/api/offer"):
                response = try await handleOffer(req)
            case ("POST", let p) where p.hasPrefix("/api/sessions/"):
                response = try await handleSessionPost(req)
            case ("GET", let p) where p.hasPrefix("/api/sessions/") && p.hasSuffix("/stats"):
                let path = p.split(separator: "/")
                guard path.count == 4 else {
                    throw PlatformError("Session closed.", status: 404)
                }
                let sessionID = String(path[2])
                try authorizeSessionAccess(req, sessionID: sessionID)
                guard let stats = await media.stats(sessionID: sessionID) else {
                    throw PlatformError("Session closed.", status: 404)
                }
                response = stats
            case ("GET", "/api/drop-target"), ("POST", "/api/drop-target"):
                response = try await handleDropTarget(req)
            case ("POST", "/api/displays"):
                response = try await handleDisplaysPost(req)
            case ("DELETE", let p) where p.hasPrefix("/api/displays/"):
                response = try await handleDisplayDelete(req)
            case ("POST", let p) where p.hasPrefix("/api/displays/") && p.hasSuffix("/mode"):
                response = try await handleDisplayModePost(req)
            default:
                throw PlatformError("Unknown endpoint.", status: 404)
            }
            return try .json(response)
        } catch is ReverseControlActive {
            return .error("Another device is already controlling this host.", status: 409, code: "reverse-control")
        } catch let error as PlatformError {
            return .error(error.localizedDescription, status: error.status)
        } catch {
            return .error(error.localizedDescription, status: 500)
        }
    }

    func wakeablePeersPayload(localLANs: [LANInterface]) -> [[String: Any]] {
        guard !localLANs.isEmpty else { return [] }
        let cached = WakeOnLAN.loadCachedPeers()
        guard !cached.isEmpty else { return [] }
        let peersByID = Dictionary(uniqueKeysWithValues: (access?.peers ?? []).map { ($0.ID, $0) })
        return cached.values
            .compactMap { entry -> [String: Any]? in
                let node = peersByID[entry.id]
                guard node?.Online != true else { return nil }
                guard let matched = entry.lan.first(where: {
                    WakeOnLAN.matchesSubnet(interfaces: localLANs, subnet: $0.subnet, ip: $0.ip)
                }) else { return nil }
                var item: [String: Any] = [
                    "id": entry.id,
                    "name": entry.name,
                    "mac": matched.mac,
                    "broadcast": matched.broadcast,
                    "subnet": matched.subnet
                ]
                if let dt = entry.deviceType, !dt.isEmpty { item["deviceType"] = dt }
                if let rawLastSeen = node?.LastSeen, PeerDiscovery.parseRFC3339(rawLastSeen) != nil {
                    item["lastSeen"] = rawLastSeen
                }
                return item
            }
            .insertionSorted {
                let lhs = ($0["name"] as? String) ?? ""
                let rhs = ($1["name"] as? String) ?? ""
                return lhs.localizedStandardCompare(rhs) == .orderedAscending
            }
    }
}
