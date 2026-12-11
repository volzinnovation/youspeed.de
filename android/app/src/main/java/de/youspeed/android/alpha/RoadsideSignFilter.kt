package de.youspeed.android.alpha

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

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
    val guidanceSource: String? = null, val trajectory: String? = null,
    val outwardDelta: Double? = null, val verticalDelta: Double? = null, val scaleGrowth: Double? = null,
) {
    val shouldWithhold: Boolean get() = status == "pending" || status == "outside"
    fun diagnosticFields(): Map<String, Any?> = mapOf("candidateID" to candidateID, "trackID" to trackID,
        "status" to status, "reason" to reason, "bandLeft" to bandLeft, "bandRight" to bandRight,
        "roadAgeMs" to roadAgeMs, "observations" to observations, "distinctRoadFrames" to distinctRoadFrames,
        "guidanceSource" to guidanceSource, "trajectory" to trajectory, "outwardDelta" to outwardDelta,
        "verticalDelta" to verticalDelta, "scaleGrowth" to scaleGrowth)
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
    private data class GuideSample(val t: Double, val x: Double, val y: Double, val scale: Double, val relativeX: Double)
    private data class GuideHistory(val classID: String, val side: Double, val anchor: Double,
        var samples: List<GuideSample> = emptyList(), var admitted: Boolean = false,
        var outsideSince: Double? = null, var outsideCount: Int = 0)
    private val guidedHistory = mutableMapOf<String, GuideHistory>()
    fun reset() { scopeID = null; history.clear(); guidedHistory.clear() }
    fun evaluate(frame: RoadsideSignFrame, geometry: RoadsideSignGeometry?,
        observations: List<RoadsideSignObservation>, guidance: RoadsideSignGuidance? = null): List<RoadsideSignDecision> {
        val key = "${frame.scopeID}|${frame.captureSessionID}|${frame.imageWidth}x${frame.imageHeight}:${frame.rotationDegrees}|${frame.calibrationRevision}|${frame.drivesOnLeft}"
        if (scopeID != key) { reset(); scopeID = key }
        val bounded = observations.take(32)
        val active = bounded.mapNotNull { it.trackID }.toSet()
        history.keys.retainAll(active)
        // A brief miss is not track destruction. Physical IDs and the bounded TTL
        // preserve short occlusions without borrowing another panel's admission.
        val now = frame.captureHostSeconds
        if (now != null && now.isFinite()) {
            guidedHistory.entries.removeAll { (_, h) ->
                h.samples.lastOrNull()?.let { now >= it.t && now-it.t <= 0.5 } != true
            }
        } else guidedHistory.clear()
        if (guidance != null) {
            history.clear()
            return evaluateGuided(frame,guidance,bounded)
        }
        guidedHistory.clear()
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
    /** Acquire near a shoulder, then retain only that same admitted physical panel through approach. */
    private fun evaluateGuided(frame: RoadsideSignFrame, g: RoadsideSignGuidance,
        observations: List<RoadsideSignObservation>): List<RoadsideSignDecision> {
        val now = frame.captureHostSeconds
        if (now == null || !now.isFinite() || frame.captureSessionID == null ||
            !listOf(g.leftAnchorX,g.rightAnchorX,g.horizonY,g.detectorTop,g.detectorBottom,g.detectorLeft,g.detectorRight).all { it.isFinite() } ||
            g.leftAnchorX < 0 || g.rightAnchorX > 1 || g.leftAnchorX >= g.rightAnchorX ||
            g.detectorTop < 0 || g.detectorBottom > 1 || g.detectorTop >= g.detectorBottom ||
            g.detectorLeft < 0 || g.detectorRight > 1 || g.detectorLeft >= g.detectorRight) {
            guidedHistory.clear()
            return observations.map { RoadsideSignDecision(it.candidateID,it.trackID,"unknown","image_guidance_unavailable") }
        }
        return observations.map { o ->
            var d=RoadsideSignDecision(o.candidateID,o.trackID,"unknown","unqualified_observation",guidanceSource=g.source)
            val track=o.trackID
            if (!o.qualified || track == null) {
                if (track != null) guidedHistory.remove(track)
                return@map d
            }
            if (!listOf(o.x,o.y,o.width,o.height).all { it.isFinite() } || o.x < 0 || o.y < 0 ||
                o.width <= 0 || o.height <= 0 || o.x+o.width > 1.001 || o.y+o.height > 1.001) {
                guidedHistory.remove(track); return@map d.copy(reason="invalid_sign_box")
            }
            val x=o.x+o.width/2; val y=o.y+o.height/2
            // The one live D4 window is explicitly right-only, including town exits.
            // Legacy country-aware filtering remains separate for non-guided callers.
            val side=1.0
            val anchor=g.rightAnchorX
            val outward=(if(o.classID=="city:end") 0.18 else 0.08)+min(0.08,o.width)
            val inward=0.06
            val lower=if(side>0) anchor-inward else anchor-outward
            val upper=if(side>0) anchor+outward else anchor+inward
            d=d.copy(bandLeft=lower,bandRight=upper)
            var h=guidedHistory[track] ?: GuideHistory(o.classID,side,anchor)
            if (h.classID!=o.classID || h.side!=side || h.samples.lastOrNull()?.let { now<it.t || now-it.t>0.5 }==true) {
                h=GuideHistory(o.classID,side,anchor)
            }
            val sample=GuideSample(now,x,y,sqrt(o.width*o.height),side*(x-anchor))
            val previous=h.samples.lastOrNull(); val first=h.samples.firstOrNull()
            if(first!=null) {
                val dx=side*(sample.x-first.x)
                val growth=sample.scale/first.scale
                d=d.copy(outwardDelta=dx,verticalDelta=y-first.y,scaleGrowth=growth,
                    trajectory=if(dx>=0.005 && growth>=1.02) "outward_growing" else if(dx < -0.02) "inward_or_turning" else "limited_motion")
            } else d=d.copy(trajectory="acquiring")
            val visibleInWindow=o.y+o.height>=g.detectorTop && o.y<=g.detectorBottom &&
                o.x+o.width>=g.detectorLeft && o.x<=g.detectorRight
            val acquisition=visibleInWindow && x>=lower && x<=upper
            val continuing=visibleInWindow && h.admitted && previous?.let { prior ->
                now-prior.t<=0.5 && side*(x-h.anchor)>=-inward && side*(x-prior.x)>=-0.06 &&
                    abs(y-prior.y)<=0.20 && sample.scale/prior.scale>=0.70
            }==true
            val fresh=previous?.let { now>it.t+0.000001 } ?: true
            if(fresh) h.samples=(h.samples+sample).takeLast(6)
            if(acquisition || continuing) {
                h.admitted=true; h.outsideSince=null; h.outsideCount=0
                d=d.copy(status="inside",reason=if(acquisition) "roadside_acquisition_band" else "retained_outward_approach")
            } else {
                h.admitted=false
                if(h.outsideSince==null) h.outsideSince=now
                if(fresh) h.outsideCount++
                val confirmed=h.outsideCount>=2 && now-requireNotNull(h.outsideSince)>=0.2-0.000001
                d=d.copy(status=if(confirmed) "outside" else "pending",
                    reason=if(confirmed) "persistent_outside_acquisition_band" else "pending_outside_acquisition_band")
            }
            if (track !in guidedHistory && guidedHistory.size >= 32) {
                guidedHistory.minByOrNull { it.value.samples.lastOrNull()?.t ?: Double.NEGATIVE_INFINITY }
                    ?.key?.let { guidedHistory.remove(it) }
            }
            guidedHistory[track]=h
            d.copy(observations=h.samples.size)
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

/** The same image-space snapshot selects the one detector input and evaluates its proposals. */
data class RoadsideSignGuidance(
    val leftAnchorX: Double, val rightAnchorX: Double, val horizonY: Double, val roadBottomY: Double,
    val source: String, val detectorTop: Double, val detectorBottom: Double,
    val detectorLeft: Double = 896.0/1920.0, val detectorRight: Double = 1.0,
) {
    data class DetectorBounds(val left: Double, val top: Double, val right: Double, val bottom: Double)
    companion object {
        /** Equivalent native FullHD square at the lower right; source dimensions never add an inference. */
        fun defaultWindow(width: Int,height: Int): DetectorBounds {
            val w=max(1,width).toDouble();val h=max(1,height).toDouble()
            val side=minOf(w,h,1024*max(w,h)/1920)
            return DetectorBounds(1-side/w,1-side/h,1.0,1.0)
        }
        fun resolve(frame: RoadsideSignFrame, calibration: VisualRoadCalibration?, geometry: RoadsideSignGeometry?): RoadsideSignGuidance? {
            if (frame.imageWidth <= 0 || frame.imageHeight <= 0 || frame.rotationDegrees !in listOf(0,90,180,270)) return null
            if (calibration != null) {
                if (!calibration.isValid || calibration.revision != frame.calibrationRevision ||
                    abs(calibration.imageWidth.toDouble()/calibration.imageHeight - frame.imageWidth.toDouble()/frame.imageHeight) >= 0.015) return null
            } else if (frame.calibrationRevision != null) return null
            var left = calibration?.leftTopX ?: 0.46
            var right = calibration?.rightTopX ?: 0.54
            var horizon = calibration?.horizonY ?: 0.42
            val bottom = calibration?.roadBottomY ?: VisualRoadCalibration.DEFAULT_ROAD_BOTTOM_Y
            var source = if (calibration == null) "default" else "calibration"
            val g = geometry; val now = frame.captureHostSeconds
            if (g != null && now != null && now.isFinite() && g.reliable && g.captureHostSeconds.isFinite() &&
                now-g.captureHostSeconds in 0.0..0.35 && g.captureSessionID == frame.captureSessionID &&
                g.imageWidth == frame.imageWidth && g.imageHeight == frame.imageHeight && g.rotationDegrees == frame.rotationDegrees &&
                g.calibrationRevision == (frame.calibrationRevision ?: "default") && g.rows.size in 6..256 &&
                g.rows.all { row -> listOf(row.y,row.leftX,row.rightX).all { it.isFinite() } && row.y in 0.0..1.0 &&
                    row.leftX >= 0 && row.rightX <= 1 && row.rightX > row.leftX }) {
                val usable = g.rows.filter { it.rightX-it.leftX in 0.025..0.70 }.sortedBy { it.y }
                if (usable.size >= 6) {
                    val top = usable.take(3)
                    if (top.last().y-top.first().y <= 0.075) {
                        left=top.map { it.leftX }.sorted()[1]
                        right=top.map { it.rightX }.sorted()[1]
                        horizon=max(horizon,top.first().y); source="lane"
                    }
                }
            }
            if (left >= right || horizon >= bottom) return null
            val fallback=defaultWindow(frame.imageWidth,frame.imageHeight)
            // Preserve the actual right image edge through sign exit. D4's tensor remains1024.
            val guided=source!="default"
            val cropLeft=if(guided) max(fallback.left,min(0.80,right-0.12)) else fallback.left
            // The first visible road row may be well below the true horizon.
            // Bound its downward influence so an incomplete mask cannot crop away elevated signs.
            val cropTop=if(guided) max(fallback.top,min(horizon,(calibration?.horizonY ?: 0.42)+0.10)-0.30) else fallback.top
            val cropBottom=if(guided) bottom else fallback.bottom
            val validCrop=cropLeft<1 && cropTop<cropBottom
            return RoadsideSignGuidance(left,right,horizon,bottom,source,
                if(validCrop) cropTop else fallback.top,if(validCrop) cropBottom else fallback.bottom,
                if(validCrop) cropLeft else fallback.left,1.0)
        }
    }
}
