package de.youspeed.android.alpha

import kotlin.math.*
import org.junit.Assert.*
import org.junit.Test
import java.time.Instant

class DrivingControlPosturePolicyTests {
    private val start = Instant.parse("2026-12-15T08:00:00Z")
    private val visibility = DrivingControlVisibility()

    private fun fix(ms: Long, speed: Double?, displayed: Double = speed ?: 0.0, accuracy: Double? = 5.0) {
        val at = start.plusMillis(ms)
        visibility.observe(speed?.div(3.6), displayed, accuracy, at, at)
    }

    private fun allowed(ms: Long, angle: Double? = 90.0) =
        visibility.controlsAllowed(DrivingControlPosturePolicy.isFlat(angle), start.plusMillis(ms))

    @Test fun weakAndSpeedlessFixesNeitherUnlockNorExtendRecentMotion() {
        assertTrue(allowed(0))
        fix(0, 36.0)
        fix(500, 36.0, accuracy = 60.0)
        fix(1_000, 0.0, accuracy = null)
        fix(2_000, null)
        assertFalse(allowed(2_000))
        assertFalse(allowed(3_000))
        assertTrue(allowed(3_001))
        fix(4_000, 36.0)
        assertFalse(allowed(4_000))
    }

    @Test fun onlySeparateLowSpeedFixesCanConfirmSlowingWhileMotionIsFresh() {
        fix(0, 40.0)
        fix(1_000, 0.0)
        fix(1_499, 0.0)
        repeat(5) { assertFalse(allowed(1_500 + 100L * it)) }
        fix(2_000, 4.0, displayed = 0.0)
        fix(3_000, 3.9)
        assertFalse(allowed(3_000))
        fix(3_500, 3.9)
        assertTrue(allowed(3_500))
        fix(5_000, null, displayed = 4.0)
        assertFalse(allowed(5_000))
    }

    @Test fun flatOverrideIsImmediateAndResetClearsThePreviousDrive() {
        fix(0, 60.0)
        assertTrue(allowed(0, angle = 0.0))
        assertFalse(allowed(0))
        visibility.reset()
        assertTrue(allowed(0))
        fix(1_000, 0.0)
        assertTrue(allowed(1_000))
    }

    @Test fun slowSpeedAndMissingSignalAllowEveryPosture() {
        val angles = listOf(null, 0.0, 10.0, 11.0, 90.0, 180.0)
        for ((index, speed) in listOf(0.0, 0.5, 3.999).withIndex()) {
            fix(index.toLong(), speed)
            for (angle in angles) assertTrue(allowed(index.toLong(), angle))
        }
        fix(100, 70.0, accuracy = null)
        for (angle in angles) assertTrue(allowed(100, angle))
        fix(200, 4.0)
        assertFalse(allowed(200))
        assertFalse(DrivingPhotoCapturePolicy.replacesSettings(3.999, true))
        assertFalse(DrivingPhotoCapturePolicy.replacesSettings(70.0, false))
        assertTrue(DrivingPhotoCapturePolicy.replacesSettings(4.0, true))
        val now = Instant.parse("2026-10-19T08:00:00Z")
        assertFalse(DrivingControlPosturePolicy.hasSignal(null, null, now))
        assertFalse(DrivingControlPosturePolicy.hasSignal(now.minusMillis(3_001), 5.0, now))
        assertFalse(DrivingControlPosturePolicy.hasSignal(now, 60.0, now))
        assertTrue(DrivingControlPosturePolicy.hasSignal(now.minusSeconds(3), 5.0, now))
    }
    @Test fun onlyFaceUpWithinTenDegreesCanShowControlsInEveryRotation() {
        fix(0, 20.0)
        for (angle in listOf(0.0, 5.0, 10.0, 10.001, 30.0, 79.0, 90.0, 101.0, 180.0)) {
            for (landscape in listOf(false, true)) {
                val radians = Math.toRadians(angle)
                val measured = DrivingControlPosturePolicy.screenAngleDegrees(
                    if (landscape) sin(radians) else 0.0,
                    if (landscape) 0.0 else sin(radians), -cos(radians))!!
                assertEquals(angle, measured, 1e-9)
                assertEquals(angle <= 10.0, allowed(0, measured))
            }
        }
    }

    @Test fun flatDeskKeepsControlsAndSettingsAtEveryReportedSpeed() {
        for ((index, speed) in listOf(21.0, 70.0, 180.0, Double.NaN, Double.POSITIVE_INFINITY).withIndex()) {
            fix(index.toLong(), speed)
            for (angle in listOf(0.0, 5.0, 10.0)) assertTrue(allowed(index.toLong(), angle))
            assertFalse(DrivingPhotoCapturePolicy.replacesSettings(speed, true, phoneIsFlat = true))
        }
    }

    @Test fun missingOrInvalidPostureCannotUnlockControls() {
        fix(0, 20.0)
        for (angle in listOf(null, Double.NaN, Double.POSITIVE_INFINITY, -1.0, 181.0)) {
            assertFalse(allowed(0, angle))
        }
        assertNull(DrivingControlPosturePolicy.screenAngleDegrees(0.0, 0.0, 0.0))
        assertNull(DrivingControlPosturePolicy.screenAngleDegrees(Double.NaN, 0.0, -1.0))
    }
}
