import Foundation
import XCTest
@testable import TailRemote

final class ViewFenceTests: XCTestCase {
    func testInputFenceAndReplay() {
        var gate = ViewFence()
        let key = Data([5, 0, 0, 1, 65])
        let tagged = Data([10, 1, 2, 3, 4]) + key
        let ack = Data("view-ready:16909060:0".utf8)
        XCTAssertEqual(gate.input(key), key)
        XCTAssertNil(gate.input(tagged))
        XCTAssertTrue(gate.begin(0x01020304))
        XCTAssertNil(gate.input(tagged))
        XCTAssertFalse(gate.acknowledge(ack, proof: nil))
        XCTAssertFalse(gate.acknowledge(ack, proof: 9))
        XCTAssertTrue(gate.acknowledge(ack, proof: 0))
        XCTAssertEqual(gate.input(tagged), key)
        XCTAssertNil(gate.input(key))
        XCTAssertFalse(gate.acceptsClipboard("rtc", session: "rtc"))
        XCTAssertTrue(gate.acceptsClipboard("rtc~16909060", session: "rtc"))
        XCTAssertFalse(gate.begin(nil))
        XCTAssertFalse(gate.begin(1))
        XCTAssertTrue(gate.begin(0x01020305))
        XCTAssertFalse(gate.acceptsClipboard("rtc~16909060", session: "rtc"))
        XCTAssertFalse(gate.acceptsClipboard("rtc~16909061", session: "rtc"))
        XCTAssertFalse(gate.acknowledge(ack, proof: 0))
        XCTAssertNil(gate.input(tagged))
    }

    func testLateEncoderCallbackAndRearm() {
        var frames = ViewFrames()
        frames.submit(7)
        frames.arm(1)
        XCTAssertNil(frames.sentKeyframe(7))
        frames.submit(.max)
        frames.arm(2)
        frames.submit(0)
        XCTAssertNil(frames.sentKeyframe(.max))
        XCTAssertEqual(frames.sentKeyframe(0), 2)
        XCTAssertNil(frames.sentKeyframe(0))
    }

    func testHoverCoalescingRespectsView() {
        var queue = InputBacklog()
        let a = Data([10,0,0,0,1,1,0,0,0,0,0,0,0,0,0])
        var b = a
        b[4] = 2
        XCTAssertEqual(queue.accept(a), .schedule)
        XCTAssertEqual(queue.accept(a), .queued)
        XCTAssertEqual(queue.accept(b), .queued)
        XCTAssertEqual(queue.coalesced, 1)
        XCTAssertEqual(queue.next(), a)
        XCTAssertEqual(queue.next(), b)
    }
}
