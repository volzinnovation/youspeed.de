package de.youspeed.android.alpha

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.SystemClock
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class AndroidIntelRoadPreviewInstrumentedTest {
    @Test
    fun cameraInputProducesRoadGeometryWithoutASignResult() {
        val instrumentation = InstrumentationRegistry.getInstrumentation()
        val options = BitmapFactory.Options().apply { inSampleSize = 2 }
        val scene = instrumentation.context.assets
            .open("tsr-ocr-32/source-scenes/0c6575e7-36c3-4468-a6d0-e709485176df.jpg")
            .use { checkNotNull(BitmapFactory.decodeStream(it, null, options)) }
        val geometry = LaneImageGeometry(scene.width, scene.height, 0, emptyList())
        val frames = LinkedBlockingQueue<IntelRoadPreviewFrame>()
        try {
            AndroidIntelRoadPreviewRuntime(instrumentation.targetContext.assets,
                currentScope = { 1L }, thermallyPaused = { false }, publish = { frames.add(it) }).use { preview ->
                val now = SystemClock.elapsedRealtimeNanos()
                val expiredSource = LanePreviewSourceGeometry(1L, geometry, now, thermalPaused = false)
                var staleFrameCopied = false
                preview.submit(expiredSource, now - IntelRoadPreviewFrame.MAX_AGE_NANOS, null) {
                    staleFrameCopied = true
                    checkNotNull(scene.copy(Bitmap.Config.ARGB_8888, false))
                }
                assertFalse(staleFrameCopied)

                var observed: IntelRoadPreviewFrame? = null
                val outcomes = mutableListOf<String>()
                for (attempt in 1..6) {
                    val captured = SystemClock.elapsedRealtimeNanos()
                    val source = LanePreviewSourceGeometry(1L, geometry, captured, thermalPaused = false)
                    var secondFrameCopied = false
                    preview.submit(source, captured, null) {
                        preview.submit(source, captured, null) {
                            secondFrameCopied = true
                            checkNotNull(scene.copy(Bitmap.Config.ARGB_8888, false))
                        }
                        checkNotNull(scene.copy(Bitmap.Config.ARGB_8888, false))
                    }
                    assertFalse("A busy preview worker must leave the next camera frame alone", secondFrameCopied)
                    val result = frames.poll(2, TimeUnit.SECONDS) ?: continue
                    outcomes += result.outcome
                    if (result.outline != null) {
                        observed = result
                        break
                    }
                }
                assertNotNull("Expected the road model to publish an outline. Outcomes: $outcomes", observed)
                assertTrue(checkNotNull(observed).outcome in listOf("observed", "preview_only"))
            }
        } finally {
            scene.recycle()
        }
    }
}
