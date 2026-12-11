package de.youspeed.android.alpha

import kotlin.math.max
import kotlin.math.min

/** Top-left normalized source box with a causal timestamp in the caller's single time domain. */
internal data class TrafficSignCropObservation(val box: NormalizedTrafficSignBoundingBox, val capturedAtMs: Double)

/** A detector crop is not the camera field of view; cropped loss never proves physical passage. */
internal object TrafficSignROICensor {
    fun hasInternalBoundary(roi: NormalizedTrafficSignBoundingBox): Boolean =
        roi.x > 0.000001 || roi.x + roi.width < 0.999999 || roi.y > 0.000001 || roi.y + roi.height < 0.999999

    fun lossIsCensored(samples: List<TrafficSignCropObservation>, currentAtMs: Double,
        roi: NormalizedTrafficSignBoundingBox): Boolean {
        fun edges(box: NormalizedTrafficSignBoundingBox) = listOf(box.x,box.x+box.width,box.y,box.y+box.height)
        if (!edges(roi).all { it.isFinite() } || roi.width <= 0 || roi.height <= 0 || roi.x < 0 || roi.y < 0 ||
            roi.x+roi.width > 1.000001 || roi.y+roi.height > 1.000001) return true
        if (!hasInternalBoundary(roi)) return false
        val last=samples.lastOrNull() ?: return true
        if (!currentAtMs.isFinite() || !last.capturedAtMs.isFinite() || !edges(last.box).all { it.isFinite() } ||
            last.box.width <= 0 || last.box.height <= 0 || currentAtMs < last.capturedAtMs) return true
        val marginX=max(0.01,min(0.04,last.box.width/2))
        val marginY=max(0.01,min(0.04,last.box.height/2))
        fun crosses(left: Double,right: Double,top: Double,bottom: Double): Boolean =
            (roi.x > 0.000001 && left <= roi.x+marginX) ||
            (roi.x+roi.width < 0.999999 && right >= roi.x+roi.width-marginX) ||
            (roi.y > 0.000001 && top <= roi.y+marginY) ||
            (roi.y+roi.height < 0.999999 && bottom >= roi.y+roi.height-marginY)
        if (crosses(last.box.x,last.box.x+last.box.width,last.box.y,last.box.y+last.box.height)) return true
        val gap=(currentAtMs-last.capturedAtMs)/1000
        if (gap > 0.5) return true
        if (samples.size < 2) return false
        val previous=samples[samples.size-2]
        val interval=(last.capturedAtMs-previous.capturedAtMs)/1000
        if (!interval.isFinite() || interval <= 0 || interval > 0.5 || !edges(previous.box).all { it.isFinite() }) return false
        fun predicted(current: Double,earlier: Double)=current+((current-earlier)/interval).coerceIn(-0.9,0.9)*gap
        val left=predicted(last.box.x,previous.box.x)
        val right=predicted(last.box.x+last.box.width,previous.box.x+previous.box.width)
        val top=predicted(last.box.y,previous.box.y)
        val bottom=predicted(last.box.y+last.box.height,previous.box.y+previous.box.height)
        if (right <= left || bottom <= top) return true
        return crosses(left,right,top,bottom)
    }
}
