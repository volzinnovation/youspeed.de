package de.youspeed.android.alpha

import java.io.InputStream
import java.time.Instant
import lab.speedfixture.Replay

// Product-specific dependencies are absent. Keep the optional call site compiled.
private interface RatingSlot {
    fun isEligible(now: Instant): Boolean
    fun request(activity: ComponentActivity, isSafe: () -> Boolean)
}

// INSERT_SCENE

object FreeStartup {
    fun checkAll(open: (String) -> InputStream): Int {
        var count = 0
        open("screens").bufferedReader(Charsets.UTF_8).useLines { lines ->
            for (row in lines) {
                val (screen, host) = row.split('\t')
                val scene = Scene("ready").apply { after = screen }
                val activity = when (host) {
                    "absent" -> null
                    "foreground" -> ComponentActivity()
                    "paused" -> ComponentActivity().apply { lifecycle.currentState = Lifecycle.State.PAUSED }
                    else -> error("Unknown activity")
                }
                samples.clear()
                Clock.second = 0
                // The free variant deliberately supplies no prompt, before
                // any preference, activity or service lookup by the caller.
                repeat(2) { scene.observe(null, activity) }
                check(samples.isEmpty() && Clock.second == 0) { "Unexpected polling" }
                count++
            }
        }
        check(count > 0)
        return count + Replay.checkAll(open)
    }
}
