import Foundation
import Security
import ServiceManagement

enum GatewayFault {
    static let persistent: Set<String> = [
        "missing-root", "incomplete-root", "root-io", "root-decryption", "invalid-pair",
        "invalid-root", "root-time", "changed-root", "storage", "invalid-pin",
        "key-file-missing", "key-file-invalid", "key-file-permissions", "key-file-io",
        "keychain-missing", "keychain-pending", "keychain-locked", "keychain-denied", "keychain-error", "keychain-invalid",
        "backup-invalid", "backup-absent", "backup-unreadable"
    ]

    // Never forward arbitrary filesystem or process errors through diagnostics.
    static func code(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "none" }
        let prefix = "SilkDeskGateway · "
        let value = raw.hasPrefix(prefix) ? String(raw.dropFirst(prefix.count)) : raw
        if persistent.contains(value) || ["addresses", "bind", "reload", "listener-or-key",
           "certificate", "backend", "tls-check", "tls-handshake", "tls-identity", "interface", "self-connect", "helper-error", "configuration"].contains(value) { return value }
        if value == "Root identity changed" { return "changed-root" }
        if value.hasPrefix("No approved interface") { return "no-network" }
        if value.hasPrefix("Network changed") { return "network-changed" }
        if value.hasPrefix("Reconfigure LAN HTTPS") { return "configuration" }
        return "gateway-error"
    }

    static func blocksRetry(_ raw: String) -> Bool { persistent.contains(code(raw)) }

    static func advice(_ code: String) -> String {
        switch code {
        case "missing-root", "incomplete-root", "root-decryption", "invalid-pair", "invalid-root": return "verify-backup"
        case "key-file-missing", "key-file-invalid": return "restore-key-file"
        case "key-file-permissions", "key-file-io": return "check-key-file"
        case "keychain-pending", "keychain-locked", "keychain-denied", "keychain-error": return "unlock-keychain"
        case "keychain-invalid", "keychain-missing": return "restore-keychain"
        case "root-time": return "check-clock-expiry"
        case "root-io", "storage", "backup-unreadable": return "check-storage"
        case "configuration", "no-network", "addresses": return "review-networks"
        case "bind": return "check-port"
        case "interface", "self-connect": return "review-networks"
        case "backend": return "check-backend"
        case "none": return "none"
        default: return "review-certificate"
        }
    }
}

@MainActor
enum MacHealth {
    static func recordBuild(_ build: String, defaults: UserDefaults = .standard) {
        guard !build.isEmpty else { return }
        let old = defaults.string(forKey: "host.lastBuild")
        guard old != build else { return }
        if let old { defaults.set(old, forKey: "host.previousBuild") }
        defaults.set(build, forKey: "host.lastBuild")
    }

    private static func buildName(_ key: String) -> String {
        guard let value = UserDefaults.standard.string(forKey: key), value.count <= 32,
              value.allSatisfy({ $0.isNumber || $0 == "." }) else { return "unknown" }
        return value
    }

    private static let signing: String = {
        var code: SecCode?
        var executable: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &executable) == errSecSuccess, let executable,
              SecCodeCopySigningInformation(executable, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let details = info as? [String: Any] else { return "unknown" }
        if details[kSecCodeInfoTeamIdentifier as String] != nil { return "team" }
        if let flags = details[kSecCodeInfoFlags as String] as? NSNumber, flags.intValue & 2 != 0 { return "adhoc" }
        return "no-team"
    }()

    static func permissions() -> [String: String] {
        let flags = PlatformPermissions.snapshot(login: SMAppService.mainApp.status,
                                                 daemon: PrivilegedDaemonService.service.status)
        return ["screen": flags.screen ? "allowed" : "required",
                "control": flags.control ? "allowed" : "required",
                "launchAtLogin": HubViewModel.serviceStatusName(flags.login),
                "remoteUnlock": HubViewModel.serviceStatusName(flags.daemon)]
    }

    static func build() -> [String: String] {
        ["build": buildName("host.lastBuild"), "previousBuild": buildName("host.previousBuild"),
         "signing": signing, "inApplications": Bundle.main.bundlePath.hasPrefix("/Applications/") ? "true" : "false"]
    }
}

extension HostController {
    func diagnosticPayload(_ req: HostRequest) async throws -> [String: String] {
        guard req.local && !req.direct else { throw PlatformError("Local access required.", status: 403) }
        if req.path == "/api/permissions" { return MacHealth.permissions() }
        var result: [String: String] = [:]
        if req.path == "/api/doctor" {
            result = MacHealth.permissions().merging(MacHealth.build()) { a, _ in a }
            result.merge(ServiceContinuity.diagnostics(version: Product.release)) { current, _ in current }
            result["direct"] = directConfig.enabled ? "enabled" : "disabled"
            result["directPort"] = String(directConfig.port)
        }
        let gateway = lanMenu?.coordinator
        if req.path == "/api/https/restart" {
            guard let gateway, gateway.server != nil, GatewayOptions.saved != nil else {
                throw PlatformError("Enable LAN HTTPS first.", status: 409)
            }
            let ok: Bool = await withCheckedContinuation { cont in
                gateway.restart(interactive: false) { cont.resume(returning: $0) }
            }
            result["restart"] = ok ? "ok" : "failed"
        }
        guard let options = GatewayOptions.saved else {
            result["https"] = GatewayViewModel.usingGateway ? "invalid-config" : (LANHTTPS.saved == nil ? "off" : "manual")
            return result
        }
        let state = gateway?.status
        result["https"] = options.only ? "only" : "dual"
        result["httpsPort"] = String(options.port)
        result["approvedNetworks"] = String(options.networks.count + options.tunnelKeys.count)
        result["approvedVPN"] = String(options.tunnelKeys.count)
        result["delegatedVPN"] = String(options.delegatedVPN?.count ?? 0)
        result["vpnMediaUDP"] = options.mediaPorts.text
        result["readyVPN"] = String(state?.plan.addresses.filter(\.isVPN).count ?? 0)
        result["readyAddresses"] = String(state?.plan.addresses.count ?? 0)
        result["failedAddresses"] = String(state?.issues.count ?? 0)
        result["service"] = !directConfig.enabled ? "disabled" : (state == nil ? "offline" : "ready")
        let fault = GatewayFault.code(gateway?.lastError)
        result["serviceError"] = fault
        result["action"] = GatewayFault.advice(fault)
        result["backup"] = state?.backup ?? "unknown"
        result["expiresUTC"] = state?.expires ?? "unknown"
        result["pin"] = UserDefaults.standard.data(forKey: GatewayVault.pinKey(options.identity))?.count == 32 ? "present" : "missing"
        if req.path == "/api/https/verify" || req.path == "/api/doctor", let gateway {
            let report = await gateway.verify(options.identity)
            result["verify"] = report.error.isEmpty ? "ok" : GatewayFault.code(report.error)
            result["backup"] = report.backup
            if !report.error.isEmpty {
                result["action"] = GatewayFault.advice(GatewayFault.code(report.error))
            } else if report.backup != "ready" && fault == "none" {
                result["action"] = "review-backup"
            }
        }
        return result
    }
}
