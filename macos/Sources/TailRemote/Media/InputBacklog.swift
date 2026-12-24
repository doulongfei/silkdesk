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
        let hover = packet.count == 10 && packet.first == 1 && pressed.isEmpty
        if hover && tailHover && !packets.isEmpty && packets.last?.dropFirst().first == packet.dropFirst().first {
            packets[packets.count - 1] = packet
            coalesced += 1
            return .queued
        }
        let cost = max(1, packet.count)
        if packets.count >= Self.capacity || cost > Self.byteLimit - bytes {
            if hover { coalesced += 1; return .ignored }
            return invalidate()
        }
        if packet.count == 11 {
            let button = packet[packet.startIndex + 2]
            if packet.first == 2 { pressed.insert(button) }
            if packet.first == 3 { pressed.remove(button) }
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
    static func apply(capture: () async throws -> Void, current: () -> Bool,
                      transport: () -> Bool, retire: () -> Void) async throws -> Bool {
        do { try await capture() }
        catch {
            if current() { retire() }
            throw error
        }
        guard current() else { return false }
        guard transport() else { retire(); return false }
        return true
    }
}
