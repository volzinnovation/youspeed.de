import XCTest
#if canImport(SpeedConsumer)
@testable import SpeedConsumer
#endif

final class CameraSignPresentationProvenanceTests: XCTestCase {
    private func origin(_ frame: String = "frame-1", session: String = "session-1", time: Double = 10) -> CameraSignPresentationOrigin {
        CameraSignPresentationOrigin(frameID: frame, captureSessionID: session, captureHostSeconds: time)!
    }
    func testUnchangedSignKeepsItsTriggeringExposure() {
        var state = CameraSignPresentationProvenance()
        let first = origin()
        XCTAssertTrue(state.select(identity: "speed:30", candidate: first))
        XCTAssertFalse(state.select(identity: "speed:30", candidate: origin("frame-2", time: 10.1)))
        XCTAssertEqual(state.origin, first)
        XCTAssertTrue(state.select(identity: "speed:50", candidate: origin("frame-3", time: 10.2)))
        XCTAssertEqual(state.origin?.frameID, "frame-3")
    }
    func testMissingOriginNeverBorrowsALaterUnchangedDetection() {
        var state = CameraSignPresentationProvenance()
        state.select(identity: "speed:30", candidate: nil)
        state.select(identity: "speed:30", candidate: origin())
        XCTAssertNil(state.origin)
    }
    func testNonCameraAndSessionChangesCannotReuseCameraProvenance() {
        var state = CameraSignPresentationProvenance()
        state.select(identity: "speed:30", candidate: origin())
        XCTAssertNotNil(state.origin(inCaptureSession: "session-1"))
        XCTAssertNil(state.origin(inCaptureSession: "session-2"))
        XCTAssertNil(state.origin(inCaptureSession: nil))
        state.select(identity: nil, candidate: origin("unrelated"))
        XCTAssertNil(state.origin)
        state.select(identity: "speed:30", candidate: origin("new"))
        XCTAssertEqual(state.origin?.frameID, "new")
    }
    func testUnknownAndInvalidCaptureClockAbstain() {
        XCTAssertNil(CameraSignPresentationOrigin(frameID: nil, captureSessionID: "s", captureHostSeconds: 1))
        XCTAssertNil(CameraSignPresentationOrigin(frameID: "f", captureSessionID: nil, captureHostSeconds: 1))
        XCTAssertNil(CameraSignPresentationOrigin(frameID: "f", captureSessionID: "s", captureHostSeconds: nil))
        for time in [-1, Double.nan, Double.infinity] {
            XCTAssertNil(CameraSignPresentationOrigin(frameID: "f", captureSessionID: "s", captureHostSeconds: time))
        }
    }
}
