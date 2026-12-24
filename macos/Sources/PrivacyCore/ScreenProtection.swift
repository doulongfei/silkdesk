import AppKit
import ApplicationServices

/// One independent desktop per screen. A mirrored output shows its mirror source.
public struct ShieldReport: Equatable, Codable, Sendable {
    public let displays: [UInt32]
    public let windows: [UInt32]
    public let event: String
    public let revision: UInt64
    public let scales: [CGFloat]

    public init(_ event: String, displays: [UInt32] = [], windows: [UInt32] = [],
                revision: UInt64 = 0, scales: [CGFloat] = []) {
        self.revision = revision
        self.scales = scales
        self.event = event
        self.displays = displays
        self.windows = windows
    }

    public func covers(_ ids: Set<UInt32>) -> Bool {
        event == "ready" && !ids.isEmpty && ids == Set(displays) &&
            ids.count == displays.count && windows.count == ids.count &&
            Set(windows).count == ids.count && !windows.contains(0)
    }

    /// Both CGDisplayBounds and kCGWindowBounds use global, top-left
    /// coordinates, unlike NSScreen.frame. Never multiply one by the Retina scale.
    public func verifiedDisplays(desktops: [UInt32: CGRect], visible: [UInt32: CGRect]) -> Set<UInt32> {
        guard event == "ready", displays.count == windows.count,
              Set(displays).count == displays.count, Set(windows).count == windows.count,
              !windows.contains(0) else { return [] }
        return Set(zip(displays, windows).compactMap { id, window in
            guard let target = desktops[id], !target.isEmpty, !target.isInfinite,
                  visible[window] == target else { return nil }
            return id
        })
    }

    public static func desktopBounds() -> [UInt32: CGRect] {
        Dictionary(uniqueKeysWithValues: desktopIDs().map { ($0, CGDisplayBounds($0)) })
    }

    public func verifiedDisplays(pid: pid_t, desktops: [UInt32: CGRect]) -> Set<UInt32> {
        guard let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                     kCGNullWindowID) as? [[String: Any]] else { return [] }
        var visible: [UInt32: CGRect] = [:]
        for row in rows {
            guard (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  (row[kCGWindowAlpha as String] as? NSNumber)?.doubleValue == 1,
                  let layer = row[kCGWindowLayer as String] as? NSNumber,
                  layer.intValue >= Int(CGWindowLevelForKey(.screenSaverWindow)),
                  let id = (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { continue }
            visible[id] = frame
        }
        guard Self.desktopBounds() == desktops else { return [] }
        return verifiedDisplays(desktops: desktops, visible: visible)
    }

    public func onScreen(pid: pid_t) -> Bool {
        let desktops = Self.desktopBounds()
        return covers(Set(desktops.keys)) && verifiedDisplays(pid: pid, desktops: desktops).count == desktops.count
    }

    @MainActor public static func screenID(_ screen: NSScreen) -> UInt32? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    public static func captureTarget(current: UInt32, main: UInt32, active: Set<UInt32>) -> UInt32? {
        if active.contains(current) { return current }
        return active.contains(main) ? main : active.min()
    }

    public static func desktopIDs() -> Set<UInt32> {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        let capacity = count + 1
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(capacity))
        var checked: UInt32 = 0
        guard CGGetActiveDisplayList(capacity, &displays, &count) == .success, count < capacity,
              CGGetActiveDisplayList(0, nil, &checked) == .success, count == checked else { return [] }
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
