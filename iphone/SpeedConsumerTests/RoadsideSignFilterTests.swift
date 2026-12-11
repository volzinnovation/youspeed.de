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
    private var guidance: RoadsideSignGuidance {
        .init(leftAnchorX:0.46,rightAnchorX:0.54,horizonY:0.42,roadBottomY:0.92,
              source:"calibration",detectorTop:0.12,detectorBottom:0.92)
    }
    func testGuidedFilterRejectsBothSideStreetExamplesWithoutMapOrAsphaltAtPanel() {
        for (x,code) in [(0.22,"maxspeed:30"),(0.73,"zone:30")] {
            var filter=RoadsideSignFilter()
            for (index,t) in [0.0,0.25,0.5,0.75,1.0].enumerated() {
                let d=filter.evaluate(frame:frame(t,reliable:false),geometry:nil,
                    observations:[sign(x,code:code,y:0.3)],guidance:guidance)[0]
                XCTAssertTrue(d.shouldWithhold,"No false offer at \(t)")
                XCTAssertEqual(d.status,index == 0 ? "pending" : "outside")
            }
        }
    }
    func testRightOnlyGuidanceKeepsRightSignsAndDoesNotMirrorOrAdmitLeftTownExit() {
        for countryDrivesLeft in [false,true] {
            for (x,code) in [(0.56,"maxspeed:70"),(0.61,"city:end")] {
                var filter=RoadsideSignFilter()
                let d=filter.evaluate(frame:frame(0,left:countryDrivesLeft,reliable:false),geometry:nil,
                    observations:[sign(x,code:code,y:0.3)],guidance:guidance)[0]
                XCTAssertEqual(d.status,"inside"); XCTAssertFalse(d.shouldWithhold)
            }
            var filter=RoadsideSignFilter()
            XCTAssertTrue(filter.evaluate(frame:frame(0,left:countryDrivesLeft),geometry:nil,
                observations:[sign(0.33,code:"city:end")],guidance:guidance)[0].shouldWithhold)
        }
    }
    func testSameAcquiredPanelCanMoveToRightImageEdgeWithoutReenteringAcquisitionBand() {
        for code in ["maxspeed:70","city:end"] {
            var filter=RoadsideSignFilter()
            for (i,cx) in [0.57,0.62,0.74,0.87,0.96].enumerated() {
                let w=0.02+Double(i)*0.008
                let o=RoadsideSignObservation(candidateID:"c",trackID:"t",classID:code,
                    x:cx-w/2,y:0.6-Double(i)*0.025,width:w,height:w,qualified:true)
                let d=filter.evaluate(frame:frame(Double(i)*0.25),geometry:nil,observations:[o],guidance:guidance)[0]
                XCTAssertFalse(d.shouldWithhold,"Lost acquired positive at \(i)")
            }
        }
    }
    func testRightUpGrowingNegativeCannotAcquireOutsideRoadsideBand() {
        var filter=RoadsideSignFilter()
        for (i,x) in [0.70,0.73,0.77,0.82].enumerated() {
            let o=RoadsideSignObservation(candidateID:"c",trackID:"t",classID:"zone:30",x:x,
                y:0.65-Double(i)*0.01,width:0.02+Double(i)*0.003,height:0.03+Double(i)*0.004,qualified:true)
            let d=filter.evaluate(frame:frame(Double(i)*0.25),geometry:nil,observations:[o],guidance:guidance)[0]
            XCTAssertTrue(d.shouldWithhold)
            if i>0 { XCTAssertEqual(d.trajectory,"outward_growing") }
        }
    }
    func testTownPrivilegeCannotBeInheritedByAnOrdinaryClassOnSamePhysicalTrack() {
        var filter=RoadsideSignFilter()
        XCTAssertFalse(filter.evaluate(frame:frame(0),geometry:nil,observations:[sign(0.71,code:"city:end")],guidance:guidance)[0].shouldWithhold)
        XCTAssertTrue(filter.evaluate(frame:frame(0.25),geometry:nil,observations:[sign(0.73,code:"maxspeed:30")],guidance:guidance)[0].shouldWithhold)
    }
    func testMissingFramesAndScopeChangesCannotKeepAnOldAcquisitionAlive() {
        var filter=RoadsideSignFilter()
        _=filter.evaluate(frame:frame(0),geometry:nil,observations:[sign(0.56)],guidance:guidance)
        XCTAssertTrue(filter.evaluate(frame:frame(0.75),geometry:nil,observations:[sign(0.8)],guidance:guidance)[0].shouldWithhold)
        _=filter.evaluate(frame:frame(1),geometry:nil,observations:[sign(0.56)],guidance:guidance)
        XCTAssertTrue(filter.evaluate(frame:frame(1.25,scope:"new-way"),geometry:nil,observations:[sign(0.8)],guidance:guidance)[0].shouldWithhold)
    }
    func testStationaryAndSlightDownwardMotionDoNotRejectACompatiblePositive() {
        var filter=RoadsideSignFilter()
        for (i,y) in [0.5,0.51,0.50,0.52].enumerated() {
            XCTAssertFalse(filter.evaluate(frame:frame(Double(i)*0.25),geometry:nil,
                observations:[sign(0.56,y:y)],guidance:guidance)[0].shouldWithhold)
        }
    }
    func testGuidanceUsesDefaultOrCalibrationAndIgnoresFutureLaneGeometry() throws {
        var c=VisualRoadCalibration.defaults(width:1920,height:1080,orientationKey:"rear:exif:1")
        c.revision="cal-1"
        XCTAssertEqual(try XCTUnwrap(RoadsideSignGuidance.resolve(frame:frame(1,reliable:false),calibration:c,geometry:nil)).source,"calibration")
        XCTAssertEqual(try XCTUnwrap(RoadsideSignGuidance.resolve(frame:frame(1),calibration:c,geometry:road(2))).source,"calibration")
        XCTAssertEqual(try XCTUnwrap(RoadsideSignGuidance.resolve(frame:frame(1,revision:nil),calibration:nil,geometry:nil)).source,"default")
        XCTAssertNil(RoadsideSignGuidance.resolve(frame:frame(1),calibration:nil,geometry:nil))
        c.revision="wrong"
        XCTAssertNil(RoadsideSignGuidance.resolve(frame:frame(1),calibration:c,geometry:nil))
    }
    func testNarrowFarTipDoesNotDiscardAllUsableLaneGuidance() throws {
        var c=VisualRoadCalibration.defaults(width:1920,height:1080,orientationKey:"rear:exif:1");c.revision="cal-1"
        let rows=[RoadsideSignRoadRow(y:0.48,leftX:0.5,rightX:0.51)]+(0..<8).map {
            RoadsideSignRoadRow(y:0.50+Double($0)*0.02,leftX:0.40-Double($0)*0.01,rightX:0.60+Double($0)*0.01)
        }
        let geometry=RoadsideSignGeometry(captureSessionID:"camera",captureHostSeconds:1,imageWidth:1920,imageHeight:1080,
            rotationDegrees:0,calibrationRevision:"cal-1",rows:rows,reliable:true)
        XCTAssertEqual(try XCTUnwrap(RoadsideSignGuidance.resolve(frame:frame(1),calibration:c,geometry:geometry)).source,"lane")
    }

    func testOneMissDoesNotLoseAcquiredSignOrInventAnotherObservation() {
        var filter=RoadsideSignFilter()
        _=filter.evaluate(frame:frame(0),geometry:nil,observations:[sign(0.56)],guidance:guidance)
        XCTAssertTrue(filter.evaluate(frame:frame(0.2),geometry:nil,observations:[],guidance:guidance).isEmpty)
        let d=filter.evaluate(frame:frame(0.4),geometry:nil,observations:[sign(0.76)],guidance:guidance)[0]
        XCTAssertFalse(d.shouldWithhold);XCTAssertEqual(d.observations,2)
    }
    func testRefiningAnchorDoesNotInventReverseMotionOrLoseAcquiredPositive() {
        var filter=RoadsideSignFilter()
        _=filter.evaluate(frame:frame(0),geometry:nil,observations:[sign(0.56)],guidance:guidance)
        let refined=RoadsideSignGuidance(leftAnchorX:0.6,rightAnchorX:0.8,horizonY:0.7,roadBottomY:0.92,
            source:"lane",detectorTop:0.12,detectorBottom:0.92)
        let d=filter.evaluate(frame:frame(0.25),geometry:nil,observations:[sign(0.65)],guidance:refined)[0]
        XCTAssertFalse(d.shouldWithhold);XCTAssertEqual(d.outwardDelta ?? 0,0.09,accuracy:0.000001)
    }

    func testDefaultWindowIsNativeFullHDLowerRightSquareAtBothResolutions() throws {
        for scale in [1,2] {
            let roi=RoadsideSignGuidance.defaultWindow(width:1920*scale,height:1080*scale)
            XCTAssertEqual(roi.left*1920,896,accuracy:0.000001)
            XCTAssertEqual(roi.top*1080,56,accuracy:0.000001)
            XCTAssertEqual(roi.right,1); XCTAssertEqual(roi.bottom,1)
        }
        let g=try XCTUnwrap(RoadsideSignGuidance.resolve(frame:frame(1,revision:nil),calibration:nil,geometry:nil))
        XCTAssertEqual(g.detectorLeft*1920,896,accuracy:0.000001)
        XCTAssertEqual(g.detectorTop*1080,56,accuracy:0.000001)
        XCTAssertEqual(g.detectorBottom,1)
    }
    func testLaneGuidanceTrimsOneRightWindowAndStaleRowsRestoreDefault() throws {
        let f=frame(1,revision:nil)
        let rows=(0..<8).map { RoadsideSignRoadRow(y:0.50+Double($0)*0.02,leftX:0.40,rightX:0.72) }
        func geometry(_ at:Double)->RoadsideSignGeometry {
            .init(captureSessionID:"camera",captureHostSeconds:at,imageWidth:1920,imageHeight:1080,
                rotationDegrees:0,calibrationRevision:"default",rows:rows,reliable:true)
        }
        let g=try XCTUnwrap(RoadsideSignGuidance.resolve(frame:f,calibration:nil,geometry:geometry(0.8)))
        XCTAssertEqual(g.source,"lane")
        XCTAssertEqual(g.detectorLeft,0.60,accuracy:0.000001)
        XCTAssertEqual(g.detectorRight,1)
        XCTAssertEqual(g.detectorTop,0.20,accuracy:0.000001)
        XCTAssertEqual(g.detectorBottom,0.92,accuracy:0.000001)
        for at in [0.6,1.1] {
            let fallback=try XCTUnwrap(RoadsideSignGuidance.resolve(frame:f,calibration:nil,geometry:geometry(at)))
            XCTAssertEqual(fallback.source,"default")
            XCTAssertEqual(fallback.detectorLeft*1920,896,accuracy:0.000001)
            XCTAssertEqual(fallback.detectorTop*1080,56,accuracy:0.000001)
            XCTAssertEqual(fallback.detectorBottom,1)
        }
    }

    func testNearFieldRoadFragmentCannotPushSignCropDownToItsFirstRow() throws {
        let rows=(0..<8).map { RoadsideSignRoadRow(y:0.73+Double($0)*0.02,leftX:0.40,rightX:0.60) }
        let road=RoadsideSignGeometry(captureSessionID:"camera",captureHostSeconds:0.8,imageWidth:1920,imageHeight:1080,
            rotationDegrees:0,calibrationRevision:"default",rows:rows,reliable:true)
        let g=try XCTUnwrap(RoadsideSignGuidance.resolve(frame:frame(1,revision:nil),calibration:nil,geometry:road))
        XCTAssertEqual(g.source,"lane")
        XCTAssertEqual(g.horizonY,0.73,accuracy:0.000001)
        XCTAssertEqual(g.detectorTop,0.22,accuracy:0.000001)
        // Reproduces the late right-70 panel above the near-field mask fragment.
        var filter=RoadsideSignFilter()
        XCTAssertFalse(filter.evaluate(frame:frame(1,revision:nil),geometry:road,
            observations:[sign(0.56,code:"maxspeed:70",y:0.38)],guidance:g)[0].shouldWithhold)
    }

}
