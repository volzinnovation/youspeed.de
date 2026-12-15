package de.youspeed.android.alpha

import java.time.Duration
import java.time.Instant
import kotlin.math.acos
import kotlin.math.sqrt

internal object DrivingControlPosturePolicy {
    /** Core Motion convention: a downward gravity vector in units of g; face-up is zero degrees. */
    fun screenAngleDegrees(x: Double, y: Double, z: Double): Double? {
        if (!x.isFinite() || !y.isFinite() || !z.isFinite()) return null
        val length = sqrt(x * x + y * y + z * z)
        if (length !in 0.5..1.5) return null
        return Math.toDegrees(acos((-z / length).coerceIn(-1.0, 1.0)))
    }

    fun isFlat(screenAngleDegrees: Double?): Boolean =
        screenAngleDegrees != null && screenAngleDegrees.isFinite() &&
            screenAngleDegrees >= 0.0 && screenAngleDegrees <= 10.0 + 1e-9

    fun isDrivingSpeed(speedKmh: Double): Boolean = speedKmh.isFinite() && speedKmh >= 4.0

    fun hasSignal(observedAt: Instant?, accuracy: Double?, now: Instant): Boolean =
        accuracy != null && accuracy.isFinite() && accuracy >= 0.0 && accuracy < 60.0 && isFresh(observedAt, now)

    fun isFresh(observedAt: Instant?, now: Instant): Boolean =
        observedAt != null && Duration.between(observedAt, now).let { !it.isNegative && it <= Duration.ofSeconds(3) }
}

/**
 * GPS and fused callbacks can alternate good moving fixes with weak or speedless ones.
 * Only location samples can confirm slowing down. Posture and timer ticks just read the result.
 */
internal class DrivingControlVisibility {
    private var lastMovingAt: Instant? = null
    private var slowSince: Instant? = null

    fun observe(
        rawSpeedMetersPerSecond: Double?,
        displayedSpeedKmh: Double,
        accuracy: Double?,
        observedAt: Instant,
        now: Instant,
    ) {
        if (!DrivingControlPosturePolicy.hasSignal(observedAt, accuracy, now)) {
            slowSince = null
            return
        }
        val rawKmh = rawSpeedMetersPerSecond?.takeIf { it.isFinite() && it >= 0.0 }?.times(3.6)
        // Below 7 km/h the display uses displacement, which can still be zero
        // while the first few fixes already report movement.
        if (DrivingControlPosturePolicy.isDrivingSpeed(displayedSpeedKmh) ||
            (rawKmh != null && DrivingControlPosturePolicy.isDrivingSpeed(rawKmh))) {
            lastMovingAt = observedAt
            slowSince = null
        } else if (rawKmh == null || !displayedSpeedKmh.isFinite() || displayedSpeedKmh < 0.0) {
            slowSince = null
        } else if (lastMovingAt != null) {
            // Count separate readings, not a GPS/fused pair from the same instant.
            val first = slowSince
            if (first == null) {
                slowSince = observedAt
            } else if (Duration.between(first, observedAt).toMillis() >= 500) {
                reset()
            }
        }
    }

    fun controlsAllowed(phoneIsFlat: Boolean, now: Instant): Boolean =
        phoneIsFlat || !DrivingControlPosturePolicy.isFresh(lastMovingAt, now)

    fun reset() {
        lastMovingAt = null
        slowSince = null
    }
}
