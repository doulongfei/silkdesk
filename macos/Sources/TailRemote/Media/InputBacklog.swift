import Foundation

/// Mutated only under the transport lock. One main-actor consumer preserves
/// order across callbacks. No input content is retained in diagnostics.
struct InputBacklog {
    enum Result: Equatable { case schedule, queued, overflow, ignored }
    private var packets = [Data]()
    private var pressed = Set<UInt8>()
    private var tailHover = false
    private var scheduled = false
    private var stopped = false
    private(set) var bytes = 0
    private(set) var peak = 0
    private(set) var coalesced = 0
    static let capacity = 256
    static let byteLimit = 4 * 1024 * 1024

    mutating func accept(_ packet: Data) -> Result {
        guard !stopped else { return .ignored }
        let offset = packet.first == 10 && packet.count > 5 ? 5 : 0
        let body = packet.dropFirst(offset)
        let hover = body.count == 10 && body.first == 1 && pressed.isEmpty
        if hover && tailHover && !packets.isEmpty && packets.last?.prefix(offset + 2) == packet.prefix(offset + 2) {
            packets[packets.count - 1] = packet
            coalesced += 1
            return .queued
        }
        let cost = max(1, packet.count)
        if packets.count >= Self.capacity || cost > Self.byteLimit - bytes {
            if hover { coalesced += 1; return .ignored }
            return invalidate()
        }
        if body.count == 11 {
            let button = body[body.startIndex + 2]
            if body.first == 2 { pressed.insert(button) }
            if body.first == 3 { pressed.remove(button) }
        }
        tailHover = hover
        packets.append(packet)
        bytes += cost
        peak = max(peak, packets.count)
        guard !scheduled else { return .queued }
        scheduled = true
        return .schedule
    }

    mutating func next() -> Data? {
        guard !packets.isEmpty else { scheduled = false; return nil }
        let packet = packets.removeFirst()
        bytes -= max(1, packet.count)
        return packet
    }

    mutating func invalidate() -> Result {
        guard !stopped else { return .ignored }
        stopped = true
        packets.removeAll()
        bytes = 0
        return .overflow
    }
}

/// Once a stream change starts, a failed filter/configuration update may
/// already have taken effect. Never continue using a partially updated stream.
@MainActor
enum StreamChange {
    enum AdjustmentError: Error { case restored }
    static func apply(capture: () async throws -> Void, current: () -> Bool,
                      transport: () -> Bool, retire: () -> Void) async throws -> Bool {
        do { try await capture() }
        catch AdjustmentError.restored { throw PlatformError("Previous capture settings restored.", status: 409) }
        catch {
            if current() { retire() }
            throw error
        }
        guard current() else { return false }
        guard transport() else { retire(); return false }
        return true
    }
}

// Input may arrive on either SCTP channel, including late unordered mouse
// events. The reliable acknowledgement alone cannot fence those events.
struct ViewFence {
    private(set) var sequence: UInt32 = 0
    private(set) var pending = false

    mutating func begin(_ next: UInt32?) -> Bool {
        guard let next else { return sequence == 0 }
        guard next > sequence else { return false }
        sequence = next
        pending = true
        return true
    }

    mutating func acknowledge(_ packet: Data, proof: UInt32?) -> Bool {
        guard pending, let proof, packet == Data("view-ready:\(sequence):\(proof)".utf8) else { return false }
        pending = false
        return true
    }

    func acceptsAdjustment(_ expected: UInt32) -> Bool {
        !pending && sequence == expected
    }

    func acceptsClipboard(_ key: String, session: String) -> Bool {
        !pending && key == (sequence == 0 ? session : "\(session)~\(sequence)")
    }

    func input(_ packet: Data) -> Data? {
        guard !pending else { return nil }
        if sequence == 0 { return packet.first == 10 ? nil : packet }
        guard packet.count > 5, packet.first == 10,
              packet.dropFirst().prefix(4).reduce(UInt32(0), { ($0 << 8) | UInt32($1) }) == sequence else { return nil }
        return Data(packet.dropFirst(5))
    }
}

// Mutated under stateLock. Only timestamps submitted after the new capture
// source is installed qualify. Delayed VideoToolbox callbacks are unrelated.
struct ViewFrames {
    private(set) var sequence: UInt32 = 0
    private var submitted = Set<UInt32>()
    private(set) var proof: UInt32?

    mutating func arm(_ value: UInt32) {
        sequence = value
        submitted.removeAll(keepingCapacity: true)
        proof = nil
    }

    mutating func submit(_ stamp: UInt32) {
        if sequence != 0 && proof == nil && submitted.count < 1024 { submitted.insert(stamp) }
    }

    mutating func sentKeyframe(_ stamp: UInt32) -> UInt32? {
        guard proof == nil, submitted.contains(stamp) else { return nil }
        submitted.removeAll(keepingCapacity: true)
        proof = stamp
        return sequence
    }
}
