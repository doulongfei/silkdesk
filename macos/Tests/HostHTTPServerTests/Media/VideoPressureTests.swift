import XCTest
import VideoToolbox
@testable import TailRemote

final class VideoPressureTests: XCTestCase {
    @MainActor
    func testAsyncEncoderFailureRequestsRefreshEvenOnAStillDesktop() throws {
        let session = try TailRTCSession(useSystemAudioCapture: false)
        defer { session.close() }
        let box = TailRTCCallbackBox(session: session)
        var retries = 0
        session.stateLock.withLock { $0.onFrameDropped = { retries += 1 } }
        withExtendedLifetime(box) {
            let ref = Unmanaged.passUnretained(box).toOpaque()
            for status: OSStatus in [-1, 0] {
                session.stateLock.withLock { $0.pendingKeyFrame = false }
                tailrtcVTOutputCallback(outputCallbackRefCon: ref, sourceFrameRefCon: nil,
                                        status: status, infoFlags: [], sampleBuffer: nil)
                XCTAssertTrue(session.stateLock.withLock { $0.pendingKeyFrame })
            }
        }
        XCTAssertEqual(retries, 2)
        XCTAssertEqual(session.statsLock.withLock { $0.encoderDrops }, 2)
    }

    func testAutoSizeNeverExceedsNegotiatedBoundsAndRestoresWithoutChangingSource() throws {
        let limits = try XCTUnwrap(CaptureLimits.hevcLevels[153])
        for (width, height) in [(3840, 2160), (2160, 3840)] {
            for tier in [1440, 1080, 720, 2160] {
                let (w, h) = MediaCapture.fittedPixelSize(width: width, height: height, fps: 60,
                    limits: limits, maxSize: (2560, 2560), autoHeight: tier)
                XCTAssertEqual(min(w, h), min(tier, 1440))
                XCTAssertEqual(w * height, h * width)
                XCTAssertLessThanOrEqual(max(w, h), 2560)
            }
        }
        let low = try XCTUnwrap(CaptureLimits.hevcLevels[120])
        let fast = MediaCapture.fittedPixelSize(width: 1920, height: 1080, fps: 60, limits: low, autoHeight: 1080)
        let slow = MediaCapture.fittedPixelSize(width: 1920, height: 1080, fps: 30, limits: low, autoHeight: 1080)
        XCTAssertEqual(fast.0, slow.0)
        XCTAssertEqual(fast.1, slow.1)
        XCTAssertLessThan(fast.0, 1920)
        XCTAssertEqual(try StreamTier.height(["autoHeight": 1080]), 1080)
        XCTAssertNil(try StreamTier.height([:]))
        for bad in [0, 600, 4320] { XCTAssertThrowsError(try StreamTier.height(["autoHeight": bad])) }
        XCTAssertThrowsError(try StreamTier.view([:], height: 1080))
        XCTAssertThrowsError(try StreamTier.view(["viewSequence": -1], height: 1080))
        var view = ViewFence()
        XCTAssertTrue(view.acceptsAdjustment(0))
        XCTAssertTrue(view.begin(1))
        XCTAssertFalse(view.acceptsAdjustment(0))
        XCTAssertFalse(view.acceptsAdjustment(1))
        XCTAssertTrue(view.acknowledge(Data("view-ready:1:123".utf8), proof: 123))
        XCTAssertTrue(view.acceptsAdjustment(1))
    }

    @MainActor
    func testConfirmedCaptureRollbackDoesNotRetireSession() async {
        var retired = false
        do {
            _ = try await StreamChange.apply(capture: { throw StreamChange.AdjustmentError.restored },
                current: { true }, transport: { XCTFail("Must preserve bitrate"); return false },
                retire: { retired = true })
            XCTFail("Expected rejection")
        } catch { XCTAssertFalse(retired) }
    }

    func testEvenPixelFitAvoidsOverShrinkingOddAspectRatios() throws {
        let limits = try XCTUnwrap(CaptureLimits.hevcLevels[153])
        for (width, height) in [(3024, 1964), (1964, 3024), (3840, 2160)] {
            let portrait = height > width
            let bounds = portrait ? (1080, 1920) : (1920, 1080)
            let (w, h) = MediaCapture.fittedPixelSize(width: width, height: height, fps: 60,
                                                       limits: limits, maxSize: bounds)
            XCTAssertEqual(w % 2 + h % 2, 0)
            XCTAssertLessThanOrEqual(w, bounds.0)
            XCTAssertLessThanOrEqual(h, bounds.1)
            XCTAssertGreaterThanOrEqual(min(w, h), 1078)
            XCTAssertLessThan(abs(Double(w) / Double(h) - Double(width) / Double(height)), 0.003)
        }
    }

    @MainActor
    func testStaleAndClosedPrewarmCannotCreateEncoder() throws {
        let session = try TailRTCSession(useSystemAudioCapture: false)
        let stale = session.advanceVideoEncoderGeneration()
        let current = session.advanceVideoEncoderGeneration()
        session.prepareVideoEncoder(width: 640, height: 480, wideGamut: false, generation: stale)
        XCTAssertNil(session.vtEncoder)
        XCTAssertEqual(session.videoEncoderGeneration, current)
        session.close()
        session.prepareVideoEncoder(width: 640, height: 480, wideGamut: false, generation: current)
        XCTAssertNil(session.vtEncoder)
        XCTAssertEqual(session.videoEncoderGeneration, current)
    }

    func testPeakWindowRespectsLowAndHighCaps() {
        for mbps in [3, 10, 25, 35, 50, 65] {
            XCTAssertEqual(TailRTCSession.videoWindowBytes(rate: mbps * 1_000_000,
                                                          multiplier: 1.5, seconds: 0.5),
                           mbps * 93_750)
        }
    }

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
        for i in 1...5 { XCTAssertFalse(speed.needsSpeed(frame: i, durationNs: 20_000_000, fps: 60)) }
        XCTAssertFalse(speed.needsSpeed(frame: 5, durationNs: 20_000_000, fps: 60))
        XCTAssertFalse(speed.needsSpeed(frame: 6, durationNs: 20_000_000, fps: 30))
        for i in 7...11 { XCTAssertFalse(speed.needsSpeed(frame: i, durationNs: 20_000_000, fps: 60)) }
        XCTAssertTrue(speed.needsSpeed(frame: 12, durationNs: 20_000_000, fps: 60))
        XCTAssertFalse(speed.needsSpeed(frame: 13, durationNs: 20_000_000, fps: 60))
    }
}
