import XCTest
@testable import SpeedConsumer

final class RoadsideSignFilterTests: XCTestCase {
    private func frame(_ t: Double, left: Bool = false, revision: String? = "cal-1", scope: String = "drive-way", reliable: Bool = true) -> RoadsideSignFrame {
        .init(scopeID: scope, captureSessionID: "camera", captureHostSeconds: t, imageWidth: 1920,
            imageHeight: 1080, rotationDegrees: 0, calibrationRevision: revision, drivesOnLeft: left, roadContextReliable: reliable)
    }
    private func road(_ t: Double, left: Double = 0.4, right: Double = 0.6, session: String = "camera") -> RoadsideSignGeometry {
        .init(captureSessionID: session, captureHostSeconds: t, imageWidth: 1920, imageHeight: 1080,
            rotationDegrees: 0, calibrationRevision: "cal-1",
            rows: [.init(y: 0.5,leftX: left,rightX: right), .init(y: 0.9,leftX: left,rightX: right)], reliable: true)
    }
    private func sign(_ x: Double = 0.9, code: String = "maxspeed:30", y: Double = 0.55, track: String? = "physical-1") -> RoadsideSignObservation {
        .init(candidateID: "candidate", trackID: track, classID: code, x: x, y: y, width: 0.03, height: 0.05, qualified: true)
    }
    func testOnlyQualifiedSolelyRoadsidePendingCanRequestExistingBurst() {
        let pending = RoadsideSignDecision(candidateID:"sign",trackID:"track",status:"pending",reason:"pending_outside_evidence")
        XCTAssertTrue(RoadsideSignFilter.requestsCandidateBurst([pending],qualifiedCandidateIDs:["sign"],otherwiseWithheld:[]))
        XCTAssertFalse(RoadsideSignFilter.requestsCandidateBurst([pending],qualifiedCandidateIDs:[],otherwiseWithheld:[]))
        XCTAssertFalse(RoadsideSignFilter.requestsCandidateBurst([pending],qualifiedCandidateIDs:["sign"],otherwiseWithheld:["sign"]))
        for status in ["outside","unknown","inside"] {
            var other = pending; other.status = status
            XCTAssertFalse(RoadsideSignFilter.requestsCandidateBurst([other],qualifiedCandidateIDs:["sign"],otherwiseWithheld:[]))
        }
    }
    func testOutsideIsHeldFromFirstFrameThenConfirmedWithoutLeakingAnOffer() {
        var filter = RoadsideSignFilter()
        for (index,t) in [0.0,0.15,0.3].enumerated() {
            let d = filter.evaluate(frame: frame(t), geometry: road(t), observations: [sign()])[0]
            XCTAssertTrue(d.shouldWithhold)
            XCTAssertEqual(d.status, index == 2 ? "outside" : "pending")
        }
        XCTAssertEqual(filter.evaluate(frame: frame(0.5), geometry: road(0.5), observations: [sign()])[0].status,"outside")
    }
    func testObservedFourHzCadenceConfirmsWithTwoIndependentRoadFrames() {
        var filter = RoadsideSignFilter()
        XCTAssertEqual(filter.evaluate(frame:frame(0),geometry:road(0),observations:[sign()])[0].status,"pending")
        let d = filter.evaluate(frame:frame(0.23),geometry:road(0.2),observations:[sign()])[0]
        XCTAssertEqual(d.status,"outside"); XCTAssertEqual(d.observations,2); XCTAssertTrue(d.shouldWithhold)
    }
    func testInsideOverlapAndOppositeTownExitAreImmediate() {
        for left in [false,true] {
            var filter = RoadsideSignFilter()
            let inside = filter.evaluate(frame: frame(0,left:left), geometry: road(0), observations:[sign(left ? 0.3 : 0.65)])[0]
            XCTAssertEqual(inside.status,"inside"); XCTAssertFalse(inside.shouldWithhold)
            let town = filter.evaluate(frame: frame(0.1,left:left), geometry: road(0.1), observations:[sign(left ? 0.85 : 0.1,code:"city:end")])[0]
            XCTAssertEqual(town.reason,"opposite_side_town_exit"); XCTAssertFalse(town.shouldWithhold)
        }
        var filter = RoadsideSignFilter()
        XCTAssertFalse(filter.evaluate(frame:frame(0),geometry:road(0),observations:[sign(0.75)])[0].shouldWithhold)
        XCTAssertTrue(filter.evaluate(frame:frame(0.1),geometry:road(0.1),observations:[sign(0.1,code:"city:start")])[0].shouldWithhold)
    }
    func testMissingStaleFutureCalibrationScopeAndWeakMapPreserveBaseline() {
        let cases: [(RoadsideSignFrame,RoadsideSignGeometry?)] = [
            (frame(1),nil),(frame(1),road(0.5)),(frame(1),road(1.1)),
            (frame(1,revision:nil),road(1)),(frame(1,revision:"changed"),road(1)),
            (frame(1),road(1,session:"other-camera")),(frame(1,reliable:false),road(1))]
        for (f,g) in cases {
            var filter = RoadsideSignFilter()
            let result = filter.evaluate(frame:f,geometry:g,observations:[sign()])[0]
            XCTAssertEqual(result.status,"unknown"); XCTAssertFalse(result.shouldWithhold)
        }
    }
    func testDoesNotExtrapolatePanelToGroundOrTrustAmbiguousTracks() {
        var filter = RoadsideSignFilter()
        XCTAssertEqual(filter.evaluate(frame:frame(0),geometry:road(0),observations:[sign(y:0.2)])[0].reason,"edge_at_sign_row_unavailable")
        XCTAssertFalse(filter.evaluate(frame:frame(0),geometry:road(0),observations:[sign(track:nil)])[0].shouldWithhold)
    }
    func testRepeatedFrameAndSingleRoadSnapshotCannotConfirm() {
        var filter = RoadsideSignFilter()
        for _ in 0..<4 { XCTAssertEqual(filter.evaluate(frame:frame(0),geometry:road(0),observations:[sign()])[0].observations,1) }
        for t in [0.15,0.3] { XCTAssertEqual(filter.evaluate(frame:frame(t),geometry:road(0),observations:[sign()])[0].status,"pending") }
        let timeout = filter.evaluate(frame:frame(0.41),geometry:road(0.2),observations:[sign()])[0]
        XCTAssertEqual(timeout.reason,"confirmation_deadline"); XCTAssertFalse(timeout.shouldWithhold)
        XCTAssertFalse(filter.evaluate(frame:frame(0.5),geometry:road(0.5),observations:[sign()])[0].shouldWithhold)
    }
    func testMatchingNewCalibrationAndCameraCannotReuseOldTrackHistory() {
        var filter = RoadsideSignFilter()
        for t in [0.0,0.23] { _ = filter.evaluate(frame:frame(t),geometry:road(t),observations:[sign()]) }
        let nextFrame = RoadsideSignFrame(scopeID:"drive-way",captureSessionID:"new-camera",captureHostSeconds:0.3,
            imageWidth:1920,imageHeight:1080,rotationDegrees:0,calibrationRevision:"new-cal",drivesOnLeft:false,roadContextReliable:true)
        let nextRoad = RoadsideSignGeometry(captureSessionID:"new-camera",captureHostSeconds:0.3,
            imageWidth:1920,imageHeight:1080,rotationDegrees:0,calibrationRevision:"new-cal",rows:road(0).rows,reliable:true)
        let d = filter.evaluate(frame:nextFrame,geometry:nextRoad,observations:[sign()])[0]
        XCTAssertEqual(d.status,"pending"); XCTAssertEqual(d.observations,1)
    }
    func testJumpUnknownAndReentryResetPendingEvidence() {
        var filter = RoadsideSignFilter()
        _ = filter.evaluate(frame:frame(0),geometry:road(0),observations:[sign()])
        let jumped = filter.evaluate(frame:frame(0.1),geometry:road(0.1,left:0.1,right:0.3),observations:[sign()])[0]
        XCTAssertEqual(jumped.reason,"unstable_road_edge"); XCTAssertFalse(jumped.shouldWithhold)
        _ = filter.evaluate(frame:frame(0.2),geometry:road(0.2),observations:[sign(0.65)])
        XCTAssertEqual(filter.evaluate(frame:frame(0.3),geometry:road(0.3),observations:[sign()])[0].observations,1)
        XCTAssertEqual(filter.evaluate(frame:frame(0.4,scope:"new-way"),geometry:road(0.4),observations:[sign()])[0].observations,1)
    }
}
