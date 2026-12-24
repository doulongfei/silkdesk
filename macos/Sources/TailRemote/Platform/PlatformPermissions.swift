import AppKit
import ApplicationServices
import ServiceManagement

enum ServiceChange: Equatable {
    case unchanged, approval, apply

    static func plan(_ status: SMAppService.Status, enable: Bool) -> Self {
        if enable && status == .requiresApproval { return .approval }
        if enable && status == .enabled { return .unchanged }
        if !enable && (status == .notRegistered || status == .notFound) { return .unchanged }
        return .apply
    }
}

enum PlatformPermissions {
    struct Snapshot {
        let screen, control: Bool
        let login, daemon: SMAppService.Status
    }

    static func snapshot(login: SMAppService.Status, daemon: SMAppService.Status) -> Snapshot {
        let access = status()
        return Snapshot(screen: access["screen"] == true, control: access["control"] == true,
                        login: login, daemon: daemon)
    }

    static func status() -> [String: Bool] {
        ["screen": CGPreflightScreenCaptureAccess(), "control": AXIsProcessTrusted()]
    }

    // Reconnect and capture recovery are never permission-request paths.
    static func requireScreenAccess() throws {
        guard CGPreflightScreenCaptureAccess() else {
            throw MediaError("Enable Screen Recording in TailRemote on the Mac before connecting.")
        }
    }

    @MainActor static func request(_ kind: MacPermission, history: PermissionHistory, retry: Bool = false) {
        defer { PlatformStatusCache.shared.invalidate() }
        let granted = kind == .screen ? CGPreflightScreenCaptureAccess() : AXIsProcessTrusted()
        switch history.action(kind, granted: granted, retry: retry) {
        case .none: return
        case .settings: NSWorkspace.shared.open(kind.settings)
        case .request:
            switch kind {
            case .screen: _ = CGRequestScreenCaptureAccess()
            case .control:
                let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                _ = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
            }
        }
    }
}
