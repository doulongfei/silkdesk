import XCTest
@testable import TailRemote

final class VideoPressureTests: XCTestCase {
    func testQueuePressureNeedsSustainedRecovery() {
        var load = VideoPressure()
        load.update(ageMs: 34, now: 0)
        XCTAssertFalse(load.active)
        load.update(ageMs: 35, now: 1)
        XCTAssertTrue(load.active)
        load.update(ageMs: 0, now: 100_000_001)
        XCTAssertTrue(load.active)
        load.update(ageMs: 70, now: 300_000_001)
        load.update(ageMs: 12, now: 900_000_001)
        XCTAssertTrue(load.active)
        load.update(ageMs: 11, now: 900_000_002)
        XCTAssertFalse(load.active)
    }

    func testSpeedFallbackIgnoresSpikesAndDoesNotOscillate() {
        var speed = SpeedFallback()
        for _ in 0..<5 { XCTAssertFalse(speed.needsSpeed(durationNs: 20_000_000, fps: 60)) }
        XCTAssertFalse(speed.needsSpeed(durationNs: 20_000_000, fps: 30))
        for _ in 0..<5 { XCTAssertFalse(speed.needsSpeed(durationNs: 20_000_000, fps: 60)) }
        XCTAssertTrue(speed.needsSpeed(durationNs: 20_000_000, fps: 60))
        XCTAssertFalse(speed.needsSpeed(durationNs: 20_000_000, fps: 60))
    }
}
