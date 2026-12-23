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

    private static let screenPromptedKey = "TailRemote.screenPermissionPrompted"
    private static let controlPromptedKey = "TailRemote.controlPermissionPrompted"

    @MainActor static func request(_ name: String) -> Bool {
        defer { PlatformStatusCache.shared.invalidate() }
        switch name {
        case "screen":
            if CGPreflightScreenCaptureAccess() { return true }
            if !UserDefaults.standard.bool(forKey: screenPromptedKey) {
                UserDefaults.standard.set(true, forKey: screenPromptedKey)
                return CGRequestScreenCaptureAccess()
            }
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
            return false
        case "control":
            if AXIsProcessTrusted() { return true }
            if !UserDefaults.standard.bool(forKey: controlPromptedKey) {
                UserDefaults.standard.set(true, forKey: controlPromptedKey)
                return AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
            }
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
            return false
        default:
            return false
        }
    }
}
