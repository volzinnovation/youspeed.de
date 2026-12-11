import XCTest
@testable import SpeedConsumer

final class LaneDepartureMotionHistoryTests: XCTestCase {
    private func history() -> LaneDepartureMotionHistory {
        let history = LaneDepartureMotionHistory()
        history.recordFix(timeSeconds: 10, speed: 11, course: 359, courseAccuracy: 3)
        history.recordFix(timeSeconds: 11, speed: 12, course: 1, courseAccuracy: 4)
        gyro(history, start: 10.7)
        return history
    }
    private func gyro(_ history: LaneDepartureMotionHistory, start: Double) {
        for index in 0...3 { history.recordRotation(timeSeconds: start + Double(index) * 0.1, rateDegreesPerSecond: 1) }
    }

    func testCausalStableMotionAndCourseWrap() throws {
        let history = history()
        let motion = try XCTUnwrap(history.motion(at: 11))
        XCTAssertTrue(motion.cameraStable); XCTAssertEqual(motion.speedMetersPerSecond, 12)
        XCTAssertEqual(motion.turnRateDegreesPerSecond, 2, accuracy: 1e-9)
        XCTAssertEqual(motion.headingAccuracyDegrees, 4); XCTAssertEqual(motion.timeSeconds, 10)
        history.recordFix(timeSeconds: 12, speed: 40, course: 180, courseAccuracy: 2)
        history.recordRotation(timeSeconds: 11.1, rateDegreesPerSecond: 100)
        let causal = try XCTUnwrap(history.motion(at: 11))
        XCTAssertTrue(causal.cameraStable); XCTAssertEqual(causal.speedMetersPerSecond, 12)
        XCTAssertNil(history.motion(at: 9.9))
    }

    func testFreshnessAndInvalidFixesAbstain() {
        let history = history()
        XCTAssertNil(history.motion(at: 11.4))
        gyro(history, start: 11.9)
        XCTAssertNil(history.motion(at: 12.2))
        for (speed, course, accuracy) in [(Double.nan, 2.0, 4.0), (12.0, -1.0, 4.0), (12.0, 360.0, 4.0), (12.0, 2.0, -1.0), (12.0, 2.0, 16.0)] {
            let invalid = self.history()
            invalid.recordFix(timeSeconds: 11, speed: speed, course: course, courseAccuracy: accuracy)
            XCTAssertNil(invalid.motion(at: 11))
        }
    }

    func testTwoDistinctFixesWithBoundedIntervalRequired() {
        for interval in [0.0, 0.1, 2.1] {
            let history = LaneDepartureMotionHistory()
            history.recordFix(timeSeconds: 10, speed: 12, course: 20, courseAccuracy: 4)
            history.recordFix(timeSeconds: 10 + interval, speed: 12, course: 21, courseAccuracy: 4)
            gyro(history, start: 10 + interval - 0.3)
            XCTAssertNil(history.motion(at: 10 + interval))
        }
    }

    func testHighRotationAndWarmupDoNotClaimStability() throws {
        let history = history()
        history.recordRotation(timeSeconds: 11.1, rateDegreesPerSecond: 40)
        XCTAssertFalse(try XCTUnwrap(history.motion(at: 11.1)).cameraStable)
        for time in [11.2, 11.3, 11.4] {
            history.recordRotation(timeSeconds: time, rateDegreesPerSecond: 1)
            XCTAssertFalse(try XCTUnwrap(history.motion(at: time)).cameraStable)
        }
        history.recordRotation(timeSeconds: 11.5, rateDegreesPerSecond: 1)
        XCTAssertTrue(try XCTUnwrap(history.motion(at: 11.5)).cameraStable)
    }

    func testGyroGapAndInvalidReadingBreakStability() throws {
        let history = history()
        history.recordRotation(timeSeconds: 11.3, rateDegreesPerSecond: 1)
        XCTAssertFalse(try XCTUnwrap(history.motion(at: 11.3)).cameraStable)
        for time in [11.4, 11.5, 11.6] { history.recordRotation(timeSeconds: time, rateDegreesPerSecond: 1) }
        XCTAssertTrue(try XCTUnwrap(history.motion(at: 11.6)).cameraStable)
        history.recordRotation(timeSeconds: 11.7, rateDegreesPerSecond: .nan)
        XCTAssertNil(history.motion(at: 11.7))
    }

    func testOldestEvidenceTimestampCanCauseConservativeSuppression() throws {
        let history = history()
        gyro(history, start: 11.3)
        let motion = try XCTUnwrap(history.motion(at: 11.6))
        let context = LaneDepartureContext(sessionID: "test", imageWidth: 1920, imageHeight: 1080, orientation: "landscape", calibrationRevision: "v1")
        let sample = LaneDepartureSample(context: context, captureTimeSeconds: 11.6, nowTimeSeconds: 11.6,
                                        boundaries: nil, footprint: nil, imageReferenceX: nil, motion: motion)
        XCTAssertEqual(LaneDepartureEvaluator().evaluate(sample).reason, "stale_motion")
    }

    func testResetClockRegressionAndHistoryRetention() {
        let history = history()
        history.reset(); XCTAssertNil(history.motion(at: 11))
        history.recordFix(timeSeconds: 10, speed: 12, course: 20, courseAccuracy: 4)
        history.recordFix(timeSeconds: 9, speed: 12, course: 20, courseAccuracy: 4)
        gyro(history, start: 8.7)
        XCTAssertNil(history.motion(at: 9))
        let bounded = self.history()
        for index in 1...500 {
            bounded.recordFix(timeSeconds: 11 + Double(index) * 0.1, speed: 12, course: 1, courseAccuracy: 4)
            bounded.recordRotation(timeSeconds: 11 + Double(index) * 0.1, rateDegreesPerSecond: 1)
        }
        XCTAssertNil(bounded.motion(at: 11))
    }
}
