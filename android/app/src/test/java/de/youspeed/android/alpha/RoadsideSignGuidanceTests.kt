package de.youspeed.android.alpha

import org.junit.Assert.*
import org.junit.Test

class RoadsideSignGuidanceTests {
    private fun frame(revision: String?=null,t: Double=1.0)=RoadsideSignFrame("scope","camera",t,1920,1080,0,revision,false,false)
    private fun profile()=VisualRoadCalibration.defaults(1920,1080,"rear:rotation:0").copy(revision="saved",horizonY=.5,roadBottomY=.88)
    private fun road(revision: String="default",time: Double=1.0)=RoadsideSignGeometry("camera",time,1920,1080,0,revision,
        listOf(RoadsideSignRoadRow(.45,.5,.505))+List(6) { RoadsideSignRoadRow(.48+it*.02,.40+it*.002,.60+it*.002) },true)
    @Test fun defaultsAndCalibrationDoNotRequireGpsOrIntel() {
        val d=requireNotNull(RoadsideSignGuidance.resolve(frame(),null,null))
        assertEquals("default",d.source);assertEquals(.46,d.leftAnchorX,0.0);assertEquals(.54,d.rightAnchorX,0.0)
        assertEquals(56.0/1080,d.detectorTop,1e-12);assertEquals(1.0,d.detectorBottom,0.0)
        assertEquals(896.0/1920,d.detectorLeft,1e-12);assertEquals(1.0,d.detectorRight,0.0)
        val c=requireNotNull(RoadsideSignGuidance.resolve(frame("saved"),profile(),null))
        assertEquals("calibration",c.source);assertEquals(.2,c.detectorTop,1e-12);assertEquals(.88,c.detectorBottom,0.0)
    }
    @Test fun providedInvalidOrIncompatibleCalibrationAbstainsInsteadOfDefaulting() {
        assertNull(RoadsideSignGuidance.resolve(frame("saved"),null,null))
        assertNull(RoadsideSignGuidance.resolve(frame("saved"),profile().copy(revision="other"),null))
        assertNull(RoadsideSignGuidance.resolve(frame("saved"),profile().copy(imageHeight=1920),null))
        assertNull(RoadsideSignGuidance.resolve(frame("saved"),profile().copy(horizonY=Double.NaN),null))
    }
    @Test fun causalLaneMedianUsesUsableRowsDespiteNarrowHorizonTip() {
        val d=requireNotNull(RoadsideSignGuidance.resolve(frame(),null,road()))
        assertEquals("lane",d.source);assertEquals(.402,d.leftAnchorX,1e-12);assertEquals(.602,d.rightAnchorX,1e-12)
        assertEquals(.48,d.horizonY,1e-12);assertEquals(.18,d.detectorTop,1e-12)
        assertEquals(.482,d.detectorLeft,1e-12);assertEquals(1.0,d.detectorRight,0.0)
    }
    @Test fun staleFutureMismatchedAndFragmentedLaneFallBackToSameCalibration() {
        val f=frame("saved");val c=profile()
        for (g in listOf(road("saved",.5),road("saved",1.1),road("other"),road("saved").copy(captureSessionID="other"),
            road("saved").copy(rows=List(6){RoadsideSignRoadRow(.3+it*.1,.4,.6)}))) {
            assertEquals("calibration",RoadsideSignGuidance.resolve(f,c,g)?.source)
        }
    }

    @Test fun defaultWindowIsEquivalentNativeLowerRightAtFullHdAndFourK() {
        for(scale in listOf(1,2)) {
            val window=RoadsideSignGuidance.defaultWindow(1920*scale,1080*scale)
            assertEquals(896.0,window.left*1920,1e-9);assertEquals(56.0,window.top*1080,1e-9)
            assertEquals(1.0,window.right,0.0);assertEquals(1.0,window.bottom,0.0)
        }
    }
    @Test fun laneTrimsTheOneRightWindowAndStaleOrFutureLaneRestoresExactDefault() {
        val rows=List(8) { RoadsideSignRoadRow(.50+it*.02,.40,.72) }
        val geometry=road().copy(rows=rows,captureHostSeconds=.8)
        val g=requireNotNull(RoadsideSignGuidance.resolve(frame(),null,geometry))
        assertEquals("lane",g.source);assertEquals(.60,g.detectorLeft,1e-12);assertEquals(1.0,g.detectorRight,0.0)
        assertEquals(.20,g.detectorTop,1e-12);assertEquals(.92,g.detectorBottom,0.0)
        for(time in listOf(.6,1.1)) {
            val fallback=requireNotNull(RoadsideSignGuidance.resolve(frame(),null,geometry.copy(captureHostSeconds=time)))
            assertEquals("default",fallback.source);assertEquals(896.0/1920,fallback.detectorLeft,1e-12)
            assertEquals(56.0/1080,fallback.detectorTop,1e-12);assertEquals(1.0,fallback.detectorBottom,0.0)
        }
    }

    @Test fun lateVisibleRoadRowsCannotMoveCropBelowTheBoundedHorizonPadding() {
        val rows=List(8) { RoadsideSignRoadRow(.73+it*.02,.40,.72) }
        val inferred=requireNotNull(RoadsideSignGuidance.resolve(frame(),null,road().copy(rows=rows)))
        assertEquals("lane",inferred.source)
        assertEquals(.73,inferred.horizonY,1e-12);assertEquals(.72,inferred.rightAnchorX,1e-12)
        assertEquals(.22,inferred.detectorTop,1e-12);assertEquals(.60,inferred.detectorLeft,1e-12)
        val saved=requireNotNull(RoadsideSignGuidance.resolve(frame("saved"),profile(),road("saved").copy(rows=rows)))
        assertEquals(.30,saved.detectorTop,1e-12)
        assertEquals(.72,saved.rightAnchorX,1e-12)
    }
}
