import AppKit
import CryptoKit
import os

enum TransferAPI {
    static let prefix = "/api/transfers/v1/"
    static let block = 4 * 1024 * 1024
    static let limit = 1024 * 1024 * 1024 * 1024
    static let invalid = PlatformError("Invalid transfer.", status: 400)
    static let interrupted = PlatformError("Transfer interrupted.", status: 409)
    static let corrupt = PlatformError("File integrity check failed.", status: 422)
    static let space = PlatformError("Insufficient storage.", status: 507)
    static let target = PlatformError("Check the original destination.", status: 424)
    static let source = PlatformError("Source changed.", status: 412)
    static let denied = PlatformError("Transfer denied.", status: 403)
    static func matches(_ path: String) -> Bool { path.hasPrefix(prefix) }
    static func whileLocked(_ method: String, _ path: String) -> Bool {
        if method == "GET" { return path == prefix + "status" || path == prefix + "range" }
        return method == "POST" && ["chunk", "complete", "cancel", "pause", "finish"].contains { path == prefix + $0 }
    }
    static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    static func key(_ value: String?) throws -> String {
        guard let value, value.utf8.count == 64,
              value.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { throw denied }
        return value
    }
}

struct TransferSpec: Decodable, Equatable {
    let destination: String
    let count: Int
    let total: Int
    let ticket: String?
    let path: String?
    let token: String?
    let sendOnly: Bool?
    let focus: String?
    let drop: Drop?

    struct Drop: Decodable, Equatable {
        let x, y: Double
    }

    func validate() throws {
        guard (1...10000).contains(count), (0...TransferAPI.limit).contains(total),
              ["downloads", "desktop", "clipboard", "folder", "download"].contains(destination),
              destination == "download" ? (count == 1 && token != nil) : token == nil,
              destination == "folder" ? ((ticket != nil) != (path != nil)) : (ticket == nil && path == nil)
        else { throw TransferAPI.invalid }
        if let drop {
            guard destination == "clipboard", sendOnly != true, (0...1).contains(drop.x),
                  (0...1).contains(drop.y) else { throw TransferAPI.invalid }
        }
    }
}

enum TransferOwner: Equatable, Sendable {
    case direct(UUID)
    case tail(String, String)
    case local
}

// Serialized on the main actor. File workers hold a revocable gate plus a
// value snapshot of exactly one slot. They never mutate the job or the queue.
@MainActor
final class TransferJob {
    let id: UUID
    let spec: TransferSpec
    let owner: TransferOwner
    let session: String
    let staging = UUID()
    let loginState: @Sendable () -> DirectSessionManager.TransferAccess?
    let gate = OSAllocatedUnfairLock(initialState: true)
    var auth: UUID?
    var key: String
    var touched = ContinuousClock.now
    var busy = Set<Int>()
    var paused = false
    var preparing = true
    var sealed = false
    var directory: TransferDirectory?
    var manifest = [TransferManifestItem]()
    var slots = [TransferSlot]()
    var source: TransferSource?
    var highWater = 0
    var revision: UInt32 = 0
    var focus: TransferFocus?
    var gestureValid = false
    var deliveryTask: Task<NativeFileDrag.DropOutcome, Never>?
    var delivered = false
    var delivering = false
    var finished = false
    var active: Bool { gate.withLock { $0 } }
    var valid: Bool {
        if case .direct = owner { return loginState() != nil }
        return true
    }
    var allowed: @Sendable () -> Bool {
        let check = loginState, isDirect = auth != nil, original = auth, gate = gate
        return {
            guard gate.withLock({ $0 }) else { return false }
            guard isDirect else { return true }
            guard let current = check() else { return false }
            return current.auth == original && !current.suspended
        }
    }

    init(id: UUID, spec: TransferSpec, owner: TransferOwner, session: String, key: String,
         manager: DirectSessionManager?) {
        self.id = id
        self.spec = spec
        self.owner = owner
        self.session = session
        self.key = key
        if case .direct(let stableID) = owner {
            loginState = { manager?.transferAccess(owner: stableID) }
            auth = loginState()?.auth
        } else {
            loginState = { nil }
        }
    }

    func status(_ index: Int?) throws -> HostResponse {
        guard !preparing else { return .error("Preparing transfer.", status: 425) }
        var fields: [String: Any] = ["sealed": sealed, "count": manifest.count, "paused": paused,
                                     "finished": finished, "delivered": delivered]
        if let source {
            fields["size"] = source.file.count
            fields["tag"] = source.tag
        }
        if let index {
            guard slots.indices.contains(index) else { throw TransferAPI.invalid }
            let slot = slots[index]
            fields["offset"] = slot.offset
            fields["chain"] = slot.chain
            fields["done"] = slot.receipt != nil
        }
        return try .json(fields)
    }

    func cancel() {
        deliveryTask?.cancel()
        gate.withLock { $0 = false }
        let parts = slots.compactMap(\.part)
        HTTPFileIO.async { for part in parts { part.discard() } }
        source = nil
        focus = nil
    }
}

@MainActor
final class TransferManager {
    private(set) var jobs = [UUID: TransferJob]()
    private var ended = [UUID: ContinuousClock.Instant]()

    init() { HTTPFileIO.async { TransferPart.reap() } }

    func add(_ job: TransferJob) throws {
        prune()
        guard jobs[job.id] == nil, ended[job.id] == nil else {
            throw PlatformError("Transfer ended.", status: 410)
        }
        let pending = jobs.values.filter { !$0.finished }
        guard pending.count < 32, pending.filter({ $0.owner == job.owner }).count < 12,
              pending.reduce(job.spec.count, { $0 + $1.spec.count }) <= 40000,
              pending.reduce(job.spec.total, { $0 + $1.spec.total }) <= TransferAPI.limit,
              jobs.count + ended.count < 4096 else { throw PlatformError("Transfer queue full.", status: 429) }
        jobs[job.id] = job
    }

    func remove(_ id: UUID) {
        guard let job = jobs.removeValue(forKey: id) else { return }
        job.cancel()
        ended[id] = .now
    }

    func prune(now: ContinuousClock.Instant = .now) {
        for (id, job) in jobs where !job.valid || job.touched.duration(to: now) >= .seconds(job.finished ? 120 : 1800) {
            remove(id)
        }
        ended = ended.filter { $0.value.duration(to: now) < .seconds(1800) }
    }

    func retireGesture(_ session: String) {
        for job in jobs.values where job.session == session {
            job.gestureValid = false
            job.focus = nil
            job.deliveryTask?.cancel()
        }
    }

    func cancelPeer(_ address: String?) {
        for (id, job) in jobs {
            if case let .tail(_, ip) = job.owner, ip == address { remove(id) }
        }
    }

    func cancelAll() { for id in Array(jobs.keys) { remove(id) } }
}
