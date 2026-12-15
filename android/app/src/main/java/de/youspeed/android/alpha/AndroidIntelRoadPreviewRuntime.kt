package de.youspeed.android.alpha

import android.content.res.AssetManager
import android.graphics.Bitmap
import android.os.SystemClock
import android.util.Log
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.atomic.AtomicBoolean

/** Samples CameraX directly so sign latency and sign admission cannot hold up road inference. */
internal class AndroidIntelRoadPreviewRuntime(
    assets: AssetManager,
    private val currentScope: () -> Long?,
    private val thermallyPaused: () -> Boolean,
    private val publish: (IntelRoadPreviewFrame) -> Unit,
) : AutoCloseable {
    private val executor = Executors.newSingleThreadExecutor { Thread(it, "YouSpeedIntelRoad") }
    private val closed = AtomicBoolean(false)
    private val inFlight = AtomicBoolean(false)
    private val rotation = AndroidTrafficSignBitmapRotation()
    private val centerTracker = IntelCenterMarkingTracker()
    private val detector = lazy {
        runCatching { IntelRoadDetector(assets) }
            .onFailure { Log.w("IntelRoad", "Road mask model unavailable", it) }
            .getOrNull()
    }

    /** Called at the camera's preview sampling cadence. The worker only owns copied pixels. */
    fun submit(
        source: LanePreviewSourceGeometry,
        capturedAtNanos: Long,
        savedCalibration: VisualRoadCalibration?,
        copyBitmap: () -> Bitmap,
    ) {
        val age = SystemClock.elapsedRealtimeNanos() - capturedAtNanos
        if (source.thermalPaused || !isCurrent(source.scope) ||
            age !in 0L..<IntelRoadDetector.BUDGET_NANOS || !inFlight.compareAndSet(false, true)) return
        val bitmap = try {
            copyBitmap()
        } catch (failure: RuntimeException) {
            inFlight.set(false)
            Log.w("IntelRoad", "Could not copy the road preview frame", failure)
            return
        }

        try {
            executor.execute {
                try {
                    detect(source, capturedAtNanos, savedCalibration, bitmap)
                } finally {
                    bitmap.recycle()
                    inFlight.set(false)
                }
            }
        } catch (_: RejectedExecutionException) {
            // The camera closed while the analyzer was copying the frame.
            bitmap.recycle()
            inFlight.set(false)
        }
    }

    private fun isCurrent(scope: Long): Boolean =
        !closed.get() && currentScope() == scope && !thermallyPaused()

    private fun detect(
        source: LanePreviewSourceGeometry,
        capturedAtNanos: Long,
        savedCalibration: VisualRoadCalibration?,
        rawBitmap: Bitmap,
    ) {
        if (!isCurrent(source.scope) ||
            SystemClock.elapsedRealtimeNanos() - capturedAtNanos !in 0L..<IntelRoadDetector.BUDGET_NANOS) return
        val geometry = source.geometry
        val calibration = savedCalibration?.takeIf {
            it.compatible(geometry.uprightWidth, geometry.uprightHeight, source.orientationKey)
        }
        val model = detector.value
        val result = runCatching {
            model?.overlay(rotation.orient(rawBitmap, geometry.rotationDegrees), calibration)
        }.onFailure { Log.w("IntelRoad", "Road mask inference failed", it) }
        val overlay = result.getOrNull()
        val completedAt = SystemClock.elapsedRealtimeNanos()
        val elapsed = completedAt - capturedAtNanos
        if (!isCurrent(source.scope)) return

        // The dashcam can paint a still-fresh result. Sign and departure
        // evidence retain the stricter road-frame deadline.
        val visibleOverlay = overlay?.takeIf { elapsed in 0L..<IntelRoadPreviewFrame.MAX_AGE_NANOS }
        val outcome = when {
            model == null -> "model_unavailable"
            result.isFailure -> "inference_failed"
            elapsed !in 0L..<IntelRoadPreviewFrame.MAX_AGE_NANOS -> "budget_exceeded"
            visibleOverlay == null -> "no_road"
            elapsed > IntelRoadDetector.BUDGET_NANOS -> "preview_only"
            else -> "observed"
        }
        val centerMarkings = if (visibleOverlay == null) {
            centerTracker.reset()
            emptyList()
        } else {
            centerTracker.update(visibleOverlay.centerMarkings, capturedAtNanos / 1e9,
                "${source.scope}:${geometry.width}x${geometry.height}:${geometry.rotationDegrees}:${calibration?.revision}")
        }
        publish(IntelRoadPreviewFrame(visibleOverlay?.outline, geometry, source.scope, capturedAtNanos,
            centerMarkings = centerMarkings, calibrationRevision = calibration?.revision,
            completedAtNanos = completedAt, outcome = outcome))
    }

    override fun close() {
        if (!closed.compareAndSet(false, true)) return
        executor.execute {
            try {
                if (detector.isInitialized()) detector.value?.close()
            } finally {
                rotation.close()
            }
        }
        executor.shutdown()
    }
}
