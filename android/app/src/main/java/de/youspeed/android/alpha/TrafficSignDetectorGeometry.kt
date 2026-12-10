package de.youspeed.android.alpha

import java.util.Locale
import kotlin.math.roundToInt

/** Centered letterbox for the upright camera frame. */
internal data class TrafficSignDetectorGeometry(val sourceWidth: Int, val sourceHeight: Int) {
    init { require(sourceWidth > 0 && sourceHeight > 0) }

    val scale: Double get() = SIZE.toDouble() / maxOf(sourceWidth, sourceHeight)
    val scaledWidth: Double get() = sourceWidth * scale
    val scaledHeight: Double get() = sourceHeight * scale
    val left: Double get() = (SIZE - scaledWidth) / 2
    val top: Double get() = (SIZE - scaledHeight) / 2

    companion object {
        const val SIZE = 1024
        const val FULL_HD_LONG_EDGE = 1920
        const val FULL_HD_SHORT_EDGE = 1080

        fun fullHDSize(width: Int, height: Int): Pair<Int, Int> {
            val scale = minOf(
                1.0,
                FULL_HD_LONG_EDGE.toDouble() / maxOf(width, height),
                FULL_HD_SHORT_EDGE.toDouble() / minOf(width, height),
            )
            return (width * scale).toInt().coerceAtLeast(1) to (height * scale).toInt().coerceAtLeast(1)
        }
    }
}

/** Tight classifier crop in upright source pixels. */
internal class TrafficSignClassifierGeometry private constructor(
    val sourceLeft: Double,
    val sourceTop: Double,
    width: Double,
    height: Double,
    size: Int,
    usesS1: Boolean,
) {
    val scale = size / maxOf(width, height)
    val scaleX = if (usesS1) size / width else scale
    val scaleY = if (usesS1) size / height else scale
    val scaledWidth = width * scaleX
    val scaledHeight = height * scaleY
    val left = (size - scaledWidth) / 2
    val top = (size - scaledHeight) / 2

    companion object {
        const val SIZE = 224
        const val PREPROCESSING_VERSION = "crop-fit-letterbox-rgb-224-min-aspect-0.8-v1"
        const val S1_COMPONENT_ID = "streetshots-s1-de96"
        const val S1_SIZE = 96
        const val S1_PREPROCESSING_VERSION = "crop-fill-rgb-96-min-aspect-0.8-v1"

        fun from(
            box: NormalizedTrafficSignBoundingBox, sourceWidth: Int, sourceHeight: Int, usesS1: Boolean = false,
        ): TrafficSignClassifierGeometry? {
            val width = box.width * sourceWidth
            val height = box.height * sourceHeight
            if (width <= 0 || height <= 0 || width < height * 0.8) return null
            val size = if (usesS1) S1_SIZE else SIZE
            return TrafficSignClassifierGeometry(box.x * sourceWidth, box.y * sourceHeight, width, height, size, usesS1)
        }
    }
}

/** Horizontal source window spanning the full upright frame height. */
internal data class TrafficSignDetectorWindow(val left: Int, val width: Int, val height: Int) {
    init { require(left >= 0 && width > 0 && height > 0) }

    fun sourceBox(box: NormalizedTrafficSignBoundingBox, sourceWidth: Int) =
        NormalizedTrafficSignBoundingBox(
            x = (left + box.x * width) / sourceWidth,
            y = box.y,
            width = box.width * width / sourceWidth,
            height = box.height,
        )

    companion object {
        fun roadside(width: Int, height: Int, countryCode: String?, calibration: VisualRoadCalibration?): TrafficSignDetectorWindow {
            require(width > 0 && height > 0)
            val drivesOnLeft = when (countryCode?.trim()?.uppercase(Locale.ROOT)) {
                "GB", "GBR", "UK" -> true
                else -> false
            }
            val side = minOf(width, height)
            val lastStart = width - side
            val start = if (calibration == null) {
                if (drivesOnLeft) 0 else lastStart
            } else {
                // Use the midpoint of the chosen shoulder guide in upright coordinates.
                val shoulderX = if (drivesOnLeft) (calibration.leftTopX + calibration.leftBottom.x) / 2
                    else (calibration.rightTopX + calibration.rightBottom.x) / 2
                (shoulderX * width - side / 2.0).roundToInt()
            }
            return TrafficSignDetectorWindow(start.coerceIn(0, lastStart), side, height)
        }

        fun twoEdges(width: Int, height: Int): List<TrafficSignDetectorWindow> {
            require(width > 0 && height > 0)
            val whole = TrafficSignDetectorWindow(0, width, height)
            if (width <= height) return listOf(whole)
            val edges = listOf(TrafficSignDetectorWindow(0, height, height),
                TrafficSignDetectorWindow(width - height, height, height))
            return if (width > 2 * height) edges + whole else edges
        }
    }
}
