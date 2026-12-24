import Foundation
import XCTest
@testable import TailRemote

final class MediaRecoveryTests: XCTestCase {
    func testHoverFloodPreservesDragAndReleaseOrder() {
        var input = InputBacklog()
        let hover = Data([1] + [UInt8](repeating: 0, count: 9))
        let down = Data([2] + [UInt8](repeating: 0, count: 10))
        let up = Data([3] + [UInt8](repeating: 0, count: 10))
        XCTAssertEqual(input.accept(hover), .schedule)
        for _ in 1...2000 { XCTAssertEqual(input.accept(hover), .queued) }
        for item in [down, hover, hover, up, Data([6])] { XCTAssertEqual(input.accept(item), .queued) }
        XCTAssertEqual(input.coalesced, 2000)
        for item in [hover, down, hover, hover, up, Data([6])] { XCTAssertEqual(input.next(), item) }
        XCTAssertNil(input.next())
        XCTAssertEqual(input.bytes, 0)
    }

    func testOverflowRequiresOneReleaseAndFreshTransport() {
        for large in [true, false] {
            var input = InputBacklog()
            let packet = large ? Data(count: InputBacklog.byteLimit) : Data([5])
            for _ in 0..<(large ? 1 : InputBacklog.capacity) { _ = input.accept(packet) }
            XCTAssertEqual(input.accept(Data([6])), .overflow)
            XCTAssertNil(input.next())
            XCTAssertEqual(input.accept(Data([5])), .ignored)
            XCTAssertEqual(input.bytes, 0)
        }
    }

    @MainActor
    func testPartialUpdatesCloseOnlyTheOriginalSession() async throws {
        enum Fault: Error { case capture }
        var trace = [String]()
        do {
            _ = try await StreamChange.apply(capture: { throw Fault.capture }, current: { true },
                transport: { trace.append("unexpected"); return true }, retire: { trace.append("closed") })
            XCTFail("Capture failure not propagated")
        } catch Fault.capture {}
        for current in [true, false] {
            let ok = try await StreamChange.apply(capture: { trace.append("capture") }, current: { current },
                transport: { trace.append("transport"); return false }, retire: { trace.append("closed") })
            XCTAssertFalse(ok)
        }
        XCTAssertEqual(trace, ["closed", "capture", "transport", "closed", "capture"])
    }

    func testMuteDeviceChangeFailedRestoreAndReusedDeviceID() {
        var state = OutputMuteState()
        var values: [UInt32: UInt32] = [1:0, 2:0]
        var ids: [UInt32: String] = [1:"USB", 2:"HDMI"]
        var writable = true
        func apply(_ id: UInt32) {
            state.reconcile(device: id, identity: { ids[$0] }, read: { values[$0] },
                            write: { d, v in if !writable { return false }; values[d] = v; return true })
        }
        state.wanted = true
        apply(1)
        XCTAssertEqual(values[1], 1)
        writable = false
        apply(2)
        XCTAssertTrue(state.warning && state.hasPending && state.wanted)
        ids[1] = "Other"
        writable = true
        apply(2)
        XCTAssertEqual(values[1], 1)
        XCTAssertEqual(values[2], 1)
        ids[1] = "USB"
        apply(2)
        XCTAssertEqual(values[1], 0)
        XCTAssertFalse(state.warning)
        values[2] = 0
        apply(2)
        XCTAssertFalse(state.wanted)
    }
}
