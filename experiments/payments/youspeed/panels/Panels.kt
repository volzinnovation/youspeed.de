package de.youspeed.android.alpha

import java.util.concurrent.CompletableFuture
import java.util.concurrent.TimeUnit

private typealias OCR = AndroidTrafficSignSupplementaryOCR

private fun exercise(fields: List<String>): List<Any> {
    val (zone, lower, pass, policy, shape) = fields
    script = Script(zone, lower, pass.toInt(), policy == "owned")
    TrafficSignOCRLanguageContext.prepared = null
    val scene = panel()
    val result = CompletableFuture<AndroidTrafficSignSupplementaryOCR.Read>()
    check(OCR.recognize(panel()) { check(result.complete(it)) })
    try {
        check(script.waiting.await(8, TimeUnit.SECONDS)) { "No pending pass " + result.getNow(null) }
        val refused = panel()
        check(!OCR.recognize(refused) { error("Unexpected second reader") } && !refused.released)
        refused.recycle()
        val box = if (shape == "whole") Box(0.0,0.0,1.0,1.0) else Box(0.125,0.125,0.75,0.75)
        val candidate = TrafficSignCandidate(Semantic(TrafficSignSemanticKind.ZONE_START, 30),box)
        val verified = OCR.verifiesZone(scene,candidate)
        val pending = script.zoneLate
        if (pending != null) {
            check(pending.input !== scene && !pending.input.released && !pending.isComplete)
            check(!OCR.verifiesZone(scene,candidate))
        }
        check(!scene.released && !result.isDone && script.zoneCalls == 1)
        check(script.primaryOutcome == zone)
        scene.recycle()
        script.resume.countDown()
        val plate = result.get(8, TimeUnit.SECONDS)
        check(script.lowerOutcome == when (lower) {
            "read" -> "8–17 h"
            "conflict" -> "8–18 h"
            else -> lower
        })
        check(plate.failed == (plate.decision == "engine_failure"))
        val late = script.plateLate
        val releasedEarly = late?.input?.released == true
        // Only inspect ownership. Never read a buffer after it was released.
        late?.finish()
        if (late != null) check(late.input.released)
        if (pending != null) {
            check(!pending.input.released)
            pending.finish()
            check(pending.input.released)
        }
        val blank = CompletableFuture<AndroidTrafficSignSupplementaryOCR.Read>()
        check(OCR.recognize(panel(false)) { check(blank.complete(it)) })
        val noPlate = blank.get(8,TimeUnit.SECONDS)
        check(noPlate.rect == null && !noPlate.failed && noPlate.passes.isEmpty())
        check(Bitmap.alive.get() == 0 && OCR.lateForTest() == 0) { "Retained pixels or attempts" }
        return listOf(verified, plate.decision, script.passes, TrafficSignOCRLanguageContext.prepared ?: "-",
            pending != null, late != null, releasedEarly)
    } finally {
        script.resume.countDown()
    }
}

fun main() {
    try {
        while (true) {
            val command = readlnOrNull() ?: return
            val fields = command.split('\t')
            val row = if (fields.first() == "burst") burst(fields) else exercise(fields)
            println(row.joinToString("\t"))
        }
    } finally {
        OCR.closeForTest()
    }
}
