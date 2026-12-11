package de.youspeed.android.alpha

import kotlin.math.max
import kotlin.math.min

/** Bounded, serial-use history on the camera's monotonic clock. */
internal class LaneDepartureMotionHistory {
    private data class Fix(val time: Double, val speed: Double, val course: Double, val accuracy: Double)
    private data class Rotation(val time: Double, val rate: Double)
    private val fixes = mutableListOf<Fix>()
    private val rotations = mutableListOf<Rotation>()

    fun reset() { fixes.clear(); rotations.clear() }

    fun recordFix(timeSeconds: Double, speed: Double, course: Double, courseAccuracy: Double) {
        if (!timeSeconds.isFinite() || timeSeconds < 0) { fixes.clear(); return }
        if (fixes.lastOrNull()?.let { timeSeconds < it.time } == true) fixes.clear()
        if (fixes.lastOrNull()?.time == timeSeconds) fixes.removeAt(fixes.lastIndex)
        fixes.add(Fix(timeSeconds, speed, course, courseAccuracy))
        fixes.removeAll { timeSeconds - it.time > 6 }
        if (fixes.size > 64) fixes.subList(0, fixes.size - 64).clear()
    }

    // Rate is the measured magnitude of the three-axis angular velocity in °/s.
    fun recordRotation(timeSeconds: Double, rateDegreesPerSecond: Double) {
        if (!timeSeconds.isFinite() || timeSeconds < 0) { rotations.clear(); return }
        if (rotations.lastOrNull()?.let { timeSeconds < it.time } == true) rotations.clear()
        if (rotations.lastOrNull()?.time == timeSeconds) rotations.removeAt(rotations.lastIndex)
        rotations.add(Rotation(timeSeconds, rateDegreesPerSecond))
        rotations.removeAll { timeSeconds - it.time > 2 }
        if (rotations.size > 128) rotations.subList(0, rotations.size - 128).clear()
    }

    fun motion(at: Double): LaneDepartureMotion? {
        if (!at.isFinite() || at < 0) return null
        val currentIndex = fixes.indexOfLast { it.time <= at }
        if (currentIndex <= 0) return null
        val current = fixes[currentIndex]
        val prior = fixes[currentIndex - 1]
        val interval = current.time - prior.time
        if (at - current.time > 1.1 || interval < 0.2 || interval > 2 || !valid(current) || !valid(prior)) return null
        val rotationIndex = rotations.indexOfLast { it.time <= at }
        if (rotationIndex < 0) return null
        val latestRotation = rotations[rotationIndex]
        if (at - latestRotation.time > 0.35 || !valid(latestRotation)) return null
        var stable = false
        var oldestRotationTime = latestRotation.time
        if (latestRotation.rate <= 5) {
            var samples = 1
            for (index in rotationIndex - 1 downTo 0) {
                val rotation = rotations[index]
                if (!valid(rotation) || rotation.rate > 5 || oldestRotationTime - rotation.time > 0.15 + 1e-9) break
                oldestRotationTime = rotation.time
                samples += 1
                if (latestRotation.time - oldestRotationTime + 1e-9 >= 0.3 && samples >= 3) { stable = true; break }
            }
        }
        var delta = current.course - prior.course
        if (delta > 180) delta -= 360
        if (delta < -180) delta += 360
        return LaneDepartureMotion(min(prior.time, oldestRotationTime), current.speed,
            max(current.accuracy, prior.accuracy), delta / interval, stable)
    }

    private fun valid(fix: Fix) = fix.speed.isFinite() && fix.speed >= 0 && fix.speed <= 80 &&
        fix.course.isFinite() && fix.course >= 0 && fix.course < 360 &&
        fix.accuracy.isFinite() && fix.accuracy >= 0 && fix.accuracy <= 15

    private fun valid(rotation: Rotation) = rotation.rate.isFinite() && rotation.rate >= 0
}
