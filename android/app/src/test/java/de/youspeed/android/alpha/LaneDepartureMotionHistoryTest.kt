package de.youspeed.android.alpha

import org.junit.Assert.*
import org.junit.Test

class LaneDepartureMotionHistoryTest {
    private fun history(): LaneDepartureMotionHistory {
        val history = LaneDepartureMotionHistory()
        history.recordFix(10.0, 11.0, 359.0, 3.0)
        history.recordFix(11.0, 12.0, 1.0, 4.0)
        gyro(history, 10.7)
        return history
    }
    private fun gyro(history: LaneDepartureMotionHistory, start: Double) {
        for (index in 0..3) history.recordRotation(start + index * 0.1, 1.0)
    }

    @Test fun causalStableMotionAndCourseWrap() {
        val history = history()
        val motion = requireNotNull(history.motion(11.0))
        assertTrue(motion.cameraStable); assertEquals(12.0, motion.speedMetersPerSecond, 0.0)
        assertEquals(2.0, motion.turnRateDegreesPerSecond, 1e-9)
        assertEquals(4.0, motion.headingAccuracyDegrees, 0.0); assertEquals(10.0, motion.timeSeconds, 0.0)
        history.recordFix(12.0, 40.0, 180.0, 2.0)
        history.recordRotation(11.1, 100.0)
        val causal = requireNotNull(history.motion(11.0))
        assertTrue(causal.cameraStable); assertEquals(12.0, causal.speedMetersPerSecond, 0.0)
        assertNull(history.motion(9.9))
    }

    @Test fun freshnessAndInvalidFixesAbstain() {
        val history = history()
        assertNull(history.motion(11.4))
        gyro(history, 11.9)
        assertNull(history.motion(12.2))
        for ((speed, course, accuracy) in listOf(Triple(Double.NaN, 2.0, 4.0), Triple(12.0, -1.0, 4.0),
            Triple(12.0, 360.0, 4.0), Triple(12.0, 2.0, -1.0), Triple(12.0, 2.0, 16.0))) {
            val invalid = history()
            invalid.recordFix(11.0, speed, course, accuracy)
            assertNull(invalid.motion(11.0))
        }
    }

    @Test fun twoDistinctFixesWithBoundedIntervalRequired() {
        for (interval in listOf(0.0, 0.1, 2.1)) {
            val history = LaneDepartureMotionHistory()
            history.recordFix(10.0, 12.0, 20.0, 4.0)
            history.recordFix(10 + interval, 12.0, 21.0, 4.0)
            gyro(history, 10 + interval - 0.3)
            assertNull(history.motion(10 + interval))
        }
    }

    @Test fun highRotationAndWarmupDoNotClaimStability() {
        val history = history()
        history.recordRotation(11.1, 40.0)
        assertFalse(requireNotNull(history.motion(11.1)).cameraStable)
        for (time in listOf(11.2, 11.3, 11.4)) {
            history.recordRotation(time, 1.0)
            assertFalse(requireNotNull(history.motion(time)).cameraStable)
        }
        history.recordRotation(11.5, 1.0)
        assertTrue(requireNotNull(history.motion(11.5)).cameraStable)
    }

    @Test fun gyroGapAndInvalidReadingBreakStability() {
        val history = history()
        history.recordRotation(11.3, 1.0)
        assertFalse(requireNotNull(history.motion(11.3)).cameraStable)
        for (time in listOf(11.4, 11.5, 11.6)) history.recordRotation(time, 1.0)
        assertTrue(requireNotNull(history.motion(11.6)).cameraStable)
        history.recordRotation(11.7, Double.NaN)
        assertNull(history.motion(11.7))
    }

    @Test fun oldestEvidenceTimestampCanCauseConservativeSuppression() {
        val history = history()
        gyro(history, 11.3)
        val motion = requireNotNull(history.motion(11.6))
        val context = LaneDepartureContext("test", 1920, 1080, "landscape", "v1")
        val sample = LaneDepartureSample(context, 11.6, 11.6, null, null, null, motion)
        assertEquals("stale_motion", LaneDepartureEvaluator().evaluate(sample).reason)
    }

    @Test fun resetClockRegressionAndHistoryRetention() {
        val history = history()
        history.reset(); assertNull(history.motion(11.0))
        history.recordFix(10.0, 12.0, 20.0, 4.0)
        history.recordFix(9.0, 12.0, 20.0, 4.0)
        gyro(history, 8.7)
        assertNull(history.motion(9.0))
        val bounded = history()
        for (index in 1..500) {
            bounded.recordFix(11 + index * 0.1, 12.0, 1.0, 4.0)
            bounded.recordRotation(11 + index * 0.1, 1.0)
        }
        assertNull(bounded.motion(11.0))
    }
}
