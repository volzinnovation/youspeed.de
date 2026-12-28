package de.youspeed.android.alpha

import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executor
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException

internal class Result(val text: String, height: Int) {
    data class Bounds(val top: Int, val bottom: Int, val left: Int)
    data class Line(val text: String, val boundingBox: Bounds?, val confidence: Float)
    data class Block(val lines: List<Line>)
    val textBlocks = listOf(Block(listOf(Line(text, Bounds(0, height-1, 0), 0.9f))))
}

internal class Attempt(val input: Bitmap, val text: String, val zone: Boolean) {
    private val callbacks = mutableListOf<() -> Unit>()
    var isComplete = false
        private set

    fun addOnCompleteListener(executor: Executor, action: () -> Unit) {
        if (isComplete) executor.execute(action) else callbacks.add { executor.execute(action) }
    }

    fun finish() {
        check(!isComplete)
        isComplete = true
        callbacks.forEach { it() }
    }
}

internal object InputImage {
    fun fromBitmap(value: Bitmap, rotation: Int): Bitmap {
        check(!value.released && rotation == 0)
        return value
    }
}

internal object TrafficSignOCRLanguageContext {
    var prepared: String? = null
    fun prepare(text: String) {
        check(prepared == null)
        prepared = text
    }
}

// One controlled pause at a known pass. The other lane can run at that point.
internal class Script(val zone: String, val lower: String, val pause: Int, val own: Boolean,
                      val limit: Boolean = false) {
    val waiting = CountDownLatch(1)
    val resume = CountDownLatch(1)
    var passes = 0
    var zoneCalls = 0
    var primaryOutcome: String? = null
    var lowerOutcome: String? = null
    var zoneLate: Attempt? = null
    var plateLate: Attempt? = null
}

internal lateinit var script: Script

internal class Reader(private val zone: Boolean) {
    val pending = java.util.concurrent.atomic.AtomicInteger()
    fun process(input: Bitmap): Attempt {
        if (zone) {
            script.zoneCalls++
            if (script.zone == "launch") {
                script.primaryOutcome = "launch"
                error("Synthetic launch failure")
            }
            return Attempt(input, script.zone, true)
        }
        check(script.plateLate == null)
        if (script.limit && pending.get() != 0) {
            script.lowerOutcome = "refused"
            error("Synthetic provider occupied")
        }
        val index = ++script.passes
        val text = if (script.lower == "conflict" && index == 2) "8–18 h" else "8–17 h"
        // A provider retaining the input must take its own copy before returning.
        val retained = if (script.own) input.copy(Bitmap.Config.ARGB_8888, false) else input
        val task = Attempt(retained, text, false)
        val own = script.own
        pending.incrementAndGet()
        task.addOnCompleteListener(Executor { it.run() }) {
            if (own) retained.recycle()
            check(pending.decrementAndGet() >= 0)
        }
        return task
    }
}

internal object Tasks {
    fun await(task: Attempt, duration: Long, unit: TimeUnit): Result {
        check(task.zone && !task.input.released && unit.toMillis(duration) == 500L)
        if (task.text == "late") {
            script.zoneLate = task
            script.primaryOutcome = "late"
            throw TimeoutException()
        }
        task.finish()
        script.primaryOutcome = task.text
        if (task.text == "failure") error("Synthetic zone failure")
        return Result(task.text, task.input.height)
    }

    fun await(task: Attempt): Result {
        check(!task.zone && !task.input.released)
        if (script.passes == script.pause) {
            script.waiting.countDown()
            check(script.resume.await(8, TimeUnit.SECONDS))
            if (script.lower == "interrupt") {
                script.plateLate = task
                script.lowerOutcome = "interrupt"
                throw InterruptedException()
            }
        }
        val value = Result(task.text, task.input.height)
        task.finish()
        if (script.lower == "failure" && script.passes == script.pause) {
            script.lowerOutcome = "failure"
            error("Synthetic plate failure")
        }
        script.lowerOutcome = task.text
        return value
    }
}
