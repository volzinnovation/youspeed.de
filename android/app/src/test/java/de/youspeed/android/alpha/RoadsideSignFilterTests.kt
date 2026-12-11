package de.youspeed.android.alpha

import org.junit.Assert.*
import org.junit.Test

class RoadsideSignFilterTests {
    private fun frame(t: Double, left: Boolean = false, revision: String? = "cal-1", scope: String = "drive-way", reliable: Boolean = true) =
        RoadsideSignFrame(scope,"camera",t,1920,1080,0,revision,left,reliable)
    private fun road(t: Double, left: Double = .4, right: Double = .6, session: String = "camera") =
        RoadsideSignGeometry(session,t,1920,1080,0,"cal-1",listOf(RoadsideSignRoadRow(.5,left,right),RoadsideSignRoadRow(.9,left,right)),true)
    private fun sign(x: Double = .9, code: String = "maxspeed:30", y: Double = .55, track: String? = "physical-1") =
        RoadsideSignObservation("candidate",track,code,x,y,.03,.05,true)
    @Test fun onlyQualifiedSolelyRoadsidePendingCanRequestExistingBurst() {
        val pending=RoadsideSignDecision("sign","track","pending","pending_outside_evidence")
        assertTrue(RoadsideSignFilter.requestsCandidateBurst(listOf(pending),setOf("sign"),emptySet()))
        assertFalse(RoadsideSignFilter.requestsCandidateBurst(listOf(pending),emptySet(),emptySet()))
        assertFalse(RoadsideSignFilter.requestsCandidateBurst(listOf(pending),setOf("sign"),setOf("sign")))
        listOf("outside","unknown","inside").forEach {
            assertFalse(RoadsideSignFilter.requestsCandidateBurst(listOf(pending.copy(status=it)),setOf("sign"),emptySet()))
        }
    }
    @Test fun outsideIsHeldFromFirstFrameThenConfirmedWithoutLeakingAnOffer() {
        val filter = RoadsideSignFilter()
        listOf(0.0,.15,.3).forEachIndexed { index,t ->
            val d=filter.evaluate(frame(t),road(t),listOf(sign())).single()
            assertTrue(d.shouldWithhold);assertEquals(if(index==2) "outside" else "pending",d.status)
        }
        assertEquals("outside",filter.evaluate(frame(.5),road(.5),listOf(sign())).single().status)
    }
    @Test fun observedFourHzCadenceConfirmsWithTwoIndependentRoadFrames() {
        val filter=RoadsideSignFilter()
        assertEquals("pending",filter.evaluate(frame(0.0),road(0.0),listOf(sign())).single().status)
        val d=filter.evaluate(frame(.23),road(.2),listOf(sign())).single()
        assertEquals("outside",d.status);assertEquals(2,d.observations);assertTrue(d.shouldWithhold)
    }
    @Test fun insideOverlapAndOppositeTownExitAreImmediate() {
        listOf(false,true).forEach { left ->
            val filter=RoadsideSignFilter()
            val inside=filter.evaluate(frame(0.0,left),road(0.0),listOf(sign(if(left) .3 else .65))).single()
            assertEquals("inside",inside.status);assertFalse(inside.shouldWithhold)
            val town=filter.evaluate(frame(.1,left),road(.1),listOf(sign(if(left) .85 else .1,"city:end"))).single()
            assertEquals("opposite_side_town_exit",town.reason);assertFalse(town.shouldWithhold)
        }
        val filter=RoadsideSignFilter()
        assertFalse(filter.evaluate(frame(0.0),road(0.0),listOf(sign(.75))).single().shouldWithhold)
        assertTrue(filter.evaluate(frame(.1),road(.1),listOf(sign(.1,"city:start"))).single().shouldWithhold)
    }
    @Test fun missingStaleFutureCalibrationScopeAndWeakMapPreserveBaseline() {
        listOf(frame(1.0) to null,frame(1.0) to road(.5),frame(1.0) to road(1.1),
            frame(1.0,revision=null) to road(1.0),frame(1.0,revision="changed") to road(1.0),
            frame(1.0) to road(1.0,session="other-camera"),frame(1.0,reliable=false) to road(1.0)).forEach { (f,g) ->
            val d=RoadsideSignFilter().evaluate(f,g,listOf(sign())).single()
            assertEquals("unknown",d.status);assertFalse(d.shouldWithhold)
        }
    }
    @Test fun doesNotExtrapolatePanelToGroundOrTrustAmbiguousTracks() {
        val filter=RoadsideSignFilter()
        assertEquals("edge_at_sign_row_unavailable",filter.evaluate(frame(0.0),road(0.0),listOf(sign(y=.2))).single().reason)
        assertFalse(filter.evaluate(frame(0.0),road(0.0),listOf(sign(track=null))).single().shouldWithhold)
    }
    @Test fun repeatedFrameAndSingleRoadSnapshotCannotConfirm() {
        val filter=RoadsideSignFilter()
        repeat(4) { assertEquals(1,filter.evaluate(frame(0.0),road(0.0),listOf(sign())).single().observations) }
        listOf(.15,.3).forEach { assertEquals("pending",filter.evaluate(frame(it),road(0.0),listOf(sign())).single().status) }
        val timeout=filter.evaluate(frame(.41),road(.2),listOf(sign())).single()
        assertEquals("confirmation_deadline",timeout.reason);assertFalse(timeout.shouldWithhold)
        assertFalse(filter.evaluate(frame(.5),road(.5),listOf(sign())).single().shouldWithhold)
    }
    @Test fun matchingNewCalibrationAndCameraCannotReuseOldTrackHistory() {
        val filter=RoadsideSignFilter()
        listOf(0.0,.23).forEach { filter.evaluate(frame(it),road(it),listOf(sign())) }
        val nextFrame=frame(.3).copy(captureSessionID="new-camera",calibrationRevision="new-cal")
        val nextRoad=road(.3).copy(captureSessionID="new-camera",calibrationRevision="new-cal")
        val d=filter.evaluate(nextFrame,nextRoad,listOf(sign())).single()
        assertEquals("pending",d.status);assertEquals(1,d.observations)
    }
    @Test fun jumpUnknownAndReentryResetPendingEvidence() {
        val filter=RoadsideSignFilter()
        filter.evaluate(frame(0.0),road(0.0),listOf(sign()))
        val jump=filter.evaluate(frame(.1),road(.1,.1,.3),listOf(sign())).single()
        assertEquals("unstable_road_edge",jump.reason);assertFalse(jump.shouldWithhold)
        filter.evaluate(frame(.2),road(.2),listOf(sign(.65)))
        assertEquals(1,filter.evaluate(frame(.3),road(.3),listOf(sign())).single().observations)
        assertEquals(1,filter.evaluate(frame(.4,scope="new-way"),road(.4),listOf(sign())).single().observations)
    }
}
