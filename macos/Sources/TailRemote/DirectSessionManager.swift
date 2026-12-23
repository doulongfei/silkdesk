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
    }
    private struct Invite { let value: String; let expiry: Date }
    private let lock = NSLock()
    private var sessions: [String: Session] = [:]
    private var invites: [String: Invite] = [:]

    func reset() {
        lock.withLock { sessions.removeAll(); invites.removeAll() }
    }

    func reconcile(_ plan: GatewayPlan?) {
        lock.withLock {
            sessions = sessions.filter { $0.value.expiry > Date() && $0.value.access.allowed(by: plan) }
            let urls = Set(plan?.urls ?? [])
            invites = invites.filter { urls.contains($0.key) && $0.value.expiry > Date() }
        }
    }

    func create(access: DirectAccess, peer: String) -> String? {
        lock.withLock {
            let key = LocalKeyStore.generateKey()
            guard !key.isEmpty else { return nil }
            if sessions.count >= 256, let oldest = sessions.min(by: { $0.value.expiry < $1.value.expiry }) {
                sessions.removeValue(forKey: oldest.key)
            }
            sessions[key] = Session(id: UUID(), access: access, peer: peer, expiry: Date().addingTimeInterval(86400))
            return key
        }
    }

    func authenticated(_ cookie: String, access: DirectAccess, peer: String) -> DirectAccess? {
        lock.withLock {
            guard let entry = sessions[cookie], entry.expiry > Date(), entry.peer == peer,
                  entry.access == access else { return nil }
            return DirectAccess(transport: access.transport, address: access.address, network: access.network,
                                identity: access.identity, authID: entry.id)
        }
    }

    func validIDs() -> Set<UUID> {
        lock.withLock { Set(sessions.values.filter { $0.expiry > Date() }.map(\.id)) }
    }

    func invitation(for origin: String, now: Date = Date()) -> String? {
        lock.withLock {
            if let current = invites[origin], current.expiry > now { return current.value }
            let value = LocalKeyStore.generateKey()
            guard !value.isEmpty else { return nil }
            invites[origin] = Invite(value: value, expiry: now.addingTimeInterval(120))
            return value
        }
    }

    func redeem(_ candidate: String, origin: String, now: Date = Date()) -> Bool {
        lock.withLock {
            guard let item = invites[origin], item.expiry > now,
                  DirectNetworkConfig.constantTimeEqual(candidate, item.value) else { return false }
            invites.removeValue(forKey: origin)
            return true
        }
    }
}
