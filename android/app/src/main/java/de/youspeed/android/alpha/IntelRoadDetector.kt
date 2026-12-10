package de.youspeed.android.alpha

import android.content.res.AssetManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Rect
import org.tensorflow.lite.DataType
import org.tensorflow.lite.Interpreter
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** Full-frame visible road and pavement markings, in upright camera coordinates. */
internal class IntelRoadDetector(assets: AssetManager) : AutoCloseable {
    private val resized = Bitmap.createBitmap(WIDTH, HEIGHT, Bitmap.Config.ARGB_8888)
    private val canvas = Canvas(resized)
    private val paint = Paint(Paint.FILTER_BITMAP_FLAG)
    private val destination = Rect(0, 0, WIDTH, HEIGHT)
    private val pixels = IntArray(PIXELS)
    private val input = directFloats(PIXELS * 3)
    private val output = directFloats(PIXELS * 4)
    private val scores = output.asFloatBuffer()
    private val interpreter = Interpreter(loadModel(assets), Interpreter.Options().setNumThreads(4)).also {
        try {
            require(it.getInputTensor(0).shape().contentEquals(intArrayOf(1, HEIGHT, WIDTH, 3)))
            require(it.getOutputTensor(0).shape().contentEquals(intArrayOf(1, 4, HEIGHT, WIDTH)))
            require(it.getInputTensor(0).dataType() == DataType.FLOAT32)
            require(it.getOutputTensor(0).dataType() == DataType.FLOAT32)
        } catch (failure: RuntimeException) {
            it.close()
            throw failure
        }
    }

    /** Inference and close run on the camera backend's serial worker. */
    fun outline(source: Bitmap): RoadMaskOutline? {
        canvas.drawBitmap(source, null, destination, paint)
        resized.getPixels(pixels, 0, WIDTH, 0, 0, WIDTH, HEIGHT)
        input.rewind()
        for (pixel in pixels) {
            input.putFloat((pixel and 0xff).toFloat()) // BGR, values 0–255.
            input.putFloat((pixel shr 8 and 0xff).toFloat())
            input.putFloat((pixel shr 16 and 0xff).toFloat())
        }
        input.rewind()
        output.rewind()
        interpreter.run(input, output)
        return RoadMaskOutline.trace(WIDTH, HEIGHT) { x, y ->
            val pixel = y * WIDTH + x
            val road = maxOf(scores[pixel + PIXELS], scores[pixel + 3 * PIXELS])
            val other = maxOf(scores[pixel], scores[pixel + 2 * PIXELS])
            road > other
        }
    }

    override fun close() {
        interpreter.close()
        resized.recycle()
    }

    companion object {
        const val WIDTH = 896
        const val HEIGHT = 512
        const val BUDGET_NANOS = 200_000_000L
        private const val PIXELS = WIDTH * HEIGHT

        private fun directFloats(count: Int): ByteBuffer =
            ByteBuffer.allocateDirect(count * Float.SIZE_BYTES).order(ByteOrder.nativeOrder())

        private fun loadModel(assets: AssetManager): ByteBuffer {
            val model = assets.open("road-area-models/road-segmentation-adas-0001-fp32.tflite").use { it.readBytes() }
            return ByteBuffer.allocateDirect(model.size).order(ByteOrder.nativeOrder()).apply {
                put(model)
                rewind()
            }
        }
    }
}

internal data class IntelRoadPreviewFrame(
    val outline: RoadMaskOutline?,
    val geometry: LaneImageGeometry,
    val scope: Long,
    val capturedAtNanos: Long,
)

/** The sides and midpoint of the road connected to the lower camera view. */
internal data class RoadMaskOutline(val rows: List<Row>) {
    data class Row(val left: LanePoint, val right: LanePoint) {
        val center get() = LanePoint((left.x + right.x) / 2, left.y)
    }

    companion object {
        inline fun trace(width: Int, height: Int, isRoad: (Int, Int) -> Boolean): RoadMaskOutline? {
            if (width < 2 || height < 3) return null
            val minimumSpan = maxOf(2, width / 100)
            val step = maxOf(1, height / 64)
            val center = width / 2
            val rows = mutableListOf<Row>()
            var previous: IntRange? = null

            for (y in (height - 1) downTo 0 step step) {
                var selected: IntRange? = null
                var bestDistance = width
                var x = 0
                while (x < width) {
                    if (!isRoad(x, y)) {
                        x++
                        continue
                    }
                    val start = x
                    do { x++ } while (x < width && isRoad(x, y))
                    if (x - start < minimumSpan) continue
                    if (previous != null) {
                        if (start > previous.last || x <= previous.first) continue
                        selected = (selected?.first ?: start) until x
                    } else {
                        val distance = maxOf(0, start - center, center - (x - 1))
                        if (distance < bestDistance) {
                            selected = start until x
                            bestDistance = distance
                        }
                    }
                }
                if (selected == null || (previous == null && (y < height * 2 / 3 || bestDistance > width / 6))) {
                    if (previous != null || y < height * 2 / 3) break
                    continue
                }
                val rowY = y.toDouble() / (height - 1)
                rows += Row(LanePoint(selected.first.toDouble() / width, rowY),
                    LanePoint((selected.last + 1).toDouble() / width, rowY))
                previous = selected
            }
            return rows.takeIf { it.size >= 3 }?.let(::RoadMaskOutline)
        }
    }
}
