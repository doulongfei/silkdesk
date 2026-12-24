import AppKit
import ApplicationServices

/// One independent desktop per screen. A mirrored output shows its mirror source.
public struct ShieldReport: Equatable, Codable, Sendable {
    public let displays: [UInt32]
    public let windows: [UInt32]
    public let event: String

    public init(_ event: String, displays: [UInt32] = [], windows: [UInt32] = []) {
        self.event = event
        self.displays = displays
        self.windows = windows
    }

    public func covers(_ ids: Set<UInt32>) -> Bool {
        event == "ready" && !ids.isEmpty && ids == Set(displays) &&
            ids.count == displays.count && windows.count == ids.count &&
            Set(windows).count == ids.count && !windows.contains(0)
    }

    /// Corroborate the child report with the actual WindowServer list. The Mac
    /// host already has screen recording permission. Never inspect window titles.
    public func onScreen(pid: pid_t) -> Bool {
        guard covers(Self.desktopIDs()),
              let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                      kCGNullWindowID) as? [[String: Any]] else { return false }
        let ids = Set(rows.compactMap { row -> UInt32? in
            guard (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  (row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue == 1,
                  let layer = row[kCGWindowLayer as String] as? NSNumber,
                  layer.intValue >= Int(CGWindowLevelForKey(.screenSaverWindow))
            else { return nil }
            return (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value
        })
        return Set(windows).isSubset(of: ids)
    }

    @MainActor public static func screenID(_ screen: NSScreen) -> UInt32? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    public static func desktopIDs() -> Set<UInt32> {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else { return [] }
        return Set(displays.prefix(Int(count)).filter { CGDisplayMirrorsDisplay($0) == kCGNullDirectDisplay })
    }
}

public enum ShieldStyle: String, CaseIterable, Sendable { case black, notice, picture }

public enum MacScreenLock {
    /// Never treat a request, an inactive session or display sleep as confirmation.
    public static var confirmed: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        return session?["CGSSessionScreenIsLocked"] as? Bool == true
    }

    // macOS has no public synchronous "lock now" API. Resolve the same optional
    // login entry point used by Chromium at runtime. A failed request keeps the
    // guard up. The host can additionally send the system shortcut with AX.
    public static func request() {
        guard !confirmed, let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY) else { return }
        defer { dlclose(handle) }
        guard let address = dlsym(handle, "SACLockScreenImmediate") else { return }
        typealias LockFunction = @convention(c) () -> Int32
        _ = unsafeBitCast(address, to: LockFunction.self)()
    }

    public static func fallback() {
        guard !confirmed, AXIsProcessTrusted() else { return }
        for down in [true, false] {
            let key = CGEvent(keyboardEventSource: nil, virtualKey: 12, keyDown: down)
            key?.flags = [.maskControl, .maskCommand]
            key?.post(tap: .cghidEventTap)
        }
    }
}
