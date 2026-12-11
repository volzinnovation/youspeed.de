package de.youspeed.android.alpha

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/** Upright full-source normalized image edges, not metric ground positions. */
data class RoadsideSignRoadRow(val y: Double, val leftX: Double, val rightX: Double)
data class RoadsideSignGeometry(
    val captureSessionID: String, val captureHostSeconds: Double,
    val imageWidth: Int, val imageHeight: Int, val rotationDegrees: Int,
    val calibrationRevision: String, val rows: List<RoadsideSignRoadRow>, val reliable: Boolean,
)
data class RoadsideSignFrame(
    val scopeID: String, val captureSessionID: String?, val captureHostSeconds: Double?,
    val imageWidth: Int, val imageHeight: Int, val rotationDegrees: Int,
    val calibrationRevision: String?, val drivesOnLeft: Boolean, val roadContextReliable: Boolean,
)
data class RoadsideSignObservation(
    val candidateID: String, val trackID: String?, val classID: String,
    val x: Double, val y: Double, val width: Double, val height: Double, val qualified: Boolean,
)
data class RoadsideSignDecision(
    val candidateID: String, val trackID: String?, val status: String, val reason: String,
    val bandLeft: Double? = null, val bandRight: Double? = null, val roadAgeMs: Double? = null,
    val observations: Int = 0, val distinctRoadFrames: Int = 0,
) {
    val shouldWithhold: Boolean get() = status == "pending" || status == "outside"
    fun diagnosticFields(): Map<String, Any?> = mapOf("candidateID" to candidateID, "trackID" to trackID,
        "status" to status, "reason" to reason, "bandLeft" to bandLeft, "bandRight" to bandRight,
        "roadAgeMs" to roadAgeMs, "observations" to observations, "distinctRoadFrames" to distinctRoadFrames)
}

/** Additional bounded admission predicate. Unknown preserves baseline; no waits or inference. */
class RoadsideSignFilter {
    companion object {
        /** Reuse the existing 1.5 s candidate burst only while this filter alone waits. */
        fun requestsCandidateBurst(decisions: List<RoadsideSignDecision>, qualifiedCandidateIDs: Set<String>,
            otherwiseWithheld: Set<String>): Boolean = decisions.any {
                it.status == "pending" && it.candidateID in qualifiedCandidateIDs && it.candidateID !in otherwiseWithheld
            }
    }
    private data class History(var first: Double, var last: Double, var count: Int,
        var lastRoad: Double, var roadFrames: Int, var lower: Double, var upper: Double,
        var classID: String, var timedOut: Boolean = false, var confirmed: Boolean = false)
    private var scopeID: String? = null
    private val history = mutableMapOf<String, History>()
    fun reset() { scopeID = null; history.clear() }
    fun evaluate(frame: RoadsideSignFrame, geometry: RoadsideSignGeometry?,
        observations: List<RoadsideSignObservation>): List<RoadsideSignDecision> {
        val key = "${frame.scopeID}|${frame.captureSessionID}|${frame.imageWidth}x${frame.imageHeight}:${frame.rotationDegrees}|${frame.calibrationRevision}|${frame.drivesOnLeft}"
        if (scopeID != key) { reset(); scopeID = key }
        val bounded = observations.take(32)
        history.keys.retainAll(bounded.mapNotNull { it.trackID }.toSet())
        val invalid = invalidReason(frame, geometry)
        if (invalid != null) history.clear()
        return bounded.map { observation ->
            var result = RoadsideSignDecision(observation.candidateID, observation.trackID,
                "unknown", invalid ?: "unqualified_observation")
            if (invalid != null || geometry == null || frame.captureHostSeconds == null) return@map result
            val now = frame.captureHostSeconds
            result = result.copy(roadAgeMs = (now - geometry.captureHostSeconds) * 1000)
            val track = observation.trackID
            if (!observation.qualified || track == null) {
                if (track != null) history.remove(track)
                return@map result
            }
            if (!listOf(observation.x, observation.y, observation.width, observation.height).all { it.isFinite() } ||
                observation.x < 0 || observation.y < 0 || observation.width <= 0 || observation.height <= 0 ||
                observation.x + observation.width > 1.001 || observation.y + observation.height > 1.001) {
                history.remove(track); return@map result.copy(reason = "invalid_sign_box")
            }
            val centerX = observation.x + observation.width / 2
            // Existing classifier town-face validation and all other live checks remain upstream.
            if (observation.classID == "city:end" && if (frame.drivesOnLeft) centerX > 0.5 else centerX < 0.5) {
                history.remove(track); return@map result.copy(status = "inside", reason = "opposite_side_town_exit")
            }
            // Sign-panel bottom is an image-space anchor, never a ground-plane position.
            val edges = interpolate(geometry.rows, observation.y + observation.height)
            if (edges == null) { history.remove(track); return@map result.copy(reason = "edge_at_sign_row_unavailable") }
            val span = edges.rightX - edges.leftX
            // Conservative image-space allowance; these margins are not a measured precision claim.
            val margin = max(0.035, span * 0.12)
            val lower = if (frame.drivesOnLeft) edges.leftX - span * 0.65 - margin else edges.rightX - span * 0.15 - margin
            val upper = if (frame.drivesOnLeft) edges.leftX + span * 0.15 + margin else edges.rightX + span * 0.65 + margin
            result = result.copy(bandLeft = lower, bandRight = upper)
            if (!(observation.x + observation.width < lower || observation.x > upper)) {
                history.remove(track); return@map result.copy(status = "inside", reason = "roadside_band_overlap")
            }
            val h = history[track] ?: History(now, now, 0, geometry.captureHostSeconds, 0, lower, upper, observation.classID)
            if (h.classID != observation.classID || now < h.last || now - h.last > 0.5) {
                history.remove(track); return@map result.copy(reason = "track_discontinuity")
            }
            if (max(abs(lower - h.lower), abs(upper - h.upper)) > max(0.045, span * 0.25)) {
                history.remove(track); return@map result.copy(reason = "unstable_road_edge")
            }
            if (h.timedOut) return@map result.copy(reason = "confirmation_deadline")
            if (h.count == 0 || now > h.last + 0.000001) {
                h.count++
                if (h.roadFrames == 0 || geometry.captureHostSeconds > h.lastRoad + 0.000001) h.roadFrames++
                h.last = now; h.lastRoad = geometry.captureHostSeconds; h.lower = lower; h.upper = upper
            }
            val duration = now - h.first
            if (!h.confirmed && duration > 0.400001) {
                h.timedOut = true; history[track] = h; return@map result.copy(reason = "confirmation_deadline")
            }
            h.confirmed = h.confirmed || (h.count >= 2 && h.roadFrames >= 2 && duration >= 0.2 - 0.000001)
            history[track] = h
            result.copy(status = if (h.confirmed) "outside" else "pending",
                reason = if (h.confirmed) "persistent_outside_roadside_band" else "pending_outside_evidence",
                observations = h.count, distinctRoadFrames = h.roadFrames)
        }
    }
    private fun invalidReason(frame: RoadsideSignFrame, geometry: RoadsideSignGeometry?): String? {
        if (!frame.roadContextReliable) return "unreliable_road_context"
        if (geometry == null || !geometry.reliable) return "road_geometry_unavailable"
        if (frame.captureSessionID == null || frame.captureSessionID != geometry.captureSessionID ||
            frame.imageWidth != geometry.imageWidth || frame.imageHeight != geometry.imageHeight ||
            frame.rotationDegrees != geometry.rotationDegrees) return "road_scope_mismatch"
        if (frame.calibrationRevision.isNullOrEmpty() || frame.calibrationRevision != geometry.calibrationRevision) return "road_calibration_mismatch"
        val now = frame.captureHostSeconds
        if (now == null || !now.isFinite() || !geometry.captureHostSeconds.isFinite() ||
            now - geometry.captureHostSeconds !in 0.0..0.35) return "road_geometry_stale_or_future"
        if (geometry.rows.size !in 2..256 || geometry.rows.any {
                !listOf(it.y, it.leftX, it.rightX).all { n -> n.isFinite() } || it.y !in 0.0..1.0 ||
                    it.leftX < 0 || it.rightX > 1 || it.rightX - it.leftX < 0.025
            }) return "invalid_road_outline"
        return null
    }
    private fun interpolate(rows: List<RoadsideSignRoadRow>, y: Double): RoadsideSignRoadRow? {
        for (index in 1 until rows.size) {
            val a = rows[index - 1]; val b = rows[index]
            if (y >= min(a.y, b.y) && y <= max(a.y, b.y) && abs(b.y - a.y) > 0.000001) {
                val t = (y-a.y)/(b.y-a.y)
                return RoadsideSignRoadRow(y, a.leftX+t*(b.leftX-a.leftX), a.rightX+t*(b.rightX-a.rightX))
            }
        }
        return null
    }
}
