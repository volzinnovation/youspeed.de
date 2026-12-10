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
    fun mask(source: Bitmap): IntArray {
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
        return IntArray(PIXELS) { pixel ->
            val road = maxOf(scores[pixel + PIXELS], scores[pixel + 3 * PIXELS])
            val other = maxOf(scores[pixel], scores[pixel + 2 * PIXELS])
            if (road > other) PREVIEW_GREEN else 0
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
        private const val PREVIEW_GREEN = 0x481CC671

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
    val bitmap: Bitmap,
    val geometry: LaneImageGeometry,
    val scope: Long,
    val capturedAtNanos: Long,
)
