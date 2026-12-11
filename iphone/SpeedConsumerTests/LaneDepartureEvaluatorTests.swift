import XCTest
@testable import SpeedConsumer

final class LaneDepartureEvaluatorTests: XCTestCase {
    private let context = LaneDepartureContext(sessionID: "test", imageWidth: 1920, imageHeight: 1080,
                                               orientation: "landscape", calibrationRevision: "v1")
    private func bounds(_ kind: LaneDepartureBoundaryKind = .egoLane, verified: Bool = true,
                        confidence: Double? = 0.9, left: Double = 0.2, right: Double = 0.8, row: Double = 0.85) -> LaneDepartureBoundaries {
        LaneDepartureBoundaries(leftX: left, rightX: right, rowY: row, confidence: confidence, kind: kind, verified: verified)
    }
    private func footprint(_ left: Double = 0.1, _ right: Double = 0.3, row: Double = 0.85, verified: Bool = true) -> LaneDepartureFootprint {
        LaneDepartureFootprint(leftX: left, rightX: right, rowY: row, verified: verified)
    }
    private func motion(_ time: Double = 10, speed: Double = 12, accuracy: Double = 4, turn: Double = 0, stable: Bool = true) -> LaneDepartureMotion {
        LaneDepartureMotion(timeSeconds: time, speedMetersPerSecond: speed, headingAccuracyDegrees: accuracy,
                            turnRateDegreesPerSecond: turn, cameraStable: stable)
    }
    private func sample(_ time: Double, context key: LaneDepartureContext? = nil, boundaries: LaneDepartureBoundaries? = nil,
                        footprint vehicle: LaneDepartureFootprint? = nil, reference: Double? = 0.5) -> LaneDepartureSample {
        LaneDepartureSample(context: key ?? context, captureTimeSeconds: time, nowTimeSeconds: time + 0.05,
                            boundaries: boundaries ?? bounds(), footprint: vehicle ?? footprint(),
                            imageReferenceX: reference, motion: motion(time))
    }
    private func replacing(_ sample: LaneDepartureSample, motion: LaneDepartureMotion?) -> LaneDepartureSample {
        LaneDepartureSample(context: sample.context, captureTimeSeconds: sample.captureTimeSeconds,
                            nowTimeSeconds: sample.nowTimeSeconds, boundaries: sample.boundaries, footprint: sample.footprint,
                            imageReferenceX: sample.imageReferenceX, motion: motion)
    }
    private func confirmed(_ evaluator: LaneDepartureEvaluator, start: Double = 10,
                           boundaries: LaneDepartureBoundaries? = nil, footprint: LaneDepartureFootprint? = nil,
                           reference: Double? = 0.5) -> LaneDepartureEvaluation {
        var result = evaluator.evaluate(sample(start, boundaries: boundaries, footprint: footprint, reference: reference))
        for index in 1...3 {
            result = evaluator.evaluate(sample(start + Double(index) * 0.2, boundaries: boundaries, footprint: footprint, reference: reference))
        }
        return result
    }

    func testVerifiedLeftAndRightRequirePersistence() {
        for (vehicle, side) in [(footprint(), LaneDepartureSide.left), (footprint(0.7, 0.9), .right)] {
            let evaluator = LaneDepartureEvaluator()
            let initial = evaluator.evaluate(sample(10, footprint: vehicle))
            XCTAssertEqual(initial.status, .candidate); XCTAssertFalse(initial.shouldLogEvent)
            var result = initial
            for index in 1...3 { result = evaluator.evaluate(sample(10 + Double(index) * 0.2, footprint: vehicle)) }
            XCTAssertEqual(result.status, .departure); XCTAssertEqual(result.side, side)
            XCTAssertEqual(result.basis, .verifiedEgoLane); XCTAssertTrue(result.shouldLogEvent)
            XCTAssertEqual(result.persistenceSeconds, 0.6, accuracy: 1e-9); XCTAssertEqual(result.supportingFrames, 4)
            XCTAssertEqual(result.mode, "silent_diagnostic")
        }
    }

    func testRoadEnvelopeNeverClaimsAnEgoLane() {
        let image = confirmed(LaneDepartureEvaluator(), boundaries: bounds(.roadEnvelope, verified: false, confidence: nil), reference: 0.21)
        XCTAssertEqual(image.status, .candidate); XCTAssertEqual(image.basis, .imageRoadEdge)
        XCTAssertEqual(image.reason, "image_edge_persistent"); XCTAssertTrue(image.shouldLogEvent)
        let verified = confirmed(LaneDepartureEvaluator(), boundaries: bounds(.roadEnvelope))
        XCTAssertEqual(verified.status, .departure); XCTAssertEqual(verified.basis, .verifiedRoadEdge)
    }

    func testUnverifiedLaneOrFootprintAbstains() {
        XCTAssertEqual(confirmed(LaneDepartureEvaluator(), boundaries: bounds(verified: false)).reason, "unverified_ego_lane")
        XCTAssertEqual(confirmed(LaneDepartureEvaluator(), footprint: footprint(verified: false)).reason, "unverified_ego_lane")
        let input = LaneDepartureSample(context: context, captureTimeSeconds: 10, nowTimeSeconds: 10,
                                        boundaries: bounds(), footprint: nil, imageReferenceX: nil, motion: motion())
        XCTAssertEqual(LaneDepartureEvaluator().evaluate(input).status, .unknown)
    }

    func testConfidenceIsRequiredOnlyForVerifiedEvaluation() {
        for confidence: Double? in [nil, 0.69] {
            XCTAssertEqual(LaneDepartureEvaluator().evaluate(sample(10, boundaries: bounds(confidence: confidence))).reason, "low_boundary_confidence")
        }
        XCTAssertEqual(confirmed(LaneDepartureEvaluator(), boundaries: bounds(.roadEnvelope, verified: false, confidence: nil), reference: 0.21).status, .candidate)
        XCTAssertEqual(LaneDepartureEvaluator().evaluate(sample(10, boundaries: bounds(confidence: .nan))).reason, "invalid_boundaries")
    }

    func testBothElapsedTimeAndFrameCountAreRequired() {
        let evaluator = LaneDepartureEvaluator()
        for offset in [0.0, 0.05, 0.1, 0.15, 0.3, 0.5] {
            XCTAssertFalse(evaluator.evaluate(sample(10 + offset)).shouldLogEvent)
        }
        XCTAssertTrue(evaluator.evaluate(sample(10.6)).shouldLogEvent)
        let sparse = LaneDepartureEvaluator()
        for offset in [0.0, 0.3, 0.6] { XCTAssertFalse(sparse.evaluate(sample(10 + offset)).shouldLogEvent) }
        XCTAssertTrue(sparse.evaluate(sample(10.9)).shouldLogEvent)
    }

    func testGapDuplicateAndRegressionBreakPersistence() {
        let evaluator = LaneDepartureEvaluator()
        for time in [10.0, 10.2, 10.4] { _ = evaluator.evaluate(sample(time)) }
        XCTAssertEqual(evaluator.evaluate(sample(11)).supportingFrames, 1)
        XCTAssertEqual(evaluator.evaluate(sample(11)).reason, "timestamp_regression")
        XCTAssertEqual(evaluator.evaluate(sample(10.9)).reason, "timestamp_regression")
        XCTAssertEqual(evaluator.evaluate(sample(11.2)).supportingFrames, 1)
    }

    func testAllContextChangesResetConfirmation() {
        let variants = [
            LaneDepartureContext(sessionID: "new", imageWidth: 1920, imageHeight: 1080, orientation: "landscape", calibrationRevision: "v1"),
            LaneDepartureContext(sessionID: "test", imageWidth: 1280, imageHeight: 720, orientation: "landscape", calibrationRevision: "v1"),
            LaneDepartureContext(sessionID: "test", imageWidth: 1920, imageHeight: 1080, orientation: "portrait", calibrationRevision: "v1"),
            LaneDepartureContext(sessionID: "test", imageWidth: 1920, imageHeight: 1080, orientation: "landscape", calibrationRevision: "v2")
        ]
        for key in variants {
            let evaluator = LaneDepartureEvaluator()
            for time in [10.0, 10.2, 10.4] { _ = evaluator.evaluate(sample(time)) }
            XCTAssertEqual(evaluator.evaluate(sample(10.6, context: key)).reason, "context_changed")
            XCTAssertEqual(evaluator.evaluate(sample(10.8, context: key)).supportingFrames, 1)
        }
    }

    func testMotionGatesAndFreshnessAlwaysAbstain() {
        let cases: [(LaneDepartureMotion?, String)] = [
            (nil, "missing_motion"), (motion(8), "stale_motion"), (motion(10.1), "invalid_motion"),
            (motion(speed: 4.9), "speed_gate"), (motion(speed: .nan), "invalid_motion"),
            (motion(accuracy: -1), "heading_uncertain"), (motion(accuracy: 16), "heading_uncertain"),
            (motion(turn: -8.1), "turning"), (motion(stable: false), "camera_motion")
        ]
        for (motion, reason) in cases {
            let result = LaneDepartureEvaluator().evaluate(replacing(sample(10), motion: motion))
            XCTAssertEqual(result.reason, reason); XCTAssertEqual(result.status, .unknown); XCTAssertFalse(result.shouldLogEvent)
        }
        for (time, now, reason) in [(10.0, 10.31, "stale_frame"), (10.0, 9.0, "invalid_time"), (Double.nan, 10.0, "invalid_time")] {
            let input = LaneDepartureSample(context: context, captureTimeSeconds: time, nowTimeSeconds: now,
                                            boundaries: bounds(), footprint: footprint(), imageReferenceX: 0.5, motion: motion())
            XCTAssertEqual(LaneDepartureEvaluator().evaluate(input).reason, reason)
        }
    }

    func testInvalidGeometryOrMissingReferenceAbstains() {
        for invalid in [bounds(left: 0.8, right: 0.2), bounds(left: 0.2, right: 0.25), bounds(row: 0.2), bounds(left: .nan)] {
            XCTAssertEqual(LaneDepartureEvaluator().evaluate(sample(10, boundaries: invalid)).reason, "invalid_boundaries")
        }
        for invalid in [footprint(row: 0.8), footprint(0.9, 0.1), footprint(0, 1)] {
            XCTAssertEqual(LaneDepartureEvaluator().evaluate(sample(10, footprint: invalid)).reason, "invalid_footprint")
        }
        XCTAssertEqual(LaneDepartureEvaluator().evaluate(sample(10, boundaries: bounds(.roadEnvelope, verified: false), reference: nil)).reason, "missing_image_reference")
        let input = LaneDepartureSample(context: context, captureTimeSeconds: 10, nowTimeSeconds: 10,
                                        boundaries: nil, footprint: nil, imageReferenceX: nil, motion: motion())
        XCTAssertEqual(LaneDepartureEvaluator().evaluate(input).reason, "missing_boundaries")
    }

    func testGeometryJumpAndSideChangeRestartConfirmation() {
        let evaluator = LaneDepartureEvaluator()
        for time in [10.0, 10.2, 10.4] { _ = evaluator.evaluate(sample(time)) }
        XCTAssertEqual(evaluator.evaluate(sample(10.6, footprint: footprint(0.7, 0.9))).supportingFrames, 1)
        XCTAssertEqual(evaluator.evaluate(sample(10.8, boundaries: bounds(left: 0.4, right: 0.9))).reason, "geometry_jump")
        XCTAssertEqual(evaluator.evaluate(sample(11, boundaries: bounds(left: 0.4, right: 0.9))).supportingFrames, 1)
    }

    func testLatchSurvivesDropoutAndRearmStillHonorsCooldown() {
        let evaluator = LaneDepartureEvaluator()
        XCTAssertTrue(confirmed(evaluator).shouldLogEvent)
        XCTAssertEqual(evaluator.evaluate(replacing(sample(10.8), motion: nil)).reason, "missing_motion")
        XCTAssertEqual(confirmed(evaluator, start: 11).reason, "episode_latched")
        for time in [11.8, 12.05, 12.3] {
            XCTAssertEqual(evaluator.evaluate(sample(time, footprint: footprint(0.4, 0.6))).status, .inside)
        }
        XCTAssertEqual(confirmed(evaluator, start: 12.5).reason, "cooldown")
        for index in 1...12 { XCTAssertFalse(evaluator.evaluate(sample(13.1 + Double(index) * 0.2)).shouldLogEvent) }
        XCTAssertTrue(evaluator.evaluate(sample(15.7)).shouldLogEvent)
        XCTAssertEqual(evaluator.evaluate(sample(15.9)).reason, "episode_latched")
    }

    func testImageInteriorIsNotVehicleInsideAndMarginAbstains() {
        let road = bounds(.roadEnvelope, verified: false, confidence: nil)
        let interior = LaneDepartureEvaluator().evaluate(sample(10, boundaries: road))
        XCTAssertEqual(interior.status, .unknown); XCTAssertEqual(interior.reason, "image_reference_within_road")
        XCTAssertEqual(LaneDepartureEvaluator().evaluate(sample(10, boundaries: road, reference: 0.24)).reason, "boundary_margin_uncertain")
    }

    func testResetClearsEpisodeAndDiagnosticSerializationHasNoTLC() throws {
        let evaluator = LaneDepartureEvaluator()
        XCTAssertTrue(confirmed(evaluator).shouldLogEvent)
        evaluator.reset()
        let output = confirmed(evaluator, start: 0)
        XCTAssertTrue(output.shouldLogEvent)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(output)) as? [String: Any])
        XCTAssertEqual(json["mode"] as? String, "silent_diagnostic")
        XCTAssertEqual(json["basis"] as? String, "verified_ego_lane")
        XCTAssertFalse(json.keys.contains { $0.lowercased().contains("tlc") || $0.lowercased().contains("alert") })
    }
}
