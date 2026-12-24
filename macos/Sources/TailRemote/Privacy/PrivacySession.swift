import Foundation
import PrivacyCore

struct PrivacyPreferences: Equatable {
    var allowed = true
    var automatic = false
    var lockOnEnd = true
    var style = ShieldStyle.black
    // The separate idle hold survives a throttled or frozen browser.
    var holdWhileLocked = true

    static func read(_ db: UserDefaults = .standard) -> Self {
        Self(allowed: db.object(forKey: "shield.allowed") as? Bool ?? true,
             automatic: db.bool(forKey: "shield.auto"),
             lockOnEnd: db.object(forKey: "shield.lockOnEnd") as? Bool ?? true,
             style: ShieldStyle(rawValue: db.string(forKey: "shield.style") ?? "") ?? .black,
             holdWhileLocked: db.object(forKey: "shield.holdWhileLocked") as? Bool ?? true)
    }

    func save(_ db: UserDefaults = .standard) {
        db.set(allowed, forKey: "shield.allowed")
        db.set(automatic, forKey: "shield.auto")
        db.set(lockOnEnd, forKey: "shield.lockOnEnd")
        db.set(holdWhileLocked, forKey: "shield.holdWhileLocked")
        db.set(style.rawValue, forKey: "shield.style")
    }

    static var picture: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TailRemote", isDirectory: true).appendingPathComponent("Privacy.jpg")
    }
}

/// A login survives cookie rotation. An RTC connection, tab or address alone
/// must never be able to remove another login's protection.
enum PrivacyOwner: Hashable {
    case login(UUID)
    case tailnet(String)
    case legacy(String, String)
}

enum PrivacyIntent: String { case disabled, manual, automatic }

enum PrivacyEndReason {
    case transport, replaced, explicit, accessChanged, emergency

    var allowsReconnect: Bool { self == .transport || self == .accessChanged }
}

struct PrivacySession {
    typealias Instant = ContinuousClock.Instant
    private(set) var live: [String: PrivacyOwner] = [:]
    private(set) var waiting: [PrivacyOwner: Instant] = [:]
    var owners: Set<PrivacyOwner> { Set(live.values).union(waiting.keys) }
    var empty: Bool { live.isEmpty && waiting.isEmpty }

    mutating func connect(_ stream: String, owner: PrivacyOwner) {
        live[stream] = owner
        waiting.removeValue(forKey: owner)
    }

    mutating func disconnect(_ stream: String, now: Instant, grace: Int) {
        guard let owner = live.removeValue(forKey: stream), !live.values.contains(owner), grace > 0 else { return }
        waiting[owner] = now.advanced(by: .seconds(grace))
    }

    mutating func expire(now: Instant, presence: (UUID) -> Presence) {
        for (owner, deadline) in waiting {
            if case .login(let id) = owner {
                switch presence(id) {
                case .ended: waiting.removeValue(forKey: owner); continue
                case .idle(let until):
                    if until > now { waiting[owner] = until }
                    else { waiting.removeValue(forKey: owner) }
                    continue
                case .present: break
                }
            }
            if deadline <= now { waiting.removeValue(forKey: owner) }
        }
    }

    enum Presence { case ended, present, idle(until: Instant) }
    mutating func clearGaps() { waiting.removeAll() }

    func soleOwner(_ stream: String) -> Bool {
        live[stream] != nil && owners.count == 1
    }
}
