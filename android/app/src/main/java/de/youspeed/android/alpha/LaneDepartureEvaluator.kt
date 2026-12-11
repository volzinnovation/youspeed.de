package de.youspeed.android.alpha

import kotlin.math.abs

/** Geometry is normalized in the same upright camera image (top-left origin). */
internal data class LaneDepartureContext(
    val sessionID: String,
    val imageWidth: Int,
    val imageHeight: Int,
    val orientation: String,
    val calibrationRevision: String
)

internal enum class LaneDepartureBoundaryKind(val rawValue: String) {
    EGO_LANE("ego_lane"), ROAD_ENVELOPE("road_envelope")
}

internal data class LaneDepartureBoundaries(
    val leftX: Double,
    val rightX: Double,
    val rowY: Double,
    // Structural road-mask outlines do not provide calibrated confidence scores.
    val confidence: Double?,
    val kind: LaneDepartureBoundaryKind,
    // Requires separately validated boundary identity and image geometry.
    val verified: Boolean
)

internal data class LaneDepartureFootprint(
    val leftX: Double, val rightX: Double, val rowY: Double,
    // Requires a validated projection of the actual vehicle at the boundary row.
    val verified: Boolean
)

internal data class LaneDepartureMotion(
    // Oldest timestamp used by these motion measurements; same clock as capture.
    val timeSeconds: Double,
    val speedMetersPerSecond: Double,
    val headingAccuracyDegrees: Double,
    val turnRateDegreesPerSecond: Double,
    val cameraStable: Boolean
)

internal data class LaneDepartureSample(
    val context: LaneDepartureContext,
    // Monotonic timestamps. Boundaries must be freshly observed at this capture.
    val captureTimeSeconds: Double,
    val nowTimeSeconds: Double,
    val boundaries: LaneDepartureBoundaries?,
    val footprint: LaneDepartureFootprint?,
    // Calibrated camera reference at boundaries.rowY; never a vehicle footprint.
    val imageReferenceX: Double?,
    val motion: LaneDepartureMotion?
)

internal enum class LaneDepartureStatus(val rawValue: String) {
    UNKNOWN("unknown"), INSIDE("inside"), CANDIDATE("candidate"), DEPARTURE("departure")
}
internal enum class LaneDepartureSide(val rawValue: String) { LEFT("left"), RIGHT("right") }
internal enum class LaneDepartureBasis(val rawValue: String) {
    UNAVAILABLE("unavailable"), VERIFIED_EGO_LANE("verified_ego_lane"),
    VERIFIED_ROAD_EDGE("verified_road_edge"), IMAGE_ROAD_EDGE("image_road_edge")
}

internal data class LaneDepartureEvaluation(
    val mode: String,
    val status: LaneDepartureStatus,
    val side: LaneDepartureSide?,
    val basis: LaneDepartureBasis,
    val reason: String,
    // Diagnostic event logging only. Never connect this flag to a driver alert.
    val shouldLogEvent: Boolean,
    val persistenceSeconds: Double,
    val supportingFrames: Int
)

/** Pure, serial-use state machine with unvalidated diagnostic defaults. No metric TLC. */
internal class LaneDepartureEvaluator {
    private var context: LaneDepartureContext? = null
    private var lastCapture: Double? = null
    private var previousBoundaries: LaneDepartureBoundaries? = null
    private var candidateSide: LaneDepartureSide? = null
    private var candidateBasis: LaneDepartureBasis? = null
    private var candidateStart: Double? = null
    private var candidateFrames = 0
    private var insideStart: Double? = null
    private var insideFrames = 0
    private var eventLatched = false
    private var lastEvent: Double? = null

    fun reset() {
        context = null
        lastCapture = null
        clearEvidence()
        eventLatched = false
        lastEvent = null
    }

    fun evaluate(sample: LaneDepartureSample): LaneDepartureEvaluation {
        val time = sample.captureTimeSeconds
        if (!time.isFinite() || !sample.nowTimeSeconds.isFinite() || time < 0 || sample.nowTimeSeconds < time)
            return unknown("invalid_time")
        if (sample.nowTimeSeconds - time > 0.30) return unknown("stale_frame")
        val key = sample.context
        if (key.sessionID.isEmpty() || key.imageWidth <= 0 || key.imageHeight <= 0 ||
            key.orientation.isEmpty() || key.calibrationRevision.isEmpty()) return unknown("invalid_context")
        if (context != null && context != key) {
            reset()
            context = key
            lastCapture = time
            return unknown("context_changed")
        }
        context = key
        lastCapture?.let { prior ->
            if (time <= prior) return unknown("timestamp_regression")
            if (time - prior > 0.35) clearEvidence()
        }
        lastCapture = time
        val motion = sample.motion ?: return unknown("missing_motion")
        if (!motion.timeSeconds.isFinite() || motion.timeSeconds < 0 || motion.timeSeconds > time ||
            !motion.speedMetersPerSecond.isFinite() || !motion.headingAccuracyDegrees.isFinite() ||
            !motion.turnRateDegreesPerSecond.isFinite()) return unknown("invalid_motion")
        if (time - motion.timeSeconds > 1.5) return unknown("stale_motion")
        if (motion.speedMetersPerSecond < 5 || motion.speedMetersPerSecond > 80) return unknown("speed_gate")
        if (motion.headingAccuracyDegrees < 0 || motion.headingAccuracyDegrees > 15) return unknown("heading_uncertain")
        if (abs(motion.turnRateDegreesPerSecond) > 8) return unknown("turning")
        if (!motion.cameraStable) return unknown("camera_motion")
        val bounds = sample.boundaries ?: return unknown("missing_boundaries")
        if (!validUnit(bounds.leftX) || !validUnit(bounds.rightX) || !validUnit(bounds.rowY) ||
            bounds.rowY < 0.5 || bounds.rowY > 0.98 || bounds.rightX - bounds.leftX < 0.10 ||
            (bounds.confidence != null && !validUnit(bounds.confidence))) return unknown("invalid_boundaries")
        previousBoundaries?.let { prior ->
            if (prior.kind != bounds.kind || prior.verified != bounds.verified) clearEvidence()
            else if (abs(prior.leftX - bounds.leftX) > 0.12 || abs(prior.rightX - bounds.rightX) > 0.12 ||
                abs(prior.rowY - bounds.rowY) > 0.02) {
                val result = unknown("geometry_jump")
                previousBoundaries = bounds
                return result
            }
        }
        previousBoundaries = bounds
        val basis: LaneDepartureBasis
        val side: LaneDepartureSide?
        val clearInside: Boolean
        val footprint = sample.footprint
        if (bounds.verified && footprint != null && footprint.verified) {
            if (bounds.confidence == null || bounds.confidence < 0.7) return unknown("low_boundary_confidence")
            if (!validUnit(footprint.leftX) || !validUnit(footprint.rightX) || !validUnit(footprint.rowY) ||
                footprint.leftX >= footprint.rightX || abs(footprint.rowY - bounds.rowY) > 0.01 ||
                footprint.rightX - footprint.leftX >= bounds.rightX - bounds.leftX) return unknown("invalid_footprint")
            basis = if (bounds.kind == LaneDepartureBoundaryKind.EGO_LANE) LaneDepartureBasis.VERIFIED_EGO_LANE
                    else LaneDepartureBasis.VERIFIED_ROAD_EDGE
            val left = footprint.leftX < bounds.leftX - 0.01
            val right = footprint.rightX > bounds.rightX + 0.01
            if (left && right) return unknown("ambiguous_sides")
            side = if (left) LaneDepartureSide.LEFT else if (right) LaneDepartureSide.RIGHT else null
            clearInside = footprint.leftX >= bounds.leftX + 0.02 && footprint.rightX <= bounds.rightX - 0.02
        } else {
            if (bounds.kind != LaneDepartureBoundaryKind.ROAD_ENVELOPE) return unknown("unverified_ego_lane")
            val reference = sample.imageReferenceX
            if (reference == null || !validUnit(reference)) return unknown("missing_image_reference")
            basis = LaneDepartureBasis.IMAGE_ROAD_EDGE
            val margin = 0.05 * (bounds.rightX - bounds.leftX)
            side = if (reference <= bounds.leftX + margin) LaneDepartureSide.LEFT
                   else if (reference >= bounds.rightX - margin) LaneDepartureSide.RIGHT else null
            clearInside = reference >= bounds.leftX + 2 * margin && reference <= bounds.rightX - 2 * margin
        }
        if (side == null) {
            clearCandidate()
            if (clearInside) {
                if (insideStart == null) insideStart = time
                insideFrames += 1
                if (time - (insideStart ?: time) + 1e-9 >= 0.5 && insideFrames >= 3) eventLatched = false
                return result(status = if (basis == LaneDepartureBasis.IMAGE_ROAD_EDGE) LaneDepartureStatus.UNKNOWN else LaneDepartureStatus.INSIDE,
                    basis = basis, reason = if (basis == LaneDepartureBasis.IMAGE_ROAD_EDGE) "image_reference_within_road" else "footprint_inside")
            }
            insideStart = null
            insideFrames = 0
            return result(status = LaneDepartureStatus.UNKNOWN, basis = basis, reason = "boundary_margin_uncertain")
        }
        insideStart = null
        insideFrames = 0
        if (candidateSide != side || candidateBasis != basis) {
            clearCandidate()
            candidateSide = side
            candidateBasis = basis
            candidateStart = time
        }
        candidateFrames += 1
        val elapsed = time - (candidateStart ?: time)
        val persistent = candidateFrames >= 4 && elapsed + 1e-9 >= 0.6
        val cooldownOver = lastEvent?.let { time - it + 1e-9 >= 5 } ?: true
        val emit = persistent && !eventLatched && cooldownOver
        var reason = if (basis == LaneDepartureBasis.IMAGE_ROAD_EDGE) "image_edge_candidate" else "footprint_crossing_candidate"
        if (persistent) {
            reason = if (basis == LaneDepartureBasis.IMAGE_ROAD_EDGE) "image_edge_persistent" else "verified_boundary_crossing"
            if (eventLatched) reason = "episode_latched"
            else if (!cooldownOver) reason = "cooldown"
        }
        if (emit) {
            eventLatched = true
            lastEvent = time
        }
        return result(status = if (persistent && basis != LaneDepartureBasis.IMAGE_ROAD_EDGE) LaneDepartureStatus.DEPARTURE else LaneDepartureStatus.CANDIDATE,
            side = side, basis = basis, reason = reason, emit = emit, duration = elapsed, frames = candidateFrames)
    }

    private fun validUnit(value: Double) = value.isFinite() && value >= 0 && value <= 1

    private fun clearCandidate() {
        candidateSide = null
        candidateBasis = null
        candidateStart = null
        candidateFrames = 0
    }

    private fun clearEvidence() {
        clearCandidate()
        insideStart = null
        insideFrames = 0
        previousBoundaries = null
    }

    private fun unknown(reason: String): LaneDepartureEvaluation {
        // Dropouts break persistence but cannot rearm an already logged episode.
        clearEvidence()
        return result(status = LaneDepartureStatus.UNKNOWN, reason = reason)
    }

    private fun result(status: LaneDepartureStatus, side: LaneDepartureSide? = null,
        basis: LaneDepartureBasis = LaneDepartureBasis.UNAVAILABLE, reason: String,
        emit: Boolean = false, duration: Double = 0.0, frames: Int = 0) = LaneDepartureEvaluation(
            "silent_diagnostic", status, side, basis, reason, emit, duration, frames)
}
