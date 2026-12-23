import Foundation

enum DirectTransport: Sendable { case http, manualTLS, gateway }

struct DirectAccess: Sendable, Equatable {
    let transport: DirectTransport
    let address: String
    let network: String
    let identity: UUID?
    let authID: UUID?

    func canContinue(plan: GatewayPlan?, validIDs: Set<UUID>) -> Bool {
        guard allowed(by: plan) else { return false }
        if let authID { return validIDs.contains(authID) }
        return identity == nil
    }

    func allowed(by plan: GatewayPlan?) -> Bool {
        guard let plan else { return identity == nil }
        guard identity == plan.options.identity, transport != .manualTLS,
              transport != .http || !plan.options.only else { return false }
        return plan.addresses.contains { $0.ip == address && $0.network == network }
    }
}

// Owned by the Swift application. The sendable lock protects synchronous
// AppKit link generation and atomic HTTP redemption, including concurrent scans.
final class DirectSessionManager: @unchecked Sendable {
    private struct Session {
        let id: UUID
        let access: DirectAccess
        let peer: String
        let expiry: Date
        var activity: ContinuousClock.Instant
    }
    private struct Invite { let value: String; let expiry: Date; let access: DirectAccess; let origin: String }
    @MainActor var onRedeem: (() -> Void)?
    private let lock = NSLock()
    private var policy = IdlePolicy()
    private let clock: @Sendable () -> ContinuousClock.Instant
    init(clock: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.clock = clock
    }

    func configure(_ settings: IdlePolicy) {
        lock.withLock {
            expire()
            policy = settings
            expire()
        }
    }

    private func remaining(_ entry: Session) -> Int {
        let age = entry.activity.duration(to: clock()).components.seconds
        let absolute = Int(ceil(entry.expiry.timeIntervalSinceNow))
        return policy.minutes == 0 ? absolute : min(absolute, policy.minutes * 60 - Int(age))
    }

    private func expire() {
        sessions = sessions.filter { remaining($0.value) > 0 }
    }

    func lease(_ id: UUID) -> (seconds: Int, warn: Bool)? {
        lock.withLock {
            guard let entry = sessions.values.first(where: { $0.id == id }), remaining(entry) > 0 else { return nil }
            return (remaining(entry), policy.warn)
        }
    }

    // No polling or stream heartbeat may extend the deadline. Check before
    // touching the clock to prevent late input from reviving expired access.
    func activity(_ id: UUID) -> Bool {
        lock.withLock {
            guard let key = sessions.first(where: { $0.value.id == id })?.key,
                  var entry = sessions[key], remaining(entry) > 0 else { return false }
            entry.activity = clock()
            sessions[key] = entry
            return true
        }
    }

    func revoke(_ id: UUID) {
        lock.withLock { sessions = sessions.filter { $0.value.id != id } }
    }

    func invitationExpiry(_ token: String) -> Date? {
        lock.withLock { invites.values.first { $0.value == token }?.expiry }
    }

    func renewQR(_ origin: String) {
        lock.withLock { _ = invites.removeValue(forKey: origin) }
    }

    private var sessions: [String: Session] = [:]
    private var invites: [String: Invite] = [:]
    private var copies: [Invite] = []

    func reset() {
        lock.withLock { sessions.removeAll(); invites.removeAll(); copies.removeAll() }
    }

    func reconcile(_ plan: GatewayPlan?) {
        lock.withLock {
            sessions = sessions.filter { $0.value.expiry > Date() && $0.value.access.allowed(by: plan) }
            let urls = Set(plan?.urls ?? [])
            let now = Date()
            func valid(_ item: Invite) -> Bool {
                urls.contains(item.origin) && item.expiry > now && item.access.allowed(by: plan)
            }
            invites = invites.filter { valid($0.value) }
            copies = copies.filter(valid)
        }
    }

    func create(access: DirectAccess, peer: String) -> String? {
        lock.withLock {
            let key = LocalKeyStore.generateKey()
            guard !key.isEmpty else { return nil }
            if sessions.count >= 256, let oldest = sessions.min(by: { $0.value.expiry < $1.value.expiry }) {
                sessions.removeValue(forKey: oldest.key)
            }
            sessions[key] = Session(id: UUID(), access: access, peer: peer, expiry: Date().addingTimeInterval(86400), activity: clock())
            return key
        }
    }

    func authenticated(_ cookie: String, access: DirectAccess, peer: String) -> DirectAccess? {
        lock.withLock {
            guard let entry = sessions[cookie], remaining(entry) > 0, entry.peer == peer,
                  entry.access == access else { return nil }
            return DirectAccess(transport: access.transport, address: access.address, network: access.network,
                                identity: access.identity, authID: entry.id)
        }
    }

    func validIDs() -> Set<UUID> {
        lock.withLock { expire(); return Set(sessions.values.map(\.id)) }
    }

    func invitation(for origin: String, access: DirectAccess, copy: Bool = false, now: Date = Date()) -> String? {
        lock.withLock {
            if !copy, let current = invites[origin], current.access == access, current.expiry > now {
                return current.value
            }
            let value = LocalKeyStore.generateKey()
            guard !value.isEmpty else { return nil }
            let item = Invite(value: value, expiry: now.addingTimeInterval(120), access: access, origin: origin)
            if copy {
                if copies.count >= 64 { copies.removeFirst() }
                copies.append(item)
            } else {
                invites[origin] = item
            }
            return value
        }
    }

    func redeem(_ candidate: String, origin: String, access: DirectAccess, now: Date = Date()) -> Bool {
        lock.withLock {
            func matches(_ item: Invite) -> Bool {
                item.origin == origin && item.access == access && item.expiry > now &&
                    DirectNetworkConfig.constantTimeEqual(candidate, item.value)
            }
            if let index = copies.firstIndex(where: matches) {
                copies.remove(at: index)
                return true
            }
            guard let item = invites[origin], matches(item) else { return false }
            invites.removeValue(forKey: origin)
            Task { @MainActor [weak self] in self?.onRedeem?() }
            return true
        }
    }
}
