package de.youspeed.android.alpha

import org.junit.Assert.*
import org.junit.Test

class TrafficSignROICensorTests {
    private val roi=NormalizedTrafficSignBoundingBox(0.0,.12,1.0,.80)
    private fun sample(y: Double,time: Double,h: Double=.08)=TrafficSignCropObservation(NormalizedTrafficSignBoundingBox(.7,y,.08,h),time)
    @Test fun fullFrameLossAndCentralCropLossRemainOrdinaryEvidence() {
        assertFalse(TrafficSignROICensor.lossIsCensored(emptyList(),100.0,NormalizedTrafficSignBoundingBox(0.0,0.0,1.0,1.0)))
        assertFalse(TrafficSignROICensor.lossIsCensored(listOf(sample(.45,0.0)),200.0,roi))
    }
    @Test fun TouchingTopBottomOutsideAndMissingMetadataAreCensored() {
        for (samples in listOf(emptyList(),listOf(sample(.14,0.0)),listOf(sample(.82,0.0)),listOf(sample(.05,0.0)))) {
            assertTrue(TrafficSignROICensor.lossIsCensored(samples,200.0,roi))
        }
    }
    @Test fun movingTowardCropEdgeIsCensoredButInwardMotionIsNot() {
        assertTrue(TrafficSignROICensor.lossIsCensored(listOf(sample(.55,0.0),sample(.70,200.0)),400.0,roi))
        assertFalse(TrafficSignROICensor.lossIsCensored(listOf(sample(.70,0.0),sample(.55,200.0)),400.0,roi))
    }
    @Test fun FutureUnknownAndStaleExposureCannotBecomeNegativeEvidence() {
        assertTrue(TrafficSignROICensor.lossIsCensored(listOf(sample(.45,100.0)),0.0,roi))
        assertTrue(TrafficSignROICensor.lossIsCensored(listOf(sample(.45,0.0)),501.0,roi))
        assertTrue(TrafficSignROICensor.lossIsCensored(listOf(sample(.45,0.0)),Double.NaN,roi))
    }

    @Test fun horizontalEdgesAndMovingWindowCensorLossButRealSourceEdgesDoNot() {
        val right=NormalizedTrafficSignBoundingBox(.45,.05,.55,.95)
        fun at(x: Double,time: Double)=TrafficSignCropObservation(NormalizedTrafficSignBoundingBox(x,.4,.08,.08),time)
        assertTrue(TrafficSignROICensor.lossIsCensored(listOf(at(.47,0.0)),200.0,right))
        assertFalse(TrafficSignROICensor.lossIsCensored(listOf(at(.9,0.0)),200.0,right))
        assertTrue(TrafficSignROICensor.lossIsCensored(listOf(at(.65,0.0),at(.55,200.0)),400.0,right))
        assertFalse(TrafficSignROICensor.lossIsCensored(listOf(at(.55,0.0),at(.65,200.0)),400.0,right))
        val moved=NormalizedTrafficSignBoundingBox(.65,.05,.35,.95)
        assertTrue(TrafficSignROICensor.lossIsCensored(listOf(at(.6,0.0)),200.0,moved))
        val internalRight=NormalizedTrafficSignBoundingBox(.45,.05,.4,.95)
        assertTrue(TrafficSignROICensor.lossIsCensored(listOf(at(.75,0.0)),200.0,internalRight))
    }
    @Test fun invalidRoiCannotReachThePassageCensor() {
        // Android's normalized box validates earlier than the Swift CGRect input.
        assertThrows(IllegalArgumentException::class.java) { NormalizedTrafficSignBoundingBox(Double.NaN,0.0,1.0,1.0) }
        assertThrows(IllegalArgumentException::class.java) { NormalizedTrafficSignBoundingBox(.5,0.0,.6,1.0) }
    }
}
