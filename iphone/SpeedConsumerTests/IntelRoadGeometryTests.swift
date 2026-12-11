import XCTest
@testable import SpeedConsumer

final class IntelRoadGeometryTests: XCTestCase {
    func testLandscapeExclusionUsesSourceCoordinatesWithoutStretching() {
        for width in [1920,3840] {
            let crop = IntelRoadCrop(sourceSize:CGSize(width:width,height:width*9/16),horizon:0.42,roadBottomY:0.84)
            XCTAssertEqual(crop.scaledHeight,504,accuracy:1e-8)
            let bottom = crop.sourcePoint(LanePoint(x:0.5,y:Double(crop.roadRows.upperBound-1)/511))
            XCTAssertLessThan(bottom.y,0.84)
            XCTAssertGreaterThan(bottom.y,0.83)
            XCTAssertEqual(crop.sourcePoint(LanePoint(x:0.25,y:0.5)).x,0.25)
        }
    }

    func testMaskNeverQueriesExcludedDashboardAndTrimsOnlyLowerJumps() throws {
        var maximumY = -1
        let outline = try XCTUnwrap(RoadMaskOutline.trace(width:100,height:100,imageRows:42..<84,lowerCleanupStartY:0.70) { x,y in
            maximumY=max(maximumY,y)
            return y>=78 ? (45..<55).contains(x) : (20..<80).contains(x)
        })
        XCTAssertEqual(maximumY,83)
        XCTAssertLessThan(outline.rows[0].left.y,0.78)
        XCTAssertEqual(outline.rows[0].left.x,0.2)
        let distant = try XCTUnwrap(RoadMaskOutline.trace(width:100,height:100,imageRows:42..<84,lowerCleanupStartY:0.70) { x,y in
            y>=60 ? (40..<60).contains(x) : (20..<80).contains(x)
        })
        XCTAssertGreaterThan(distant.rows[0].left.y,0.80)
        XCTAssertTrue(distant.rows.contains { $0.left.x==0.2 })
    }

    func testLowHorizonPerspectiveKeepsSteepButNarrowingSides() throws {
        let outline=try XCTUnwrap(RoadMaskOutline.trace(width:100,height:100,imageRows:42..<84,lowerCleanupStartY:0.70) { x,y in
            abs(x-50) < max(2,(y-70)*4)
        })
        XCTAssertGreaterThan(outline.rows[0].left.y,0.82)
        XCTAssertGreaterThan(outline.rows.count,30)
    }

    func testPaintUsesRelativeContrastButRejectsLowSemanticEvidenceAndGlareColor() {
        XCTAssertTrue(IntelPaintContrast.qualifies(probability:0.7,red:65,green:65,blue:65,adjacentRoadLuma:[35,40,42]))
        XCTAssertTrue(IntelPaintContrast.qualifies(probability:0.7,red:200,green:200,blue:200,adjacentRoadLuma:[100,105,110]))
        XCTAssertFalse(IntelPaintContrast.qualifies(probability:0.4,red:230,green:230,blue:230,adjacentRoadLuma:[30,40]))
        XCTAssertFalse(IntelPaintContrast.qualifies(probability:0.7,red:180,green:180,blue:180,adjacentRoadLuma:[178,180]))
        XCTAssertFalse(IntelPaintContrast.qualifies(probability:0.7,red:200,green:110,blue:40,adjacentRoadLuma:[30,40]))
        XCTAssertFalse(IntelPaintContrast.qualifies(probability:0.7,red:25,green:25,blue:25,adjacentRoadLuma:[3,4]))
        XCTAssertFalse(IntelPaintContrast.qualifies(probability:0.7,red:100,green:100,blue:100,adjacentRoadLuma:[]))
    }

    func testCenterRejectsWideBlobsAndNeverSynthesizesGeometricMidpoint() throws {
        let road=try XCTUnwrap(RoadMaskOutline.trace(width:100,height:100,imageRows:42..<92) { x,_ in (10..<90).contains(x) })
        XCTAssertTrue(IntelRoadOverlay.centerMarkings(in:road,width:100,height:100,isPaint:{_,_ in false}).isEmpty)
        XCTAssertTrue(IntelRoadOverlay.centerMarkings(in:road,width:100,height:100,isPaint:{x,_ in (35..<65).contains(x)}).isEmpty)
        XCTAssertFalse(IntelRoadOverlay.centerMarkings(in:road,width:100,height:100,isPaint:{x,_ in (49..<52).contains(x)}).isEmpty)
        XCTAssertTrue(IntelRoadOverlay.centerMarkings(in:road,width:100,height:100,isPaint:{x,y in abs(x-(3*y-150))<=1}).isEmpty)
    }

    func testCenterSmoothingNeedsCurrentEvidenceAndResetsAcrossScopeOrTime() {
        func segment(_ x:Double)->[[LanePoint]] { [(0..<6).map { LanePoint(x:x,y:0.8-Double($0)*0.01) }] }
        var tracker=IntelCenterMarkingTracker()
        XCTAssertEqual(tracker.update(segment(0.5),capturedAtSeconds:1,scopeKey:"one"),segment(0.5))
        let smoothed=tracker.update(segment(0.52),capturedAtSeconds:1.2,scopeKey:"one")
        XCTAssertGreaterThan(smoothed[0][0].x,0.512)
        XCTAssertLessThan(smoothed[0][0].x,0.52)
        XCTAssertEqual(smoothed[0].map(\.y),segment(0.52)[0].map(\.y))
        XCTAssertTrue(tracker.update([],capturedAtSeconds:1.4,scopeKey:"one").isEmpty)
        XCTAssertEqual(tracker.update(segment(0.53),capturedAtSeconds:1.6,scopeKey:"one"),segment(0.53))
        XCTAssertEqual(tracker.update(segment(0.54),capturedAtSeconds:2.1,scopeKey:"one"),segment(0.54))
        XCTAssertEqual(tracker.update(segment(0.55),capturedAtSeconds:2.3,scopeKey:"two"),segment(0.55))
        XCTAssertEqual(tracker.update(segment(0.56),capturedAtSeconds:2.2,scopeKey:"two"),segment(0.56))
        XCTAssertTrue(tracker.update(segment(0.56),capturedAtSeconds:.nan,scopeKey:"two").isEmpty)
    }

    func testLegacyCalibrationLoadsDefaultExclusionAndSixthStepOnlyMovesBottom() throws {
        var profile=VisualRoadCalibration.defaults(width:1920,height:1080,orientationKey:"rear:exif:1")
        let data=try JSONEncoder().encode(profile)
        var object=try XCTUnwrap(JSONSerialization.jsonObject(with:data) as? [String:Any])
        object.removeValue(forKey:"roadBottomY")
        let legacy=try JSONDecoder().decode(VisualRoadCalibration.self,from:JSONSerialization.data(withJSONObject:object))
        XCTAssertEqual(legacy.roadBottomY,0.92)
        profile.move(step:5,dx:0.2,dy:-0.02)
        XCTAssertEqual(profile.roadBottomY,0.90,accuracy:1e-12)
        XCTAssertEqual(profile.leftBottom.x,0)
        XCTAssertTrue(profile.isValid)
        XCTAssertEqual(try JSONDecoder().decode(VisualRoadCalibration.self,from:JSONEncoder().encode(profile)),profile)
        profile.roadBottomY=0.1
        XCTAssertFalse(profile.isValid)
    }
}
