package de.youspeed.android.alpha

import org.junit.Assert.*
import org.junit.Test

class LaneDepartureEvaluatorTest {
    private val context = LaneDepartureContext("test", 1920, 1080, "landscape", "v1")
    private fun bounds(kind: LaneDepartureBoundaryKind = LaneDepartureBoundaryKind.EGO_LANE,
        verified: Boolean = true, confidence: Double? = 0.9, left: Double = 0.2, right: Double = 0.8, row: Double = 0.85) =
        LaneDepartureBoundaries(left, right, row, confidence, kind, verified)
    private fun footprint(left: Double = 0.1, right: Double = 0.3, row: Double = 0.85, verified: Boolean = true) =
        LaneDepartureFootprint(left, right, row, verified)
    private fun motion(time: Double = 10.0, speed: Double = 12.0, accuracy: Double = 4.0, turn: Double = 0.0, stable: Boolean = true) =
        LaneDepartureMotion(time, speed, accuracy, turn, stable)
    private fun sample(time: Double, key: LaneDepartureContext = context, boundaries: LaneDepartureBoundaries = bounds(),
        vehicle: LaneDepartureFootprint = footprint(), reference: Double? = 0.5) =
        LaneDepartureSample(key, time, time + 0.05, boundaries, vehicle, reference, motion(time))
    private fun confirmed(evaluator: LaneDepartureEvaluator, start: Double = 10.0, boundaries: LaneDepartureBoundaries = bounds(),
        vehicle: LaneDepartureFootprint = footprint(), reference: Double? = 0.5): LaneDepartureEvaluation {
        var result = evaluator.evaluate(sample(start, boundaries = boundaries, vehicle = vehicle, reference = reference))
        for (index in 1..3) result = evaluator.evaluate(sample(start + index * 0.2, boundaries = boundaries, vehicle = vehicle, reference = reference))
        return result
    }

    @Test fun verifiedLeftAndRightRequirePersistence() {
        for ((vehicle, side) in listOf(footprint() to LaneDepartureSide.LEFT, footprint(0.7, 0.9) to LaneDepartureSide.RIGHT)) {
            val evaluator = LaneDepartureEvaluator()
            val initial = evaluator.evaluate(sample(10.0, vehicle = vehicle))
            assertEquals(LaneDepartureStatus.CANDIDATE, initial.status); assertFalse(initial.shouldLogEvent)
            var result = initial
            for (index in 1..3) result = evaluator.evaluate(sample(10 + index * 0.2, vehicle = vehicle))
            assertEquals(LaneDepartureStatus.DEPARTURE, result.status); assertEquals(side, result.side)
            assertEquals(LaneDepartureBasis.VERIFIED_EGO_LANE, result.basis); assertTrue(result.shouldLogEvent)
            assertEquals(0.6, result.persistenceSeconds, 1e-9); assertEquals(4, result.supportingFrames)
            assertEquals("silent_diagnostic", result.mode)
        }
    }

    @Test fun roadEnvelopeNeverClaimsAnEgoLane() {
        val image = confirmed(LaneDepartureEvaluator(), boundaries = bounds(LaneDepartureBoundaryKind.ROAD_ENVELOPE, false, null), reference = 0.21)
        assertEquals(LaneDepartureStatus.CANDIDATE, image.status); assertEquals(LaneDepartureBasis.IMAGE_ROAD_EDGE, image.basis)
        assertEquals("image_edge_persistent", image.reason); assertTrue(image.shouldLogEvent)
        val verified = confirmed(LaneDepartureEvaluator(), boundaries = bounds(LaneDepartureBoundaryKind.ROAD_ENVELOPE))
        assertEquals(LaneDepartureStatus.DEPARTURE, verified.status); assertEquals(LaneDepartureBasis.VERIFIED_ROAD_EDGE, verified.basis)
    }

    @Test fun unverifiedLaneOrFootprintAbstains() {
        assertEquals("unverified_ego_lane", confirmed(LaneDepartureEvaluator(), boundaries = bounds(verified = false)).reason)
        assertEquals("unverified_ego_lane", confirmed(LaneDepartureEvaluator(), vehicle = footprint(verified = false)).reason)
        assertEquals(LaneDepartureStatus.UNKNOWN, LaneDepartureEvaluator().evaluate(sample(10.0).copy(footprint = null, imageReferenceX = null)).status)
    }

    @Test fun confidenceIsRequiredOnlyForVerifiedEvaluation() {
        for (confidence in listOf(null, 0.69)) {
            assertEquals("low_boundary_confidence", LaneDepartureEvaluator().evaluate(sample(10.0, boundaries = bounds(confidence = confidence))).reason)
        }
        assertEquals(LaneDepartureStatus.CANDIDATE, confirmed(LaneDepartureEvaluator(),
            boundaries = bounds(LaneDepartureBoundaryKind.ROAD_ENVELOPE, false, null), reference = 0.21).status)
        assertEquals("invalid_boundaries", LaneDepartureEvaluator().evaluate(sample(10.0, boundaries = bounds(confidence = Double.NaN))).reason)
    }

    @Test fun bothElapsedTimeAndFrameCountAreRequired() {
        val evaluator = LaneDepartureEvaluator()
        for (offset in listOf(0.0, 0.05, 0.1, 0.15, 0.3, 0.5)) assertFalse(evaluator.evaluate(sample(10 + offset)).shouldLogEvent)
        assertTrue(evaluator.evaluate(sample(10.6)).shouldLogEvent)
        val sparse = LaneDepartureEvaluator()
        for (offset in listOf(0.0, 0.3, 0.6)) assertFalse(sparse.evaluate(sample(10 + offset)).shouldLogEvent)
        assertTrue(sparse.evaluate(sample(10.9)).shouldLogEvent)
    }

    @Test fun gapDuplicateAndRegressionBreakPersistence() {
        val evaluator = LaneDepartureEvaluator()
        for (time in listOf(10.0, 10.2, 10.4)) evaluator.evaluate(sample(time))
        assertEquals(1, evaluator.evaluate(sample(11.0)).supportingFrames)
        assertEquals("timestamp_regression", evaluator.evaluate(sample(11.0)).reason)
        assertEquals("timestamp_regression", evaluator.evaluate(sample(10.9)).reason)
        assertEquals(1, evaluator.evaluate(sample(11.2)).supportingFrames)
    }

    @Test fun allContextChangesResetConfirmation() {
        val variants = listOf(context.copy(sessionID = "new"), context.copy(imageWidth = 1280, imageHeight = 720),
            context.copy(orientation = "portrait"), context.copy(calibrationRevision = "v2"))
        for (key in variants) {
            val evaluator = LaneDepartureEvaluator()
            for (time in listOf(10.0, 10.2, 10.4)) evaluator.evaluate(sample(time))
            assertEquals("context_changed", evaluator.evaluate(sample(10.6, key = key)).reason)
            assertEquals(1, evaluator.evaluate(sample(10.8, key = key)).supportingFrames)
        }
    }

    @Test fun motionGatesAndFreshnessAlwaysAbstain() {
        val cases = listOf(null to "missing_motion", motion(8.0) to "stale_motion", motion(10.1) to "invalid_motion",
            motion(speed = 4.9) to "speed_gate", motion(speed = Double.NaN) to "invalid_motion",
            motion(accuracy = -1.0) to "heading_uncertain", motion(accuracy = 16.0) to "heading_uncertain",
            motion(turn = -8.1) to "turning", motion(stable = false) to "camera_motion")
        for ((motion, reason) in cases) {
            val result = LaneDepartureEvaluator().evaluate(sample(10.0).copy(motion = motion))
            assertEquals(reason, result.reason); assertEquals(LaneDepartureStatus.UNKNOWN, result.status); assertFalse(result.shouldLogEvent)
        }
        for ((time, now, reason) in listOf(Triple(10.0, 10.31, "stale_frame"), Triple(10.0, 9.0, "invalid_time"), Triple(Double.NaN, 10.0, "invalid_time"))) {
            assertEquals(reason, LaneDepartureEvaluator().evaluate(sample(time).copy(nowTimeSeconds = now)).reason)
        }
    }

    @Test fun invalidGeometryOrMissingReferenceAbstains() {
        for (invalid in listOf(bounds(left = 0.8, right = 0.2), bounds(left = 0.2, right = 0.25), bounds(row = 0.2), bounds(left = Double.NaN))) {
            assertEquals("invalid_boundaries", LaneDepartureEvaluator().evaluate(sample(10.0, boundaries = invalid)).reason)
        }
        for (invalid in listOf(footprint(row = 0.8), footprint(0.9, 0.1), footprint(0.0, 1.0))) {
            assertEquals("invalid_footprint", LaneDepartureEvaluator().evaluate(sample(10.0, vehicle = invalid)).reason)
        }
        assertEquals("missing_image_reference", LaneDepartureEvaluator().evaluate(sample(10.0,
            boundaries = bounds(LaneDepartureBoundaryKind.ROAD_ENVELOPE, false), reference = null)).reason)
        assertEquals("missing_boundaries", LaneDepartureEvaluator().evaluate(sample(10.0).copy(boundaries = null, footprint = null)).reason)
    }

    @Test fun geometryJumpAndSideChangeRestartConfirmation() {
        val evaluator = LaneDepartureEvaluator()
        for (time in listOf(10.0, 10.2, 10.4)) evaluator.evaluate(sample(time))
        assertEquals(1, evaluator.evaluate(sample(10.6, vehicle = footprint(0.7, 0.9))).supportingFrames)
        assertEquals("geometry_jump", evaluator.evaluate(sample(10.8, boundaries = bounds(left = 0.4, right = 0.9))).reason)
        assertEquals(1, evaluator.evaluate(sample(11.0, boundaries = bounds(left = 0.4, right = 0.9))).supportingFrames)
    }

    @Test fun latchSurvivesDropoutAndRearmStillHonorsCooldown() {
        val evaluator = LaneDepartureEvaluator()
        assertTrue(confirmed(evaluator).shouldLogEvent)
        assertEquals("missing_motion", evaluator.evaluate(sample(10.8).copy(motion = null)).reason)
        assertEquals("episode_latched", confirmed(evaluator, start = 11.0).reason)
        for (time in listOf(11.8, 12.05, 12.3)) {
            assertEquals(LaneDepartureStatus.INSIDE, evaluator.evaluate(sample(time, vehicle = footprint(0.4, 0.6))).status)
        }
        assertEquals("cooldown", confirmed(evaluator, start = 12.5).reason)
        for (index in 1..12) assertFalse(evaluator.evaluate(sample(13.1 + index * 0.2)).shouldLogEvent)
        assertTrue(evaluator.evaluate(sample(15.7)).shouldLogEvent)
        assertEquals("episode_latched", evaluator.evaluate(sample(15.9)).reason)
    }

    @Test fun imageInteriorIsNotVehicleInsideAndMarginAbstains() {
        val road = bounds(LaneDepartureBoundaryKind.ROAD_ENVELOPE, false, null)
        val interior = LaneDepartureEvaluator().evaluate(sample(10.0, boundaries = road))
        assertEquals(LaneDepartureStatus.UNKNOWN, interior.status); assertEquals("image_reference_within_road", interior.reason)
        assertEquals("boundary_margin_uncertain", LaneDepartureEvaluator().evaluate(sample(10.0, boundaries = road, reference = 0.24)).reason)
    }

    @Test fun resetClearsEpisodeAndDiagnosticFieldsHaveNoTLC() {
        val evaluator = LaneDepartureEvaluator()
        assertTrue(confirmed(evaluator).shouldLogEvent)
        evaluator.reset()
        val output = confirmed(evaluator, start = 0.0)
        assertTrue(output.shouldLogEvent)
        assertEquals("silent_diagnostic", output.mode); assertEquals("verified_ego_lane", output.basis.rawValue)
        assertFalse(output.javaClass.declaredFields.any { it.name.lowercase().contains("tlc") || it.name.lowercase().contains("alert") })
    }
}
