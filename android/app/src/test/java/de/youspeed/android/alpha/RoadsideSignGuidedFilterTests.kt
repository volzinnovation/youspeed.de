package de.youspeed.android.alpha

import org.junit.Assert.*
import org.junit.Test

class RoadsideSignGuidedFilterTests {
    private fun frame(t: Double?,left: Boolean=false)=RoadsideSignFrame("scope","camera",t,1920,1080,0,null,left,false)
    private fun guidance()=requireNotNull(RoadsideSignGuidance.resolve(frame(0.0),null,null))
    private fun sign(x: Double=.55,code: String="maxspeed:70",y: Double=.30,width: Double=.06,height: Double=.08,
        qualified: Boolean=true,track: String?="track")=RoadsideSignObservation("candidate",track,code,x,y,width,height,qualified)
    private fun decision(filter: RoadsideSignFilter,t: Double?,s: RoadsideSignObservation,left: Boolean=false)=
        filter.evaluate(frame(t,left),null,listOf(s),guidance()).single()

    @Test fun staticCorrectRoadsideSignNeedsNoExtraWaitOrMapOrLane() {
        val d=decision(RoadsideSignFilter(),0.0,sign())
        assertEquals("inside",d.status);assertFalse(d.shouldWithhold)
        assertEquals("default",d.guidanceSource);assertEquals("acquiring",d.trajectory)
    }
    @Test fun rightOnlyWindowKeepsRightTownExitAndHoldsLeftTownOrOrdinarySigns() {
        assertEquals("inside",decision(RoadsideSignFilter(),0.0,sign(.60,"city:end")).status)
        assertTrue(decision(RoadsideSignFilter(),0.0,sign(.30,"city:end")).shouldWithhold)
        val filter=RoadsideSignFilter()
        assertEquals("pending",decision(filter,0.0,sign(.30,"maxspeed:30")).status)
        assertEquals("outside",decision(filter,.23,sign(.30,"maxspeed:30")).status)
    }
    @Test fun farRightZoneGrowingAndMovingOutwardCannotAcquireOwnership() {
        val filter=RoadsideSignFilter()
        val a=decision(filter,0.0,sign(.80,"zone:30",.30))
        val b=decision(filter,.23,sign(.84,"zone:30",.26,.08,.10))
        assertTrue(a.shouldWithhold);assertEquals("outside",b.status)
        assertEquals("outward_growing",b.trajectory)
    }
    @Test fun incompatiblePanelDoesNotBecomeEligibleAfterTheOldFourHundredMsDeadline() {
        val filter=RoadsideSignFilter()
        repeat(15) { i ->
            val d=decision(filter,i*.23,sign(.88,"zone:30"))
            assertTrue(d.shouldWithhold)
            assertEquals(if(i==0) "pending" else "outside",d.status)
            assertTrue(d.observations<=6)
        }
    }
    @Test fun acquiredPanelCanMoveOutwardAndPitchButClassChangeCannotInheritIt() {
        val filter=RoadsideSignFilter()
        assertFalse(decision(filter,0.0,sign()).shouldWithhold)
        val moved=decision(filter,.23,sign(.78,y=.34,width=.08,height=.10))
        assertEquals("retained_outward_approach",moved.reason);assertEquals("inside",moved.status)
        assertTrue(decision(filter,.46,sign(.80,"zone:30",.30,.08,.10)).shouldWithhold)
        assertEquals("pending",decision(filter,1.1,sign(.80)).status)
    }
    @Test fun explicitRightOnlyLiveModeDoesNotMirrorItsWindowForCountry() {
        assertTrue(decision(RoadsideSignFilter(),0.0,sign(.39),left=true).shouldWithhold)
        assertEquals("inside",decision(RoadsideSignFilter(),0.0,sign(.55),left=true).status)
        assertEquals("inside",decision(RoadsideSignFilter(),0.0,sign(.65,"city:end"),left=true).status)
    }
    @Test fun MissingClockUnqualifiedAndAmbiguousTracksPreserveBaseline() {
        assertEquals("unknown",decision(RoadsideSignFilter(),null,sign(.88)).status)
        assertFalse(decision(RoadsideSignFilter(),0.0,sign(.88,qualified=false)).shouldWithhold)
        assertFalse(decision(RoadsideSignFilter(),0.0,sign(.88,track=null)).shouldWithhold)
        val filter=RoadsideSignFilter()
        repeat(3) { assertEquals(1,decision(filter,0.0,sign(.88)).observations) }
        assertEquals("outside",decision(filter,.23,sign(.88)).status)
    }
    @Test fun retainedPanelMustNotReverseOrShrinkAbruptlyToPreserveOwnership() {
        val filter=RoadsideSignFilter()
        decision(filter,0.0,sign())
        decision(filter,.23,sign(.80))
        assertTrue(decision(filter,.46,sign(.70)).shouldWithhold)
        val small=RoadsideSignFilter()
        decision(small,0.0,sign())
        assertTrue(decision(small,.23,sign(.80,width=.02,height=.02)).shouldWithhold)
    }

    @Test fun oneMissDoesNotLoseAcquiredSignOrInventAnotherObservation() {
        val filter=RoadsideSignFilter()
        assertFalse(decision(filter,0.0,sign(.56)).shouldWithhold)
        assertTrue(filter.evaluate(frame(.2),null,emptyList(),guidance()).isEmpty())
        val d=decision(filter,.4,sign(.76))
        assertFalse(d.shouldWithhold);assertEquals(2,d.observations)
    }
    @Test fun refiningAnchorDoesNotInventReverseMotionOrLoseAcquiredPositive() {
        val filter=RoadsideSignFilter()
        assertFalse(decision(filter,0.0,sign(.56)).shouldWithhold)
        val refined=RoadsideSignGuidance(.6,.8,.7,.92,"lane",.12,.92)
        val d=filter.evaluate(frame(.25),null,listOf(sign(.65)),refined).single()
        assertFalse(d.shouldWithhold);assertEquals("retained_outward_approach",d.reason)
        assertEquals(.09,requireNotNull(d.outwardDelta),.000001)
    }
    @Test fun retainedHistoryIsBoundedAndExpiredOrDifferentTrackCannotBorrowAdmission() {
        val filter=RoadsideSignFilter()
        repeat(33) { i -> assertFalse(decision(filter,i*.001,sign(track="track-$i")).shouldWithhold) }
        assertFalse(decision(filter,.1,sign(.8,track="track-32")).shouldWithhold)
        assertTrue(decision(filter,.1,sign(.8,track="track-0")).shouldWithhold)
        assertTrue(decision(filter,.1,sign(.8,track="new-track")).shouldWithhold)
        assertTrue(filter.evaluate(frame(.7),null,emptyList(),guidance()).isEmpty())
        assertTrue(decision(filter,.8,sign(.8,track="track-32")).shouldWithhold)
    }
}
