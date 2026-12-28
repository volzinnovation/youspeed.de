package de.youspeed.android.alpha

import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit

// Each submission starts after completion of the previous consumer, while a
// provider may still hold its private copy. No sleeps, real jobs or native reads.
internal fun burst(fields: List<String>): List<Any> {
    val (_, pass, policy) = fields
    val capped = policy == "limit"
    val pending = mutableListOf<Attempt>()
    var refused = 0

    fun submit(interrupt: Boolean): AndroidTrafficSignSupplementaryOCR.Read {
        TrafficSignOCRLanguageContext.prepared = null
        script = Script("unused", if (interrupt) "interrupt" else "read", pass.toInt(), true, capped)
        script.resume.countDown()
        val done = CompletableFuture<AndroidTrafficSignSupplementaryOCR.Read>()
        check(AndroidTrafficSignSupplementaryOCR.recognize(panel()) { check(done.complete(it)) })
        return done.get(8, TimeUnit.SECONDS)
    }

    repeat(7) {
        val response = submit(true)
        check(response.failed && response.decision == "engine_failure")
        check(TrafficSignOCRLanguageContext.prepared == null)
        val late = script.plateLate
        if (late == null) {
            check(capped && pending.isNotEmpty() && script.passes == 0 && script.lowerOutcome == "refused")
            refused++
        } else {
            check(script.passes == pass.toInt() && script.lowerOutcome == "interrupt")
            pending.add(late)
        }
        check(pending.all { !it.isComplete && !it.input.released })
        check(AndroidTrafficSignSupplementaryOCR.lateForTest() == pending.size)
        check(Bitmap.alive.get() == pending.size)
    }
    pending.asReversed().forEach { it.finish() }
    check(pending.all { it.input.released } && Bitmap.alive.get() == 0)
    val next = submit(false)
    check(!next.failed && script.passes == 2 && TrafficSignOCRLanguageContext.prepared == "8–17 h")
    check(AndroidTrafficSignSupplementaryOCR.lateForTest() == 0 && Bitmap.alive.get() == 0)
    return listOf(pass, policy, pending.size, refused, next.decision)
}
