import CryptoKit
import Foundation

enum TemporaryMode: Int, Sendable, CaseIterable { case single, timed, rotating }

struct TemporaryCodeManager {
    typealias Instant = ContinuousClock.Instant

    struct Grant {
        let id: UUID
        let mode: TemporaryMode
        let deadline: Instant
        let identity: UUID
        let duration: Int
        fileprivate let digest: Data
    }
    struct Pending {
        let grant: Grant
        let code: String
    }
    private let salt = SymmetricKey(size: .bits256)
    enum Rotation { case idle, generating, failed }
    var rotation: Rotation = .idle
    var rotatingGrant: UUID?
    private(set) var pending: Pending?
    private(set) var revision = UUID()

    static func generate() -> String { String(format: "%08d", Int.random(in: 0..<100_000_000)) }

    private func digest(_ code: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(code.utf8), using: salt))
    }

    func matches(_ code: String, _ grant: Grant) -> Bool {
        code.utf8.count == 8 && HMAC<SHA256>.isValidAuthenticationCode(grant.digest, authenticating: Data(code.utf8), using: salt)
    }

    mutating func issue(_ value: String, mode: TemporaryMode, seconds: Int, identity: UUID, now: Instant) {
        let grant = Grant(id: UUID(), mode: mode, deadline: now.advanced(by: .seconds(seconds)),
                          identity: identity, duration: seconds, digest: digest(value))
        pending = Pending(grant: grant, code: value)
        rotation = .idle
        rotatingGrant = nil
        revision = UUID()
    }

    mutating func clear() {
        pending = nil
        rotation = .idle
        rotatingGrant = nil
        revision = UUID()
    }
}

enum LoginKind: String, Sendable { case fixed, temporary, invitation }

struct LoginSummary: Sendable {
    let id: UUID
    let kind: LoginKind
    let device: String
    let peer: String
    let locked: Bool
    let transfersSuspended: Bool
    let remaining: Int
    let grantID: UUID?
    let mode: TemporaryMode?
    let reconnecting: Bool
    let streaming: Bool
}

struct LoginState: Sendable {
    let id: UUID
    let kind: LoginKind
    let locked: Bool
    let unlockAttempt: String?
}

struct TemporarySummary: Sendable {
    let id: UUID
    let code: String
    let remaining: Int
    let mode: TemporaryMode
    let busy: Bool
}
