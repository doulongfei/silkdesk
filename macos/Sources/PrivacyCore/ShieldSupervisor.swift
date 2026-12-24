import Foundation
import Darwin

/// Uptime excludes system sleep. A blocked main run loop must not be able to
/// keep its peer alive merely by accumulating old messages in a pipe.
public struct ShieldSupervisor {
    public enum Health { case live, stale, lost }
    public static var uptime: UInt64 { DispatchTime.now().uptimeNanoseconds }
    public private(set) var last: UInt64
    public init(now: UInt64 = uptime) { last = now }

    @discardableResult
    public mutating func receive(_ stamp: UInt64, now: UInt64 = uptime) -> Bool {
        guard stamp >= last, stamp <= now, now - stamp < 6_000_000_000 else { return false }
        last = stamp
        return true
    }

    public func health(now: UInt64 = uptime) -> Health {
        let age = now >= last ? now - last : 0
        if age >= 10_000_000_000 { return .lost }
        return age >= 6_000_000_000 ? .stale : .live
    }

    public static func nonblocking(_ handle: FileHandle) -> Bool {
        let fd = handle.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        return flags >= 0 && fcntl(fd, F_SETNOSIGPIPE, 1) != -1 &&
            fcntl(fd, F_SETFL, flags | O_NONBLOCK) != -1
    }
}

public struct ShieldNotice: Codable, Sendable {
    public let stamp: UInt64
    public let report: ShieldReport
    public init(_ report: ShieldReport) {
        self.stamp = ShieldSupervisor.uptime
        self.report = report
    }
}

/// Shared by the owner and its helper. A request or a fallback alone never
/// constitutes confirmation. A late positive result still ends recovery.
public struct MacLockCoordinator {
    public enum Step { case wait, fallback, confirmed, unconfirmed }
    private var triedFallback = false
    public init() {}
    public mutating func step(elapsed: Duration, confirmed: Bool) -> Step {
        if confirmed { return .confirmed }
        if !triedFallback && elapsed >= .seconds(1) {
            triedFallback = true
            return .fallback
        }
        return elapsed >= .seconds(5) ? .unconfirmed : .wait
    }

    @MainActor public static func requestAndVerify() async -> Bool {
        var attempt = MacLockCoordinator()
        let start = ContinuousClock.now
        MacScreenLock.request()
        while !Task.isCancelled {
            switch attempt.step(elapsed: start.duration(to: .now), confirmed: MacScreenLock.confirmed) {
            case .confirmed: return true
            case .unconfirmed: return false
            case .fallback: MacScreenLock.fallback()
            case .wait: break
            }
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return false }
        }
        return false
    }
}
