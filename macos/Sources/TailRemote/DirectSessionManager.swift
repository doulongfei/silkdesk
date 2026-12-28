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
        return plan.addresses.contains { $0.ip == address && $0.scope == network && (transport != .http || !$0.isVPN) }
    }
}

// Owned by the Swift application. The sendable lock protects synchronous
// AppKit link generation and atomic HTTP redemption, including concurrent scans.
final class DirectSessionManager: @unchecked Sendable {
    private typealias Instant = ContinuousClock.Instant
    private struct Session {
        let managementID = UUID()
        var id: UUID
        // Correlate a lost HTTP response. This marker never authenticates a request.
        var unlockAttempt: String?
        let access: DirectAccess
        let peer: String
        let device: String
        let kind: LoginKind
        let grant: TemporaryCodeManager.Grant?
        let expiry: Instant
        var activity: Instant
        var seen: Instant
        var locked = false
        var suspendTransfers = false
        var intent: PrivacyIntent = .disabled
        var lockedAt: Instant?
        var privacyDeadline: Instant?

        mutating func lock(at now: Instant) {
            guard !locked else { return }
            locked = true
            unlockAttempt = nil
            lockedAt = now
            // Preserve an existing network gap, including one before first RTC.
            // Closing a live login for idle lock is not a network outage.
            streams.removeAll()
        }
        var streams = Set<UUID>()
        var disconnected: Instant?
    }
    private var temporary = TemporaryCodeManager()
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

    private func seconds(until end: Instant, now: Instant) -> Int {
        let left = now.duration(to: end).components
        return max(0, Int(left.seconds) + (left.attoseconds > 0 ? 1 : 0))
    }

    private func remaining(_ entry: Session, now: Instant) -> Int {
        let end = policy.minutes == 0 ? entry.expiry :
            min(entry.expiry, entry.activity.advanced(by: .seconds(policy.minutes * 60)))
        return seconds(until: end, now: now)
    }

    // Heartbeats maintain presence only. Idle time, invitation/code validity
    // and the hard expiry are independent and checked before any renewal.
    private func guestDeadline(_ entry: Session) -> Instant {
        let base = min(entry.seen, entry.disconnected ?? entry.seen)
        return base.advanced(by: .seconds(policy.grace))
    }

    // A login can have multiple tabs and overlapping peers during renegotiation.
    // Only the last stream closing starts a media gap. HTTP polling cannot erase it.
    @discardableResult
    func media(_ id: UUID, stream: UUID, connected: Bool) -> Bool {
        lock.withLock {
            expire()
            guard let key = sessions.first(where: { $0.value.id == id })?.key,
                  var entry = sessions[key] else { return false }
            if connected {
                guard !entry.locked else { return false }
                entry.privacyDeadline = nil
                entry.streams.insert(stream)
                entry.disconnected = nil
            } else if entry.streams.remove(stream) != nil && entry.streams.isEmpty {
                let now = clock()
                entry.disconnected = now
                if entry.intent != .disabled {
                    entry.privacyDeadline = now.advanced(by: .seconds(policy.grace))
                }
            }
            sessions[key] = entry
            return true
        }
    }

    private func expire() {
        let now = clock()
        if let pending = temporary.pending, pending.grant.deadline <= now { temporary.clear() }
        for key in Array(sessions.keys) {
            guard let entry = sessions[key] else { continue }
            if entry.expiry <= now || (entry.kind != .fixed && guestDeadline(entry) <= now) {
                sessions.removeValue(forKey: key)
            } else if !entry.locked && (remaining(entry, now: now) == 0 ||
                        (entry.privacyDeadline.map { $0 <= now } ?? false)) {
                sessions[key]?.lock(at: now)
            }
        }
    }

    func lease(_ id: UUID) -> (seconds: Int, warn: Bool, kind: LoginKind, absolute: Int, grace: Int, recovery: Int, streaming: Bool)? {
        lock.withLock {
            expire()
            guard let entry = sessions.values.first(where: { $0.id == id }), !entry.locked else { return nil }
            let left = remaining(entry, now: clock())
            let now = clock()
            let absolute = seconds(until: entry.expiry, now: now)
            let grace = entry.kind == .fixed && entry.intent == .disabled ? 0 : policy.grace
            var recovery = entry.kind == .fixed ? left : min(left, seconds(until: guestDeadline(entry), now: now))
            if entry.intent != .disabled {
                recovery = min(recovery, entry.privacyDeadline.map { seconds(until: $0, now: now) } ?? grace)
            }
            guard recovery > 0 else { return nil }
            return (left, policy.warn, entry.kind, absolute, grace, recovery, !entry.streams.isEmpty)
        }
    }

    // A transfer is scoped to one login, not to a display or to the rotating
    // cookie. Looking it up never advances either presence or idle activity.
    struct TransferAccess: Sendable {
        let owner: UUID
        let auth: UUID
        let locked: Bool
        let suspended: Bool
    }

    func transferAccess(auth: UUID? = nil, owner: UUID? = nil) -> TransferAccess? {
        lock.withLock {
            expire()
            guard auth != nil || owner != nil,
                  let s = sessions.values.first(where: {
                      (auth == nil || $0.id == auth) && (owner == nil || $0.managementID == owner)
                  }), !s.locked || s.kind != .invitation else { return nil }
            return TransferAccess(owner: s.managementID, auth: s.id, locked: s.locked,
                                  suspended: s.locked && (s.suspendTransfers || s.kind != .fixed))
        }
    }

    func privacyOwner(_ id: UUID) -> PrivacyOwner? {
        lock.withLock {
            expire()
            guard let entry = sessions.values.first(where: { $0.id == id }), !entry.locked else { return nil }
            return .login(entry.managementID)
        }
    }

    var reconnectGrace: Int { lock.withLock { policy.grace } }

    func setPrivacyIntent(_ intent: PrivacyIntent, for owners: Set<PrivacyOwner>) {
        lock.withLock {
            expire()
            for key in Array(sessions.keys) {
                guard var entry = sessions[key], owners.contains(.login(entry.managementID)) else { continue }
                entry.intent = intent
                if intent == .disabled { entry.privacyDeadline = nil }
                else if let gap = entry.disconnected, entry.privacyDeadline == nil {
                    entry.privacyDeadline = gap.advanced(by: .seconds(policy.grace))
                }
                sessions[key] = entry
            }
        }
    }

    func privacyIntent(for owner: PrivacyOwner) -> PrivacyIntent {
        guard case .login(let id) = owner else { return .disabled }
        return lock.withLock {
            expire()
            return sessions.values.first(where: { $0.managementID == id })?.intent ?? .disabled
        }
    }

    // Read-only. A privacy status check must never extend a lease or the idle timer.
    func privacyPresence(_ managementID: UUID, holdWhileLocked: Bool = true) -> PrivacySession.Presence {
        lock.withLock {
            expire()
            guard let entry = sessions.values.first(where: { $0.managementID == managementID }) else { return .ended }
            let now = clock()
            if entry.locked && entry.kind == .invitation { return .ended }
            // A locked-page poll never moves an already running network deadline.
            if let end = entry.privacyDeadline {
                return end > now ? .idle(until: end) : .ended
            }
            if entry.locked, let lockedAt = entry.lockedAt {
                let grace = lockedAt.advanced(by: .seconds(policy.grace))
                let end = holdWhileLocked ? lockedAt.advanced(by: .seconds(1800)) :
                    max(grace, entry.seen.advanced(by: .seconds(policy.grace)))
                return end > now ? .idle(until: min(entry.expiry, end)) : .ended
            }
            return .present
        }
    }

    func activity(_ id: UUID) -> Bool {
        lock.withLock {
            expire()
            guard let key = sessions.first(where: { $0.value.id == id })?.key,
                  let entry = sessions[key], !entry.locked else { return false }
            let now = clock()
            guard remaining(entry, now: now) > 0, entry.kind == .fixed ||
                guestDeadline(entry) > now else { return false }
            sessions[key]?.activity = now
            sessions[key]?.seen = now
            return true
        }
    }

    func revokePrivacyOwners(_ owners: Set<PrivacyOwner>) {
        lock.withLock { sessions = sessions.filter { !owners.contains(.login($0.value.managementID)) } }
    }

    func revoke(_ id: UUID) {
        lock.withLock { sessions = sessions.filter { $0.value.id != id } }
    }

    // Management selections survive credential rotation. Network/media
    // clients only ever see the per-authentication ID.
    func manage(_ id: UUID, end: Bool) {
        lock.withLock {
            expire()
            guard let key = sessions.first(where: { $0.value.managementID == id })?.key else { return }
            if end { sessions.removeValue(forKey: key) } else {
                sessions[key]?.suspendTransfers = true
                sessions[key]?.lock(at: clock())
            }
        }
    }

    func lockLogin(_ id: UUID, pauseTransfers: Bool = false) {
        lock.withLock {
            if let key = sessions.first(where: { $0.value.id == id })?.key {
                if pauseTransfers { sessions[key]?.suspendTransfers = true }
                sessions[key]?.lock(at: clock())
            }
        }
    }

    func lockAll() {
        lock.withLock {
            expire()
            for key in Array(sessions.keys) {
                sessions[key]?.suspendTransfers = true
                sessions[key]?.lock(at: clock())
            }
            invites.removeAll()
            copies.removeAll()
            temporary.clear()
        }
    }

    func fixedChanged() {
        lock.withLock {
            sessions = sessions.filter { $0.value.kind != .fixed }
            invites.removeAll()
            copies.removeAll()
        }
    }

    func summaries() -> [LoginSummary] {
        lock.withLock {
            expire()
            let now = clock()
            return sessions.values.map {
                LoginSummary(id: $0.managementID, kind: $0.kind, device: $0.device, peer: $0.peer, locked: $0.locked,
                             transfersSuspended: $0.locked && ($0.suspendTransfers || $0.kind != .fixed),
                             remaining: seconds(until: $0.expiry, now: now), grantID: $0.grant?.id,
                             mode: $0.grant?.mode, reconnecting: $0.disconnected != nil || $0.seen.advanced(by: .seconds(20)) < now,
                             streaming: !$0.streams.isEmpty)
            }.sorted { $0.id.uuidString < $1.id.uuidString }
        }
    }

    func state(_ cookie: String, access: DirectAccess, peer: String, heartbeat: Bool = false) -> LoginState? {
        lock.withLock {
            expire()
            guard let entry = sessions[cookie], entry.access == access, entry.peer == peer else { return nil }
            if heartbeat { sessions[cookie]?.seen = clock() }
            return LoginState(id: entry.id, kind: entry.kind, locked: entry.locked, unlockAttempt: entry.unlockAttempt)
        }
    }

    func pendingCode() -> TemporarySummary? {
        lock.withLock {
            expire()
            guard let item = temporary.pending else { return nil }
            return TemporarySummary(id: item.grant.id, code: item.code,
                remaining: seconds(until: item.grant.deadline, now: clock()), mode: item.grant.mode,
                busy: sessions.values.contains { $0.grant?.id == item.grant.id })
        }
    }

    func revokeGrant(_ id: UUID) {
        lock.withLock {
            if temporary.pending?.grant.id == id || temporary.rotatingGrant == id { temporary.clear() }
            sessions = sessions.filter { $0.value.grant?.id != id }
        }
    }

    func revokeInvites() { lock.withLock { invites.removeAll(); copies.removeAll() } }

    var rotation: TemporaryCodeManager.Rotation { lock.withLock { temporary.rotation } }

    func rotationFailed(_ revision: UUID) {
        lock.withLock {
            if temporary.revision == revision, temporary.rotation == .generating { temporary.rotation = .failed }
        }
    }

    var issueRevision: UUID { lock.withLock { temporary.revision } }

    private func reserved(_ code: String) -> Bool {
        if let item = temporary.pending, temporary.matches(code, item.grant) { return true }
        return sessions.values.contains { entry in
            guard let grant = entry.grant else { return false }
            return temporary.matches(code, grant)
        }
    }

    func conflicts(_ code: String) -> Bool { lock.withLock { expire(); return reserved(code) } }

    // Caller checks HTTPS-only policy and excludes the fixed passcode.
    @discardableResult
    func issue(_ code: String, mode: TemporaryMode, seconds: Int, identity: UUID, revision: UUID) -> Bool {
        lock.withLock {
            expire()
            guard temporary.revision == revision, (60...86400).contains(seconds),
                  code.utf8.count == 8, code.utf8.allSatisfy({ (48...57).contains($0) }),
                  !reserved(code) else { return false }
            temporary.issue(code, mode: mode, seconds: seconds, identity: identity, now: clock())
            return true
        }
    }

    // A consumed code is retained only as a keyed verifier in the original
    // login. Its admission deadline never participates in single-session unlock.
    func admitTemporary(_ candidate: String, access: DirectAccess, peer: String, device: String) -> (cookie: String, rotate: Int?, revision: UUID)? {
        lock.withLock {
            expire()
            guard access.transport == .gateway, let grant = temporary.pending?.grant,
                  grant.identity == access.identity, temporary.matches(candidate, grant),
                  !sessions.values.contains(where: { $0.grant?.id == grant.id }),
                  let key = insert(access, peer, device, .temporary, grant) else { return nil }
            if grant.mode != .timed { temporary.clear() }
            if grant.mode == .rotating {
                temporary.rotation = .generating
                temporary.rotatingGrant = grant.id
            }
            return (key, grant.mode == .rotating ? grant.duration : nil, temporary.revision)
        }
    }

    // A new cookie AND media ID prevent stale requests, input channels or
    // transfers from reactivating when this user unlocks.
    func unlock(_ cookie: String, access: DirectAccess, peer: String, candidate: String,
                fixedVerified: Bool, attempt: String? = nil) -> String? {
        lock.withLock {
            expire()
            guard var entry = sessions[cookie], entry.locked, entry.peer == peer, entry.access == access else { return nil }
            switch entry.kind {
            case .fixed: guard fixedVerified else { return nil }
            case .temporary:
                guard access.transport == .gateway, let grant = entry.grant,
                      temporary.matches(candidate, grant) else { return nil }
            case .invitation: return nil
            }
            let key = LocalKeyStore.generateKey()
            guard !key.isEmpty else { return nil }
            entry.id = UUID()
            entry.unlockAttempt = attempt
            entry.seen = clock()
            entry.activity = entry.seen
            entry.locked = false
            entry.suspendTransfers = false
            entry.lockedAt = nil
            entry.privacyDeadline = entry.intent == .disabled ? nil : entry.seen.advanced(by: .seconds(policy.grace))
            entry.streams.removeAll()
            entry.disconnected = entry.kind == .fixed ? nil : entry.seen
            sessions.removeValue(forKey: cookie)
            sessions[key] = entry
            return key
        }
    }

    func availableInvite(_ candidate: String, origin: String, access: DirectAccess) -> Bool {
        lock.withLock {
            let now = Date()
            return (copies + Array(invites.values)).contains {
                $0.origin == origin && $0.access == access && $0.expiry > now &&
                DirectNetworkConfig.constantTimeEqual(candidate, $0.value)
            }
        }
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
        lock.withLock { sessions.removeAll(); invites.removeAll(); copies.removeAll(); temporary.clear() }
    }

    func reconcile(_ plan: GatewayPlan?) {
        lock.withLock {
            expire()
            if let pending = temporary.pending, plan?.options.only != true || plan?.options.identity != pending.grant.identity {
                temporary.clear()
            }
            if temporary.rotatingGrant != nil && plan?.options.only != true { temporary.clear() }
            sessions = sessions.filter { $0.value.access.allowed(by: plan) &&
                ($0.value.kind != .temporary || plan?.options.only == true) }
            let urls = Set(plan?.urls ?? [])
            let now = Date()
            func valid(_ item: Invite) -> Bool {
                urls.contains(item.origin) && item.expiry > now && item.access.allowed(by: plan)
            }
            invites = invites.filter { valid($0.value) }
            copies = copies.filter(valid)
        }
    }

    private func insert(_ access: DirectAccess, _ peer: String, _ device: String,
                        _ kind: LoginKind, _ grant: TemporaryCodeManager.Grant?) -> String? {
        let key = LocalKeyStore.generateKey()
        guard !key.isEmpty else { return nil }
        if sessions.count >= 256, let oldest = sessions.min(by: { $0.value.expiry < $1.value.expiry }) {
            sessions.removeValue(forKey: oldest.key)
        }
        let now = clock()
        let end = now.advanced(by: .seconds(86400))
        let expiry = grant.flatMap { $0.mode == .timed ? min($0.deadline, end) : nil } ?? end
        sessions[key] = Session(id: UUID(), access: access, peer: peer, device: device, kind: kind,
                                grant: grant, expiry: expiry, activity: now, seen: now,
                                disconnected: kind == .fixed ? nil : now)
        return key
    }

    func create(access: DirectAccess, peer: String, device: String = "Browser", invitation: Bool = false) -> String? {
        lock.withLock { expire(); return insert(access, peer, device, invitation ? .invitation : .fixed, nil) }
    }

    func authenticated(_ cookie: String, access: DirectAccess, peer: String) -> DirectAccess? {
        lock.withLock {
            expire()
            guard let entry = sessions[cookie], !entry.locked, entry.peer == peer,
                  entry.access == access else { return nil }
            return DirectAccess(transport: access.transport, address: access.address, network: access.network,
                                identity: access.identity, authID: entry.id)
        }
    }

    func validIDs() -> Set<UUID> {
        lock.withLock { expire(); return Set(sessions.values.filter { !$0.locked }.map(\.id)) }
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

    func loginWithInvite(_ candidate: String, origin: String, access: DirectAccess,
                         peer: String, device: String, replacing: String?, confirmation: String) -> String? {
        lock.withLock {
            expire()
            let current = replacing.flatMap { sessions[$0] }.flatMap { prior -> UUID? in
                prior.peer == peer && prior.access == access ? prior.id : nil
            }
            guard confirmation == "login=" + (current?.uuidString ?? "none"), access.transport == .gateway,
                  consume(candidate, origin: origin, access: access, now: Date()),
                  let key = insert(access, peer, device, .invitation, nil) else { return nil }
            if let replacing, let prior = sessions[replacing], prior.peer == peer, prior.access == access {
                sessions.removeValue(forKey: replacing)
            }
            return key
        }
    }

    func redeem(_ candidate: String, origin: String, access: DirectAccess, now: Date = Date()) -> Bool {
        lock.withLock { consume(candidate, origin: origin, access: access, now: now) }
    }

    private func consume(_ candidate: String, origin: String, access: DirectAccess, now: Date) -> Bool {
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
