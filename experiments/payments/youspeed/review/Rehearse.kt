package de.youspeed.android.alpha

import java.time.Instant

// Delegate to the actual lambda each time. This is not Compose.
private val samples = mutableListOf<Boolean>()
private fun rememberUpdatedState(newValue: () -> Boolean) = lazyOf({
    newValue().also { samples.add(it) }
})
private class Stop : Exception()
private fun delay(ms: Int) {
    check(ms == 1000)
    if (++Clock.second > 80) throw Stop()
}
private fun LaunchedEffect(prompt: AppReviewPrompt?, activity: ComponentActivity?, action: () -> Unit) {
    try {
        action()
    } catch (_: Stop) {
        check(prompt != null && activity != null)
    }
}

private fun Scene.observe(reviewPrompt: AppReviewPrompt?, reviewActivity: ComponentActivity?) {
    // INSERT_CALLER
}

private const val KEY = "youspeed.review."
private const val LAST = KEY+"last_requested_at"
private const val VERSION = KEY+"last_requested_version"
private const val COUNT = KEY+"launch_count"
private const val RATED = KEY+"user_confirmed_rated"

private fun episode(before: String, late: String, guard: Boolean): List<Any> {
    Clock.second = 0
    ReviewManagerFactory.pending = null
    AppReviewPrompt.resetForTest()
    val prefs = SharedPreferences()
    val host = ComponentActivity()
    val scene = Scene(before)
    samples.clear()
    val startTime = Clock.now()
    prefs.putInt(COUNT, if (before == "few") 8 else 9)
    if (before == "rated") prefs.data[RATED] = true
    if (before == "version") prefs.putString(VERSION,BuildConfig.VERSION_NAME)
    if (before == "cooldown" || before == "limit") {
        val first = if (before == "limit") 66L else 100L
        prefs.putLong(LAST,(first-15552000L)*1000)
    }
    val prompt = if (before == "disabled") null else AppReviewPrompt.forLaunch(prefs)
    if (prompt != null) {
        check(AppReviewPrompt.forLaunch(prefs) === prompt)
        check(prefs.data[COUNT] == if (before == "few") 9 else 10)
    }
    val start = prefs.data.toMap()
    scene.observe(prompt,if (before=="absent") null else host)
    check(start == prefs.data)
    if (prompt == null || Clock.second > 80 || before == "absent") {
        check(ReviewManagerFactory.pending == null)
        check(before in listOf("disabled","absent","version","rated","cooldown","few","blocked"))
        return listOf(-1,0,false,false,"-")
    }
    val pending = checkNotNull(ReviewManagerFactory.pending)
    check(pending.prepared == Clock.second && pending.launches == 0)
    check(!prompt.isEligible(Clock.now()))
    Clock.second += 2
    when (late) {
        "failed" -> pending.isSuccessful = false
        "finish" -> host.isFinishing = true
        "destroy" -> host.isDestroyed = true
        "pause" -> host.lifecycle.currentState = Lifecycle.State.PAUSED
        "rated" -> prefs.data[RATED] = true
        "rewind" -> Clock.second = 10
        "recent" -> prefs.putLong(LAST,Clock.now().minusSeconds(1).toEpochMilli())
        "version" -> prefs.putString(VERSION,BuildConfig.VERSION_NAME)
        "replacement" -> {
            host.isDestroyed = true
            val other = AppReviewPrompt.forLaunch(prefs)
            check(other === prompt)
            other.request(ComponentActivity()) { true }
            check(pending === ReviewManagerFactory.pending && prefs.data == start)
        }
        "returned" -> {
            host.lifecycle.currentState = Lifecycle.State.PAUSED
            host.lifecycle.currentState = Lifecycle.State.RESUMED
        }
    }
    scene.after = late
    // Alternative fake supplier. Recheck eligibility just before returning.
    // The pending attempt itself is excluded. No second request can start.
    if (guard && pending.isSuccessful) {
        val stillEligible = AppReviewPolicy.isEligible(
            prefs.getInt(COUNT,0),prefs.getBoolean(RATED,false),false,BuildConfig.VERSION_NAME,
            prefs.getString(VERSION,null),(prefs.data[LAST] as? Long)?.let(Instant::ofEpochMilli),
            startTime,Clock.now())
        if (!stillEligible) pending.isSuccessful = false
    }
    val prior = prefs.data.toMap()
    samples.clear()
    pending.finish()
    check(samples.size <= 1)
    val expected = if (pending.launches == 1) prior + mapOf(
        LAST to Clock.now().toEpochMilli(), VERSION to BuildConfig.VERSION_NAME) else prior
    check(expected == prefs.data)
    // A replacement activity still uses the same launch after failed preparation.
    val replacement = AppReviewPrompt.forLaunch(prefs)
    check(replacement === prompt && !replacement.isEligible(Clock.now()))
    replacement.request(ComponentActivity()) { true }
    check(ReviewManagerFactory.pending === pending && prefs.data == expected)
    AppReviewPrompt.resetForTest()
    val next = AppReviewPrompt.forLaunch(prefs)
    val nextEligible = next.isEligible(Clock.now().plusSeconds(60))
    return listOf(pending.prepared,pending.launches,prior != expected,nextEligible,
        samples.singleOrNull()?.toString() ?: "-")
}

fun main() {
    while (true) {
        val fields = (readlnOrNull() ?: return).split('\t')
        val (before,late,mode) = fields
        println(episode(before,late,mode=="refresh").joinToString("\t"))
    }
}
