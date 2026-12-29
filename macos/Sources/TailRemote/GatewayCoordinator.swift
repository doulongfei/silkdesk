import Foundation

/// The UI and network observers both serialize changes on HostController's
/// direct configuration queue. A refresh can never overwrite a concurrent
/// connection-code rotation, disable, or explicit network revocation.
@MainActor
final class GatewayCoordinator {
    weak var host: HostController?
    private(set) var server: HostHTTPServer?
    var onChange: (() -> Void)?
    private var certificates = GatewayCertificateManager()
    private var watch: Task<Void, Never>?
    private var debounce: Task<Void, Never>?
    private var epoch = 0
    private var scheduled = false
    private var pending = false
    private var delay: UInt64 = 8
    private var failures = 0
    private var blockedReason: String?
    private var stagedStatus: GatewayStatus?
    private var rotating = false
    var manual: LANHTTPS?
    var lastError: String?
    private(set) var status: GatewayStatus?
    // Include unapproved identities in the UI snapshot only, never in the plan.
    private(set) var discovered = [GatewayAddress]()

    private func scan(_ options: GatewayOptions) -> GatewayPlan {
        discovered = GatewayAddress.discover()
        return GatewayPlan.current(options, discovered: discovered)
    }

    private func publish(_ next: GatewayStatus?, error: String? = nil) {
        status = next
        lastError = error
        GatewayViewModel.ready = next?.plan
        GatewayViewModel.error = error
        GatewayViewModel.sessions = server?.directSessions
        onChange?()
    }

    func networkChanged(wake: Bool = false) {
        guard GatewayViewModel.usingGateway, server != nil else { return }
        debounce?.cancel()
        debounce = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: wake ? 300_000_000 : 1_000_000_000) } catch { return }
            self?.schedule()
        }
    }

    private func schedule() {
        guard let host, server != nil, GatewayViewModel.usingGateway else { return }
        if scheduled { pending = true; return }
        scheduled = true
        host.performGatewayChange { [weak self] in
            guard let self else { return }
            defer {
                self.scheduled = false
                if self.pending { self.pending = false; self.networkChanged() }
            }
            guard let options = GatewayOptions.saved, let server = self.server else { return }
            do { try await self.refresh(options, server: server) }
            catch { self.record(error) }
        }
    }

    private func observe() {
        epoch += 1
        watch?.cancel()
        debounce?.cancel()
        guard GatewayViewModel.usingGateway, server != nil else { return }
        let revision = epoch
        watch = Task { [weak self] in
            while let self, revision == self.epoch {
                do { try await Task.sleep(nanoseconds: self.delay * 1_000_000_000) } catch { return }
                guard revision == self.epoch else { return }
                self.schedule()
            }
        }
    }

    private func record(_ error: Error) {
        failures = min(5, failures + 1)
        // A VPN-only Mac can miss a secondary interface notification. Keep
        // checking local discovery even after a long offline interval.
        let waiting = GatewayFault.code(error.localizedDescription) == "no-network"
        delay = waiting ? 5 : min(60, UInt64(2 << failures))
        publish(nil, error: blockedReason ?? error.localizedDescription)
    }

    func sync(_ server: HostHTTPServer, enabled: Bool) async {
        self.server = enabled ? server : nil
        server.directSessions.onRedeem = enabled ? onChange : nil
        defer { observe() }
        guard enabled else {
            manual = nil
            discovered = []
            publish(nil)
            await certificates.lock()
            return
        }
        blockedReason = nil
        do {
            if let options = GatewayOptions.saved {
                try await server.configureHTTPS(nil)
                manual = nil
                try await refresh(options, server: server)
            } else if GatewayViewModel.usingGateway {
                await server.stopGateway()
                host?.media.endDirectViewers()
                throw LANHTTPS.Failure("Reconfigure LAN HTTPS")
            } else {
                try await restoreLegacy(server)
            }
        } catch { record(error) }
    }

    private func restoreLegacy(_ server: HostHTTPServer) async throws {
        await server.restoreLegacyAccess()
        await certificates.lock()
        host?.enforceDirectAccess(nil, manager: server.directSessions)
        manual = nil
        if let saved = LANHTTPS.saved {
            try await server.configureHTTPS(saved)
            manual = saved
        }
        publish(nil)
    }

    private func restrict(_ plan: GatewayPlan, server: HostHTTPServer) async {
        if let ready = GatewayViewModel.ready {
            let retained = ready.stillReady(for: plan)
            if retained != ready {
                GatewayViewModel.ready = retained
                onChange?()
            }
        }
        await server.restrictGateway(plan)
    }

    private func refresh(_ options: GatewayOptions, server: HostHTTPServer,
                         createKey: Bool = false, interactive: Bool = false) async throws {
        let plan = scan(options)
        // Expired sessions and revoked addresses are pruned independently of
        // helper health. A port conflict must not invalidate unrelated users.
        await restrict(plan, server: server)
        host?.enforceDirectAccess(plan, manager: server.directSessions)
        guard !plan.addresses.isEmpty else {
            await server.stopGateway()
            if interactive && !createKey && !rotating {
                // An explicit revocation may leave only offline networks.
                publish(nil, error: "No approved interface · 未匹配到已授权网络")
                return
            }
            throw LANHTTPS.Failure("No approved interface · 未匹配到已授权网络")
        }
        if let blockedReason { throw LANHTTPS.Failure(blockedReason) }
        let vault: GatewayVault
        do { vault = try await certificates.unlock(options.identity, createKey: createKey, interactive: interactive) }
        catch {
            blockedReason = error.localizedDescription
            await server.stopGateway(preserveSessions: true)
            throw error
        }
        let binary = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/SilkDeskGateway")
        do {
            let result = try await server.updateGateway(plan, vault: vault, binary: binary)
            try await certificates.pin(result.root, id: options.identity, backup: result.backup)
            let current = scan(options)
            guard current == plan else {
                await restrict(current, server: server)
                host?.enforceDirectAccess(current, manager: server.directSessions)
                networkChanged()
                throw LANHTTPS.Failure("Network changed · 正在重新检测网络")
            }
            failures = 0
            let missing = GatewayVPNEndpoint.rows(saved: options, current: discovered).contains {
                !$0.history.isEmpty && $0.live == nil
            }
            delay = result.issues.isEmpty && !missing ? 15 : 5
            if rotating {
                guard result.plan.addresses == plan.addresses, result.issues.isEmpty else {
                    throw LANHTTPS.Failure("Not all addresses passed TLS checks · 部分地址未通过 TLS 校验")
                }
                stagedStatus = result
            } else {
                publish(result)
            }
        } catch {
            if GatewayFault.blocksRetry(error.localizedDescription) {
                blockedReason = error.localizedDescription
                await server.stopGateway(preserveSessions: true)
            }
            throw error
        }
    }

    func verify(_ identity: UUID, interactive: Bool = false) async -> VaultReport {
        await certificates.verify(identity, interactive: interactive)
    }

    func restart(restore: UUID? = nil, interactive: Bool = true,
                 completion: (@MainActor (Bool) -> Void)? = nil) {
        guard let host else { completion?(false); return }
        host.performGatewayChange { [weak self] in
            guard let self, let server = self.server, let options = GatewayOptions.saved,
                  restore == nil || restore == options.identity else { completion?(false); return }
            // A one-time Keychain approval remains valid in this process. A
            // failed decryption can instead indicate that the key was restored.
            if restore == nil && GatewayFault.code(self.blockedReason) == "root-decryption" {
                await self.certificates.lock()
            }
            self.blockedReason = nil
            self.publish(nil)
            await server.stopGateway(preserveSessions: true)
            do {
                if restore != nil {
                    let report = await self.certificates.verify(options.identity, restore: true, interactive: interactive)
                    guard report.error.isEmpty else {
                        self.blockedReason = report.error
                        throw LANHTTPS.Failure(report.error)
                    }
                }
                try await self.refresh(options, server: server, interactive: interactive)
                completion?(true)
            } catch {
                self.record(error)
                completion?(false)
            }
        }
    }

    func apply(_ candidate: GatewayOptions?, completion: @escaping @MainActor (Error?) -> Void) {
        guard let host else { completion(CancellationError()); return }
        host.performGatewayChange { [weak self] in
            guard let self, let server = self.server, host.directConfig.enabled else {
                completion(CancellationError())
                return
            }
            let config = host.directConfig
            guard candidate?.port != config.port else {
                completion(LANHTTPS.Failure("HTTP and HTTPS need separate ports · HTTP 与 HTTPS 端口必须不同"))
                return
            }
            if config.protectedCode && candidate?.only != true {
                completion(LANHTTPS.Failure("Switch to a legacy random code first · 请先将授权码切换为兼容模式随机码"))
                return
            }
            let previous = GatewayOptions.saved
            // A confirmation sheet or another operation may have held the
            // queue. Check again before committing any removal of old keys.
            if let candidate {
                let required = candidate.requiredLiveTunnels(replacing: previous)
                if !required.isEmpty && !required.isSubset(of: GatewayPlan.current(candidate).addresses.map(\.network)) {
                    completion(LANHTTPS.Failure("VPN changed. Reopen Networks. · VPN 已变化，请重新打开管理网络核对。"))
                    return
                }
            }
            let fallback = GatewayNetworkPolicy.rollback(from: previous, to: candidate)
            self.blockedReason = nil
            self.rotating = previous != nil && candidate != nil && previous?.identity != candidate?.identity
            let previousCertificates = self.certificates
            if self.rotating {
                // Keep the last authorized vault alive until the rotation commits.
                self.certificates = GatewayCertificateManager()
                await server.stageIdentity(candidate?.identity)
            }
            do {
                // Commit restrictions first so a crash cannot restore revoked access.
                if fallback != previous { try GatewayOptions.save(fallback) }
                await server.stageHTTP(fallback)
                try await self.configure(candidate, server: server, direct: config,
                                         createKey: previous?.identity != candidate?.identity, interactive: true)
                try GatewayOptions.save(candidate)
                if self.rotating {
                    await server.stageIdentity(nil)
                    self.publish(self.stagedStatus)
                    self.stagedStatus = nil
                    self.rotating = false
                }
                await server.stageHTTP(nil)
                self.observe()
                self.onChange?()
                completion(nil)
            } catch {
                let cause = error
                if self.rotating {
                    await server.stopGateway(preserveSessions: true)
                    await server.stageIdentity(nil)
                    self.stagedStatus = nil
                    self.rotating = false
                    self.certificates = previousCertificates
                }
                do {
                    if fallback != candidate {
                        self.blockedReason = nil
                        try await self.configure(fallback, server: server, direct: config)
                    } else {
                        self.record(cause)
                    }
                } catch { self.record(error) }
                await server.stageHTTP(nil)
                self.observe()
                self.onChange?()
                completion(cause)
            }
        }
    }

    private func configure(_ options: GatewayOptions?, server: HostHTTPServer, direct: DirectNetworkConfig,
                           createKey: Bool = false, interactive: Bool = false) async throws {
        if let options {
            let plan = scan(options)
            await restrict(plan, server: server)
            host?.enforceDirectAccess(plan, manager: server.directSessions)
            try await server.configureDirect(direct, httpEnabled: !options.only, useGateway: true)
            try await server.configureHTTPS(nil)
            manual = nil
            try await refresh(options, server: server, createKey: createKey, interactive: interactive)
        } else {
            // Keep gatewaySelected set until manual TLS and its credentials
            // are ready. A failed restore must never expose legacy HTTP.
            if LANHTTPS.saved?.port == direct.port {
                throw LANHTTPS.Failure("Change the HTTP port before restoring manual HTTPS.")
            }
            try await restoreLegacy(server)
            try await server.configureDirect(direct)
        }
    }
}
