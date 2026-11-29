package de.youspeed.android.alpha

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import java.security.MessageDigest

internal data class AndroidTrafficSignReferenceResult(
    val timingProfile: TrafficSignInferenceTimingProfile,
    val warmInferenceTimesMs: List<Double>,
    val executionBackend: String,
)

/** Fixture and timing assertions for packaged models in native tests. */
internal object AndroidTrafficSignReferenceProbe {
    const val REFERENCE_ASSET = "tsr-panoramax-0906fc23.jpg"
    const val REFERENCE_SHA256 = "3ad4c4349a121ab9695a8febaeb0bff4feadef4739672f434c63e98c8f0d3d0b"
    const val REFERENCE_CLASS_ID = "maxspeed:70"
    private const val WARM_RUNS = 2

    /** Call on the engine's owner thread. */
    fun run(
        context: Context,
        engine: AndroidLiteRtTrafficSignInferenceEngine,
        pack: TrafficSignModelPack,
    ): AndroidTrafficSignReferenceResult {
        val bytes = context.assets.open(REFERENCE_ASSET).use { it.readBytes() }
        val hash = MessageDigest.getInstance("SHA-256").digest(bytes)
            .joinToString("") { "%02x".format(it.toInt() and 0xff) }
        check(hash == REFERENCE_SHA256) { "Traffic-sign test fixture failed its integrity check" }
        val bitmap = checkNotNull(BitmapFactory.decodeByteArray(bytes, 0, bytes.size)) {
            "Traffic-sign test fixture could not be decoded"
        }
        val referenceMapping = pack.classMapping.firstOrNull {
            it.classId == REFERENCE_CLASS_ID
        }?.takeIf { "DE" in pack.countries }
        fun checkRecognition(result: AndroidTrafficSignInferenceResult) {
            if (referenceMapping == null) return
            check(result.detections.any { detection ->
                val candidate = detection.candidate
                candidate.rawClassId == referenceMapping.classId &&
                    candidate.semantic.kind == TrafficSignSemanticKind.MAXIMUM_SPEED &&
                    candidate.semantic.value == 70 &&
                    candidate.rawScore >= maxOf(referenceMapping.threshold, pack.thresholds.confirmed) &&
                    (candidate.classifierRawScore ?: 0.0) >= TrafficSignDisplayPolicy.MINIMUM_SCORE
            }) { "Expected the reference 70 km/h sign" }
        }
        try {
            if (referenceMapping == null) {
                // The scene is portrait. Exercise the classifier on a square crop.
                val side = minOf(bitmap.width, bitmap.height)
                val square = Bitmap.createBitmap(bitmap, (bitmap.width - side) / 2, (bitmap.height - side) / 2, side, side)
                try {
                    checkNotNull(engine.classifyCropForDiagnostic(square)) { "Expected a classifier result for ${pack.packId}" }
                } finally {
                    if (square !== bitmap) square.recycle()
                }
            }
            // Compilation/cold caches are excluded from the allowance for steady live frames.
            checkRecognition(engine.recognizeAllWithDiagnostics(bitmap))
            val warmResults = List(WARM_RUNS) {
                engine.recognizeAllWithDiagnostics(bitmap).also(::checkRecognition)
            }
            val timings = warmResults.map { it.inferenceMs }
            return AndroidTrafficSignReferenceResult(
                timingProfile = checkNotNull(TrafficSignInferenceTimingPolicy.profile(
                    manifestConfirmationWindowMs = pack.thresholds.confirmationWindowMs,
                    inferenceTimesMs = timings,
                )),
                warmInferenceTimesMs = timings,
                executionBackend = warmResults.last().executionBackend,
            )
        } finally {
            bitmap.recycle()
        }
    }
}
