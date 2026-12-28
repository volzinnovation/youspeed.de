package de.youspeed.android.alpha

import java.time.Instant

// INSERT_SCENE

private fun exercise(line: String): String {
    val (count, loops, stored, variant) = line.split('\t')
    val prefs = SharedPreferences()
    prefs.putInt(COUNT, count.toInt())
    when (stored) {
        "rated" -> prefs.data[RATED] = true
        "version" -> prefs.putString(VERSION, BuildConfig.VERSION_NAME)
        "recent" -> prefs.putLong(LAST, 0)
        "clear" -> Unit
        else -> error("Unknown fixture")
    }
    val start = prefs.data.toMap()
    ReviewManagerFactory.pending = null
    repeat(loops.toInt()) {
        AppReviewPrompt.resetForTest()
        Clock.second = 0
        val scene = Scene("ready")
        val active = ComponentActivity()
        val before = prefs.data.toMap()
        repeat(2) {
            when (variant) {
                "early" -> scene.observe(null, active)
                "late" -> scene.observe(AppReviewPrompt.forLaunch(prefs), null)
                else -> error("Unknown boundary")
            }
        }
        check(Clock.second == 0 && ReviewManagerFactory.pending == null)
        check(prefs.data - COUNT == start - COUNT)
        if (variant == "early") check(prefs.data == before)
    }
    val after = prefs.getInt(COUNT, -1)
    // Assume a subsequent Play install can see the same synthetic preferences.
    AppReviewPrompt.resetForTest()
    Clock.second = 0
    Scene("ready").observe(AppReviewPrompt.forLaunch(prefs), ComponentActivity())
    val pending = ReviewManagerFactory.pending
    if (pending != null) {
        check(pending.prepared == 65 && pending.launches == 0)
        pending.finish()
        check(pending.launches == 1)
    }
    return listOf(after, prefs.getInt(COUNT, -1), pending?.prepared ?: -1).joinToString("\t")
}

fun main() {
    while (true) println(exercise(readlnOrNull() ?: return))
}
