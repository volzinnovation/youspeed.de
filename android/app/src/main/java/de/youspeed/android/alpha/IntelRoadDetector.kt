package de.youspeed.android.alpha

import android.content.res.AssetManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Color
import org.tensorflow.lite.DataType
import org.tensorflow.lite.Interpreter
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** Full-frame visible road and pavement markings, in upright camera coordinates. */
internal class IntelRoadDetector(assets: AssetManager) : AutoCloseable {
    private val resized = Bitmap.createBitmap(WIDTH, HEIGHT, Bitmap.Config.ARGB_8888)
    private val canvas = Canvas(resized)
    private val paint = Paint(Paint.FILTER_BITMAP_FLAG)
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

    /** Inference and close run on the road preview's serial worker. */
    fun outline(source: Bitmap): RoadMaskOutline? = overlay(source)?.outline

    fun overlay(source: Bitmap, calibration: VisualRoadCalibration? = null): IntelRoadOverlay? {
        val profile = calibration?.takeIf { it.isValid }
        val crop = IntelRoadCrop(source.width, source.height, profile?.horizonY ?: 0.42,
            profile?.roadBottomY ?: VisualRoadCalibration.DEFAULT_ROAD_BOTTOM_Y)
        canvas.drawColor(Color.BLACK)
        canvas.drawBitmap(source, null, RectF(0f,(-crop.top).toFloat(),WIDTH.toFloat(),(crop.scaledHeight-crop.top).toFloat()), paint)
        resized.getPixels(pixels, 0, WIDTH, 0, 0, WIDTH, HEIGHT)
        input.rewind()
        for (pixel in pixels) {
            input.putFloat((pixel and 0xff).toFloat())
            input.putFloat((pixel shr 8 and 0xff).toFloat())
            input.putFloat((pixel shr 16 and 0xff).toFloat())
        }
        input.rewind(); output.rewind(); interpreter.run(input, output)
        fun isRoad(x:Int,y:Int):Boolean {
            val index=y*WIDTH+x
            return maxOf(scores[index+PIXELS],scores[index+3*PIXELS])>maxOf(scores[index],scores[index+2*PIXELS])
        }
        val outline=RoadMaskOutline.trace(WIDTH,HEIGHT,crop.roadRows,crop.lowerCleanupStartY,::isRoad) ?: return null
        val markings=IntelRoadOverlay.centerMarkings(outline,WIDTH,HEIGHT) { x,y ->
            val probability=scores[3*PIXELS+y*WIDTH+x].toDouble()
            if(probability<0.52)false else {
                val pixel=pixels[y*WIDTH+x]
                val adjacent=listOf(-16,-12,-8,8,12,16).mapNotNull { offset ->
                    val column=x+offset
                    if(column !in 0 until WIDTH || !isRoad(column,y) || scores[3*PIXELS+y*WIDTH+column]>=0.35f)null else {
                        val other=pixels[y*WIDTH+column]
                        IntelPaintContrast.luma(other shr 16 and 0xff,other shr 8 and 0xff,other and 0xff)
                    }
                }
                IntelPaintContrast.qualifies(probability,pixel shr 16 and 0xff,pixel shr 8 and 0xff,pixel and 0xff,adjacent)
            }
        }
        return IntelRoadOverlay(RoadMaskOutline(outline.rows.map { RoadMaskOutline.Row(crop.sourcePoint(it.left),crop.sourcePoint(it.right)) }),
            markings.map { segment -> segment.map(crop::sourcePoint) })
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
    val centerMarkings: List<List<LanePoint>> = emptyList(),
    val calibrationRevision: String? = null,
    val completedAtNanos: Long = capturedAtNanos,
    val outcome: String = if (outline != null) "observed" else "no_road",
) {
    companion object {
        const val MAX_AGE_NANOS = 750_000_000L
    }
}
