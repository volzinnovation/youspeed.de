package de.youspeed.android.alpha

import java.time.Instant

// Prepared by the original Android policy, recorded by a fake completion.
// Input = phase, fractional microseconds, quantization or stored time,
// previous version or dash, elapsed microseconds from the true boundary.
private const val KEY = "youspeed.review."
private const val COUNT = KEY + "launch_count"
private const val VERSION = KEY + "last_requested_version"
private const val LAST = KEY + "last_requested_at"

private const val EXACT = KEY + "test_exact_at"

// Isolated alternative. A reader that sees only the millisecond field
// still waits to the next tick. Trust a precise time only in its own bucket.
internal fun ceiling(t: Instant): Long {
    val ms = t.toEpochMilli()
    return if (t.nano % 1_000_000 == 0) ms else Math.addExact(ms, 1L)
}

internal fun SharedPreferences.saveTime(t: Instant): SharedPreferences {
    if (Clock.variant == "exact") putString(EXACT, t.toString())
    return putLong(LAST, if (Clock.variant == "original") t.toEpochMilli() else ceiling(t))
}

internal fun SharedPreferences.readTime(): Instant? {
    if (!contains(LAST)) return null
    val millis = getLong(LAST, 0)
    val raw = getString(EXACT, null)
    if (raw != null) {
        val precise = runCatching { Instant.parse(raw).takeIf { ceiling(it) == millis } }.getOrNull()
        if (precise != null) return precise
    }
    return Instant.ofEpochMilli(millis)
}

private fun exercise(line: String): String {
    val (phase, fraction, stamp, version, offset) = line.split('\t')
    val origin = Instant.EPOCH.plusSeconds(65).plusNanos(fraction.toLong() * 1000)
    val storage = SharedPreferences()
    storage.putInt(COUNT, 9)
    ReviewManagerFactory.pending = null
    AppReviewPrompt.resetForTest()
    if (phase == "write") {
        Clock.nowValue = Instant.EPOCH
        Clock.variant = stamp
        val prompt = AppReviewPrompt.forLaunch(storage)
        Clock.nowValue = origin
        prompt.request(ComponentActivity()) { true }
        val pending = checkNotNull(ReviewManagerFactory.pending)
        check(!storage.contains(LAST) && !storage.contains(VERSION))
        pending.finish()
        check(pending.launches == 1 && !prompt.isEligible(origin))
        check(storage.getString(VERSION, null) == BuildConfig.VERSION_NAME)
        val ms = storage.getLong(LAST, -1)
        if (stamp != "exact") {
            check(!storage.contains(EXACT))
            return ms.toString()
        }
        check(storage.readTime() == origin)
        return ms.toString() + "/" + storage.getString(EXACT, null)
    }

    check(phase == "read")
    if (stamp != "-") {
        storage.putLong(LAST, stamp.substringBefore('/').toLong())
        if ('/' in stamp) storage.putString(EXACT, stamp.substringAfter('/'))
    }
    if (version != "-") storage.putString(VERSION, version)
    storage.putInt(COUNT, 10)
    val prior = storage.data.toMap()
    // Reconstruct stored history relative to the active build. Only the
    // eligibility policy runs in this phase, with no second preparation.
    val now = origin.plusSeconds(AppReviewPolicy.COOLDOWN_SECONDS).plusNanos(offset.toLong() * 1000)
    Clock.nowValue = now.minusSeconds(60)
    val restored = AppReviewPrompt.forLaunch(storage)
    val answer = restored.isEligible(now)
    check(storage.data == prior && ReviewManagerFactory.pending == null)
    return if (answer) "yes" else "no"
}

fun main() {
    while (true) println(exercise(readlnOrNull() ?: return))
}
