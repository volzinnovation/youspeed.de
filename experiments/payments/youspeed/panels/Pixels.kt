package de.youspeed.android.alpha

import java.util.concurrent.atomic.AtomicInteger

// Tiny opaque pixel buffers. No camera, Android Bitmap, real image or text model.
internal class Bitmap(val width: Int, val height: Int, private val argb: IntArray) {
    enum class Config { ARGB_8888 }
    @Volatile var released = false
        private set

    init {
        check(width * height == argb.size)
        alive.incrementAndGet()
    }

    fun copy(config: Config, mutable: Boolean): Bitmap {
        check(!released && config == Config.ARGB_8888 && !mutable)
        return Bitmap(width, height, argb.copyOf())
    }

    fun recycle() {
        check(!released)
        released = true
        alive.decrementAndGet()
    }

    fun getPixels(output: IntArray, offset: Int, stride: Int, x: Int, y: Int, w: Int, h: Int) {
        check(!released && offset == 0 && stride == width && x == 0 && y == 0 && w == width && h == height)
        argb.copyInto(output)
    }

    companion object {
        val alive = AtomicInteger()

        fun createBitmap(base: Bitmap, x: Int, y: Int, w: Int, h: Int): Bitmap {
            check(!base.released && x >= 0 && y >= 0 && x+w <= base.width && y+h <= base.height)
            if (w == base.width && h == base.height) return base
            return Bitmap(w, h, IntArray(w*h) { base.argb[(y + it/w)*base.width + x + it%w] })
        }

        // Only dimensions and lifetime are consumed by the fictional text reader.
        fun createScaledBitmap(base: Bitmap, w: Int, h: Int, filter: Boolean): Bitmap {
            check(!base.released && w == 2*base.width && h == 2*base.height && filter)
            return Bitmap(w, h, IntArray(w*h) { base.argb[(it/w/2)*base.width + it%w/2] })
        }
    }
}

internal fun panel(framed: Boolean = true): Bitmap {
    // A lower frame with short strokes, or uniform grey for the no-panel check.
    val width = 192
    val height = 224
    return Bitmap(width, height, IntArray(width*height) { index ->
        val x = index%width
        val y = index/width
        val light = when {
            !framed -> 85
            x in 41..150 && y in 151..165 && x%14 in 2..6 -> 12
            x in 28..163 && y in 135..186 -> 245
            x in 25..166 && y in 132..189 -> 12
            else -> 85
        }
        -16777216 or (light * 65793)
    })
}

internal enum class TrafficSignSemanticKind { ZONE_START }
internal data class Semantic(val kind: TrafficSignSemanticKind, val value: Int?)
internal data class Box(val x: Double, val y: Double, val width: Double, val height: Double)
internal data class TrafficSignCandidate(val semantic: Semantic, val boundingBox: Box)
