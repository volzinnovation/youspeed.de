package de.youspeed.android.alpha

import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.hardware.camera2.CaptureRequest
import android.hardware.camera2.CameraCharacteristics
import android.os.PowerManager
import android.os.Handler
import android.os.Looper
import android.util.Size
import android.util.Log
import androidx.camera.core.CameraSelector
import androidx.camera.camera2.interop.Camera2Interop
import androidx.camera.core.ExtendableBuilder
import androidx.camera.camera2.interop.Camera2CameraInfo
import androidx.camera.camera2.interop.ExperimentalCamera2Interop
import androidx.camera.core.ImageAnalysis
import androidx.camera.core.ImageCapture
import androidx.camera.core.ImageCaptureException
import androidx.camera.core.ImageProxy
import androidx.camera.core.Preview
import androidx.camera.core.resolutionselector.AspectRatioStrategy
import androidx.camera.core.resolutionselector.ResolutionSelector
import androidx.camera.core.resolutionselector.ResolutionStrategy
import androidx.camera.lifecycle.ProcessCameraProvider
import androidx.camera.video.FileOutputOptions
import androidx.camera.video.Recorder
import androidx.camera.video.Recording
import androidx.camera.video.VideoCapture
import androidx.camera.video.VideoRecordEvent
import androidx.core.content.ContextCompat
import androidx.lifecycle.LifecycleOwner
import java.io.FileInputStream
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.MappedByteBuffer
import java.security.MessageDigest
import java.time.Instant
import java.util.Locale
import java.util.UUID
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.max
import kotlin.math.min
import org.tensorflow.lite.DataType
import org.tensorflow.lite.Interpreter
import org.tensorflow.lite.gpu.CompatibilityList
import org.tensorflow.lite.gpu.GpuDelegate
import org.tensorflow.lite.gpu.GpuDelegateFactory

enum class TrafficSignCameraRuntimeState {
    DISABLED,
    REQUESTING_PERMISSION,
    STARTING,
    ACTIVE,
    DENIED,
    UNAVAILABLE,
    FAILED,
}

internal data class AndroidTrafficSignVerifiedPack(
    val modelPack: TrafficSignModelPack,
    val detectorArtifact: TrafficSignArtifact,
    val classifierArtifact: TrafficSignArtifact,
    val detectorModel: MappedByteBuffer,
    val classifierModel: MappedByteBuffer,
    val displayCatalog: TrafficSignDisplayCatalog,
    val manifestSHA256: String = "",
    val d4DetectorThreshold: Double? = null,
)

internal object AndroidTrafficSignModelPackLoader {
    const val PACK_ASSET_ROOT = "tsr/DE.panoramax-bootstrap.tsrmodelpack"
    const val MANIFEST_ASSET_PATH = "$PACK_ASSET_ROOT/manifest.json"

    fun load(context: Context, countryCode: String = "DE"): AndroidTrafficSignVerifiedPack {
        val normalizedCountry = AndroidTrafficSignModelPackSelection.availableCountryCode(countryCode)
            ?: error("No bundled Android TSR pack for country $countryCode")
        val packAssetRoot = AndroidTrafficSignModelPackSelection.assetRoot(normalizedCountry)
        val manifestAssetPath = "$packAssetRoot/manifest.json"
        val assets = context.assets
        val manifestBytes = assets.open(manifestAssetPath).use { it.readBytes() }
        val modelPack = TrafficSignModelPackJson.decode(manifestBytes.toString(Charsets.UTF_8))
        TrafficSignModelPackValidator.requireValid(modelPack)
        require(modelPack.countries.any { PenaltyCountryCodes.alpha2(it) == normalizedCountry }) {
            "The bundled Android TSR pack does not support $normalizedCountry"
        }
        require(modelPack.pipeline == TrafficSignPipeline.PROPOSAL_CLASSIFICATION) {
            "The bundled Android TSR pack must use proposal classification"
        }
        val detectorArtifact = requireNotNull(modelPack.androidArtifact(modelPack.detector)) {
            "The bundled TSR pack has no Android detector"
        }
        val classifierComponent = requireNotNull(modelPack.classifier) {
            "The bundled TSR pack has no classifier component"
        }
        val classifierArtifact = requireNotNull(modelPack.androidArtifact(classifierComponent)) {
            "The bundled TSR pack has no Android classifier"
        }
        require(detectorArtifact.format == TrafficSignArtifactFormat.TFLITE)
        require(classifierArtifact.format == TrafficSignArtifactFormat.TFLITE)
        require(detectorArtifact.inputShape == listOf(1, DETECTOR_SIZE, DETECTOR_SIZE, 3))
        val usesS1 = classifierComponent.componentId == TrafficSignClassifierGeometry.S1_COMPONENT_ID
        val classifierSize = if (usesS1) TrafficSignClassifierGeometry.S1_SIZE else TrafficSignClassifierGeometry.SIZE
        require(classifierArtifact.inputShape == listOf(1, classifierSize, classifierSize, 3))
        require(detectorArtifact.outputSchema == "yolo_raw_xywh_class_scores_v1")
        require(classifierArtifact.outputSchema == "classification_probabilities_v1")

        val referenceCatalog = TrafficSignDisplayCatalog.bundled(assets, normalizedCountry)
        val displayCatalog = if (usesS1) {
            referenceCatalog.withClassifier(classifierComponent.sourceCheckpoint.sha256, modelPack.classMapping.map { it.classId })
        } else {
            require(referenceCatalog.checkpointSha256 == classifierComponent.sourceCheckpoint.sha256) {
                "TSR class catalog does not match the classifier checkpoint"
            }
            referenceCatalog
        }
        val usesGermanD4 = normalizedCountry == "DE" && modelPack.detector.componentId == "streetshots-d4"
        val detectorModel = mapAndVerify(context, packAssetRoot, detectorArtifact)
        val classifierModel = mapAndVerify(context, packAssetRoot, classifierArtifact)
        return AndroidTrafficSignVerifiedPack(
            modelPack = modelPack,
            detectorArtifact = detectorArtifact,
            classifierArtifact = classifierArtifact,
            detectorModel = detectorModel,
            classifierModel = classifierModel,
            displayCatalog = displayCatalog,
            manifestSHA256 = MessageDigest.getInstance("SHA-256").digest(manifestBytes).joinToString("") { "%02x".format(it) },
            d4DetectorThreshold = GermanTownTrialOperatingPoint.DETECTOR_FLOOR.takeIf { usesGermanD4 },
        )
    }

    private fun mapAndVerify(context: Context, packAssetRoot: String, artifact: TrafficSignArtifact): MappedByteBuffer {
        val assetPath = "$packAssetRoot/${artifact.path}"
        val mapped = context.assets.openFd(assetPath).use { descriptor ->
            FileInputStream(descriptor.fileDescriptor).channel.use { channel ->
                channel.map(
                    java.nio.channels.FileChannel.MapMode.READ_ONLY,
                    descriptor.startOffset,
                    descriptor.declaredLength,
                )
            }
        }
        verifyDigest(mapped, artifact.sha256, artifact.path)
        return mapped
    }

    private fun verifyDigest(mapped: MappedByteBuffer, expected: String, name: String) {
        val digestBuffer = mapped.duplicate().apply { position(0) }
        val digest = MessageDigest.getInstance("SHA-256").apply { update(digestBuffer) }
        val actualHash = digest.digest()
            .joinToString("") { byte -> "%02x".format(Locale.US, byte.toInt() and 0xff) }
        require(actualHash == expected) {
            "TSR artifact hash mismatch for $name"
        }
        mapped.position(0)
    }

    private const val DETECTOR_SIZE = 1024
}

/** Release the camera buffer once the independent bitmap exists, before model work.
 * Kept separate from the frame lifetime: metadata/prepared geometry remain valid until fusion.
 */
internal class CameraXImageLease(private val closeImage: () -> Unit, private val onClosed: (String) -> Unit = {}) {
    private val closed = AtomicBoolean(false)
    val isClosed: Boolean get() = closed.get()
    fun close(reason: String) {
        if (closed.compareAndSet(false, true)) {
            try { closeImage() } finally { onClosed(reason) }
        }
    }
    fun <T> copyAndClose(copy: () -> T): T {
        check(!closed.get()) { "Camera image was already closed" }
        var copied = false
        try { return copy().also { copied = true } }
        finally { close(if (copied) "bitmap_copied" else "bitmap_copy_failed") }
    }
}

/** Fixed-size timing windows and cumulative counters; no images or per-frame log writes. */
internal class CameraAnalysisCadenceWindow {
    private val intervals = ArrayDeque<Double>()
    private val holds = ArrayDeque<Double>()
    private val bitmapHolds = ArrayDeque<Double>()
    private val counts = linkedMapOf<String, Long>()
    private var lastDelivery: Long? = null
    private var lastReport: Long? = null
    private fun append(window: ArrayDeque<Double>, value: Double) {
        if (window.size == 128) window.removeFirst()
        window.addLast(value.coerceAtLeast(0.0))
    }
    @Synchronized fun delivered(now: Long) {
        lastDelivery?.let { previous -> if (now >= previous) append(intervals, (now-previous)/1e6) }
        lastDelivery = now
        counts["delivered"] = (counts["delivered"] ?: 0)+1
        if (lastReport == null) lastReport = now
    }
    @Synchronized fun event(reason: String) { counts[reason] = (counts[reason] ?: 0)+1 }
    @Synchronized fun closed(reason: String, heldMs: Double) {
        event(reason); append(holds,heldMs)
        if (reason == "bitmap_copied") append(bitmapHolds,heldMs)
    }
    @Synchronized fun reportIfDue(now: Long): Map<String,Any>? {
        if (lastReport == null || now-(lastReport ?: now)<5_000_000_000L) return null
        lastReport = now
        fun timing(values: Collection<Double>): Map<String,Any> {
            if (values.isEmpty()) return mapOf("samples" to 0)
            val sorted = values.sorted()
            fun quantile(p: Double) = sorted[kotlin.math.ceil((sorted.size-1)*p).toInt()]
            return mapOf("samples" to sorted.size,"p50Ms" to quantile(0.5),"p95Ms" to quantile(0.95),"maxMs" to sorted.last())
        }
        return mapOf("counts" to counts.toMap(),"deliveryInterval" to timing(intervals),
            "cameraHold" to timing(holds),"copiedInputCameraHold" to timing(bitmapHolds),
            "pendingCameraInputsAllowed" to false,"timingWindowCapacity" to 128)
    }
}

/** Owns camera pixels only through preparation/copy; frame metadata lives through inference. */
internal class CameraXTrafficSignFrame(
    private val image: ImageProxy,
    private val pathIntrinsics: RoadPathCameraIntrinsics? = null,
    private val pathClockKnown: Boolean = false,
    private val pathCameraGeneration: Long = 0,
    val savedVisualCalibration: VisualRoadCalibration? = null,
    val drivingCountryCode: String? = null,
    val roadsideCaptureScope: String? = null,
    onCameraReleased: (String, Double) -> Unit = { _, _ -> },
) : TrafficSignNormalizedFrameHandle {
    val receivedAtNanos: Long = System.nanoTime()
    private val released = AtomicBoolean(false)
    private val imageLease = CameraXImageLease(image::close) { reason ->
        onCameraReleased(reason, (System.nanoTime()-receivedAtNanos)/1e6)
    }
    val rotationDegrees = image.imageInfo.rotationDegrees

    override val frameId: String = UUID.randomUUID().toString().lowercase(Locale.US)
    override val source: TrafficSignInputSource = TrafficSignInputSource.LIVE_FRAME
    override val capturedAtUtc: Instant = Instant.now()
    override val capturedAtMonotonicNanos: Long = image.imageInfo.timestamp.coerceAtLeast(0L)
    override val widthPixels: Int = if (rotationDegrees == 90 || rotationDegrees == 270) image.height else image.width
    override val heightPixels: Int = if (rotationDegrees == 90 || rotationDegrees == 270) image.width else image.height
    val orientationKey = "rear:rotation:$rotationDegrees"
    val visualCalibration = savedVisualCalibration?.takeIf { it.compatible(widthPixels, heightPixels, orientationKey) }

    private val pathCaptureSeconds = capturedAtUtc.toEpochMilli() / 1000.0 -
        if (pathClockKnown) (android.os.SystemClock.elapsedRealtimeNanos() - image.imageInfo.timestamp) / 1e9 else 0.0

    // Keep collection on the camera clock; receipt and inference time are independent.
    val collectionCaptureAtUtc: Instant? = if (pathClockKnown &&
        capturedAtUtc.toEpochMilli()/1000.0 - pathCaptureSeconds in 0.0..1.5)
        Instant.ofEpochSecond(kotlin.math.floor(pathCaptureSeconds).toLong(),
            ((pathCaptureSeconds-kotlin.math.floor(pathCaptureSeconds))*1_000_000_000).toLong()) else null

    var preparedRoadPath: RoadPathPreparedFrame? = null
    var roadPathPreparationFailure: String? = null
    var roadPathInferenceStartedNanos: Long? = null
    var recognitionInputMode = "full_frame_letterbox_1024"
    var roadsideSignDecisions: List<RoadsideSignDecision> = emptyList()
    var roadsideSignProcessingMs: Double? = null
    // Set once before D4 and reused by the post-inference filter; never resample newer geometry.
    var roadsideGuidance: RoadsideSignGuidance? = null
    var roadsideGeometrySnapshot: RoadsideSignGeometry? = null
    var detectorRegion: NormalizedTrafficSignBoundingBox? = null

    fun roadsideFilterFrame(scopeID: String, roadContextReliable: Boolean = false) = RoadsideSignFrame(
        scopeID, roadsideCaptureScope,
        capturedAtMonotonicNanos.div(1e9).takeIf { collectionCaptureAtUtc != null },
        widthPixels, heightPixels, rotationDegrees, savedVisualCalibration?.revision,
        drivingCountryCode?.trim()?.uppercase(Locale.ROOT) in setOf("GB", "GBR", "UK"), roadContextReliable)

    fun roadPathFrame(): RoadPathCameraFrame? {
        check(!imageLease.isClosed) { "Road geometry must be copied before closing camera pixels" }
        val start = System.nanoTime()
        if (!pathCaptureSeconds.isFinite()) return null
        val values = FloatArray(9).also(image.imageInfo.sensorToBufferTransformMatrix::getValues)
        val geometry = LaneImageGeometry(image.width, image.height, rotationDegrees, values.map(Float::toDouble))
        val scale = minOf(384.0 / geometry.uprightWidth, 216.0 / geometry.uprightHeight, 1.0)
        val width = (geometry.uprightWidth * scale).toInt().coerceAtLeast(1)
        val height = (geometry.uprightHeight * scale).toInt().coerceAtLeast(1)
        val bytes = ByteArray(width * height)
        val plane = image.planes.firstOrNull() ?: return null
        LaneLumaSampler.copyUpright(plane.buffer, plane.rowStride, plane.pixelStride, geometry, bytes, width, height)
        return RoadPathCameraFrame(bytes, width, height, pathCaptureSeconds,
            "$pathCameraGeneration:${image.width}x${image.height}:$rotationDegrees:${values.joinToString()}",
            pathIntrinsics?.calibration(image), pathClockKnown, (System.nanoTime() - start) / 1e6, start,
            image.width, image.height, rotationDegrees, values.map(Float::toDouble),
            sourceTimestampSeconds = image.imageInfo.timestamp / 1e9,
            visualCalibration = visualCalibration, orientationKey = orientationKey)
    }

    fun <T> withOrientedBitmap(rotationBuffer: AndroidTrafficSignBitmapRotation, consume: (Bitmap) -> T): T {
        check(!released.get()) { "Camera frame was already released" }
        // toBitmap makes independent ARGB pixels. CameraX KEEP_ONLY_LATEST cannot
        // deliver another lane exposure until this proxy closes; inference needs only bitmap.
        val sourceBitmap = imageLease.copyAndClose { image.toBitmap() }
        try {
            return consume(rotationBuffer.orient(sourceBitmap, rotationDegrees))
        } finally {
            sourceBitmap.recycle()
        }
    }

    override fun release() {
        if (released.compareAndSet(false, true)) imageLease.close("frame_released")
    }
}

internal data class AndroidYoloProposal(
    val score: Float,
    val box: NormalizedTrafficSignBoundingBox,
)

/** Decodes normalized LiteRT xywh boxes for channel 0 (`sign`); `plate` and `face` are out of scope. */
internal object AndroidYoloSignDecoder {
    const val OUTPUT_CHANNELS = 7
    const val OUTPUT_ELEMENTS = 21_504
    const val SIGN_SCORE_CHANNEL = 4

    fun decode(
        output: FloatArray,
        sourceWidth: Int,
        sourceHeight: Int,
        inputSize: Int,
        minimumScore: Double,
        maximumProposals: Int = 12,
        nmsIou: Double = 0.45,
    ): List<AndroidYoloProposal> {
        require(output.size == OUTPUT_CHANNELS * OUTPUT_ELEMENTS)
        require(sourceWidth > 0 && sourceHeight > 0 && inputSize > 0)
        val scale = min(inputSize.toDouble() / sourceWidth, inputSize.toDouble() / sourceHeight)
        val scaledWidth = sourceWidth * scale
        val scaledHeight = sourceHeight * scale
        val padX = (inputSize - scaledWidth) / 2.0
        val padY = (inputSize - scaledHeight) / 2.0
        val proposals = buildList {
            for (index in 0 until OUTPUT_ELEMENTS) {
                val score = output[SIGN_SCORE_CHANNEL * OUTPUT_ELEMENTS + index]
                if (!score.isFinite() || score < minimumScore) continue
                // The pinned Ultralytics LiteRT export normalizes xywh by its input dimensions.
                // Restore input pixels before removing letterbox padding and scaling to the source.
                val centerX = output[index].toDouble() * inputSize
                val centerY = output[OUTPUT_ELEMENTS + index].toDouble() * inputSize
                val width = output[2 * OUTPUT_ELEMENTS + index].toDouble() * inputSize
                val height = output[3 * OUTPUT_ELEMENTS + index].toDouble() * inputSize
                if (!centerX.isFinite() || !centerY.isFinite() || !width.isFinite() || !height.isFinite() ||
                    width <= 0.0 || height <= 0.0
                ) continue
                val left = ((centerX - width / 2.0 - padX) / scale).coerceIn(0.0, sourceWidth.toDouble())
                val top = ((centerY - height / 2.0 - padY) / scale).coerceIn(0.0, sourceHeight.toDouble())
                val right = ((centerX + width / 2.0 - padX) / scale).coerceIn(0.0, sourceWidth.toDouble())
                val bottom = ((centerY + height / 2.0 - padY) / scale).coerceIn(0.0, sourceHeight.toDouble())
                if (right <= left || bottom <= top) continue
                add(
                    AndroidYoloProposal(
                        score = score,
                        box = NormalizedTrafficSignBoundingBox(
                            x = left / sourceWidth,
                            y = top / sourceHeight,
                            width = (right - left) / sourceWidth,
                            height = (bottom - top) / sourceHeight,
                        ),
                    ),
                )
            }
        }.sortedByDescending(AndroidYoloProposal::score)

        return merge(proposals, maximumProposals, nmsIou)
    }

    fun merge(proposals: List<AndroidYoloProposal>, maximumProposals: Int = 36, nmsIou: Double = .45): List<AndroidYoloProposal> {
        val retained = mutableListOf<AndroidYoloProposal>()
        for (proposal in proposals.sortedByDescending(AndroidYoloProposal::score)) {
            if (retained.none { it.box.intersectionOverUnion(proposal.box) > nmsIou }) {
                retained += proposal
                if (retained.size == maximumProposals) break
            }
        }
        return retained
    }
}

internal fun primaryDetection(detections: List<TrafficSignDetection>): TrafficSignDetection? =
    detections.filter { it.candidate.numericSupplementarySpeed() != null }.maxByOrNull { it.candidate.rawScore }
    ?: detections.filter { it.candidate.normalizedPrimarySemantic().kind !in setOf(TrafficSignSemanticKind.UNKNOWN, TrafficSignSemanticKind.NON_SPEED_RESTRICTION_END) }
    .maxByOrNull { it.candidate.rawScore }
    ?: detections.maxByOrNull { it.candidate.rawScore }

internal data class AndroidTrafficSignInferenceResult(
    val detections: List<TrafficSignDetection>,
    val detectorProposalCount: Int,
    val detectorTopScore: Double?,
    val classifierInvocationCount: Int,
    val lowBandExitChecks: Int,
    val lowBandExitRejects: Int,
    val classifiedDetectionCount: Int,
    val classifierTopScore: Double?,
    val inferenceMs: Double,
    val detectorRawSignTopScore: Double?,
    val detectorRawGlobalTopScore: Double?,
    val detectorRawSignScoresAboveThreshold: Int,
    val sourceWidthPixels: Int,
    val sourceHeightPixels: Int,
    val sourceLumaMean: Double?,
    val executionBackend: String,
    val accelerationFallbackReason: String?,
    val detectorPreprocessingMs: Double,
    val detectorInferenceMs: Double,
    val classifierInferenceMs: Double,
)

internal class AndroidLiteRtTrafficSignInferenceEngine(
    private val verifiedPack: AndroidTrafficSignVerifiedPack,
    // CPU mode is a fixture-parity test control, not a user setting.
    private val allowGpu: Boolean = true,
    // Keep the production precision until device fixture and preview benchmarks approve a change.
    val gpuPrecisionLossAllowed: Boolean = true,
    private val useTwoDetectorWindows: Boolean = verifiedPack.d4DetectorThreshold != null,
    private val liveRightRoadsideOnly: Boolean = false,
) : AutoCloseable {
    private class InterpreterResources(val interpreter: Interpreter, private val delegate: GpuDelegate?) : AutoCloseable {
        override fun close() {
            try {
                interpreter.close()
            } finally {
                delegate?.close()
            }
        }
    }

    private data class GpuConfiguration(val options: GpuDelegateFactory.Options?, val unavailableReason: String?)

    private fun gpuConfiguration(precisionLossAllowed: Boolean): GpuConfiguration = if (!allowGpu) GpuConfiguration(null, null) else {
        try {
            CompatibilityList().use { compatibility ->
                if (compatibility.isDelegateSupportedOnThisDevice) {
                    GpuConfiguration(
                        compatibility.bestOptionsForThisDevice
                            .setPrecisionLossAllowed(precisionLossAllowed)
                            // Exhaustive OpenCL tuning can block in the Mali driver's
                            // profiling queue. Fast tuning avoids that startup path.
                            .setInferencePreference(GpuDelegateFactory.Options.INFERENCE_PREFERENCE_FAST_SINGLE_ANSWER),
                        null,
                    )
                } else GpuConfiguration(null, "GPU delegate is unsupported on this device")
            }
        } catch (failure: RuntimeException) {
            GpuConfiguration(null, "GPU compatibility check failed: ${failure.message ?: failure.javaClass.simpleName}")
        } catch (failure: LinkageError) {
            GpuConfiguration(null, "GPU runtime unavailable: ${failure.message ?: failure.javaClass.simpleName}")
        }
    }
    private val detector = createInterpreter(verifiedPack.detectorModel, "detector")
    private val classifier = try {
        createInterpreter(verifiedPack.classifierModel, "classifier")
    } catch (failure: Throwable) {
        detector.close()
        throw failure
    }
    private val detectorInput = directFloatBuffer(DETECTOR_SIZE * DETECTOR_SIZE * RGB_CHANNELS)
    private val detectorOutput = directFloatBuffer(AndroidYoloSignDecoder.OUTPUT_CHANNELS * AndroidYoloSignDecoder.OUTPUT_ELEMENTS)
    private val detectorOutputFloats = FloatArray(AndroidYoloSignDecoder.OUTPUT_CHANNELS * AndroidYoloSignDecoder.OUTPUT_ELEMENTS)
    private val usesS1 = verifiedPack.modelPack.classifier?.componentId == TrafficSignClassifierGeometry.S1_COMPONENT_ID
    private val classifierSize = verifiedPack.classifierArtifact.inputShape[1]
    private val classifierInput = directFloatBuffer(classifierSize * classifierSize * RGB_CHANNELS)
    private val classifierClassCount = verifiedPack.displayCatalog.classLabels.size
    private val classifierOutput = directFloatBuffer(classifierClassCount)
    private val detectorWindow = AndroidTrafficSignDetectorInput()
    // Borrowed until the next inference on this engine's owner thread.
    private val classifierImage = AndroidTrafficSignClassifierInput(classifierSize)
    private val detectorPixels = IntArray(DETECTOR_SIZE * DETECTOR_SIZE)
    private val classifierPixels = IntArray(classifierSize * classifierSize)
    private val townFaceBitmap = Bitmap.createBitmap(GermanTownSignFace.WIDTH, GermanTownSignFace.HEIGHT, Bitmap.Config.ARGB_8888)
    private val townFacePixels = IntArray(GermanTownSignFace.WIDTH * GermanTownSignFace.HEIGHT)
    val usesGermanD4 = verifiedPack.d4DetectorThreshold != null
    private val exitRescueBitmap = if (usesGermanD4) Bitmap.createBitmap(
        GermanTownSignFace.RESCUE_WIDTH, GermanTownSignFace.RESCUE_HEIGHT, Bitmap.Config.ARGB_8888
    ) else null
    private val exitRescuePixels = if (usesGermanD4) IntArray(GermanTownSignFace.RESCUE_WIDTH * GermanTownSignFace.RESCUE_HEIGHT) else null
    private val verifiesGermanTownFaces = verifiedPack.modelPack.countries == listOf("DE")
    private val cargoPlateReader = if (verifiesGermanTownFaces) GermanCargoPlate.Reader() else null
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    private val rgbTensorEncoder = TrafficSignRgbTensorEncoder()
    private val mappingsByClassId = verifiedPack.modelPack.classMapping.associateBy(TrafficSignClassMapping::classId)

    private fun createInterpreter(model: ByteBuffer, role: String): TrafficSignInferenceFallback<InterpreterResources> {
        // Float32 classifier artifacts retain float32 GPU arithmetic. The detector
        // keeps its independently selected precision and acceleration policy.
        val precisionLossAllowed = gpuPrecisionLossAllowed &&
            (role != "classifier" || verifiedPack.classifierArtifact.precision != TrafficSignPrecision.FLOAT32)
        val gpuConfiguration = gpuConfiguration(precisionLossAllowed)
        fun options() = Interpreter.Options().apply {
            setNumThreads(4)
            setUseXNNPACK(true)
        }
        return TrafficSignInferenceFallback(
            createCpu = { InterpreterResources(Interpreter(model.duplicate(), options()), null) },
            createAccelerated = gpuConfiguration.options?.let { gpuOptions ->
                {
                    val delegate = GpuDelegate(gpuOptions)
                    try {
                        InterpreterResources(Interpreter(model.duplicate(), options().addDelegate(delegate)), delegate)
                    } catch (failure: Throwable) {
                        delegate.close()
                        throw failure
                    }
                }
            },
            unavailableReason = gpuConfiguration.unavailableReason,
            onCpuFallback = { reason -> Log.w("YouSpeedTSR", "$role uses CPU fallback: $reason") },
        )
    }

    init {
        try {
            detector.run { resource ->
                val interpreter = resource.interpreter
                require(interpreter.getInputTensor(0).shape().contentEquals(intArrayOf(1, DETECTOR_SIZE, DETECTOR_SIZE, RGB_CHANNELS)))
                require(interpreter.getInputTensor(0).dataType() == DataType.FLOAT32)
                require(interpreter.getOutputTensor(0).shape().contentEquals(intArrayOf(1, 7, AndroidYoloSignDecoder.OUTPUT_ELEMENTS)))
                require(interpreter.getOutputTensor(0).dataType() == DataType.FLOAT32)
            }
            classifier.run { resource ->
                val interpreter = resource.interpreter
                require(interpreter.getInputTensor(0).shape().contentEquals(intArrayOf(1, classifierSize, classifierSize, RGB_CHANNELS)))
                require(interpreter.getInputTensor(0).dataType() == DataType.FLOAT32)
                require(interpreter.getOutputTensor(0).shape().contentEquals(intArrayOf(1, classifierClassCount)))
                require(interpreter.getOutputTensor(0).dataType() == DataType.FLOAT32)
            }
        } catch (failure: Throwable) {
            close()
            throw failure
        }
    }

    fun recognize(source: Bitmap): TrafficSignDetection? = primaryDetection(recognizeAll(source))

    val detectorUsesGpu: Boolean get() = detector.executionBackend == "gpu"

    fun recognizeAll(source: Bitmap): List<TrafficSignDetection> {
        return recognizeAllWithDiagnostics(source).detections
    }

    fun recognizeAllWithDiagnostics(
        source: Bitmap,
        roadside: TrafficSignDetectorWindow? = null,
    ): AndroidTrafficSignInferenceResult {
        val startedAtNanos = System.nanoTime()
        val windows = TrafficSignDetectorWindow.inferenceWindows(source.width,source.height,roadside,
            useTwoDetectorWindows,liveRightRoadsideOnly && usesGermanD4)
        val threshold = verifiedPack.d4DetectorThreshold ?: verifiedPack.modelPack.thresholds.unknown
        val allProposals = mutableListOf<AndroidYoloProposal>()
        var detectorPreprocessingMs = 0.0
        var detectorInferenceMs = 0.0
        var rawSignTopScore: Double? = null
        var rawGlobalTopScore: Double? = null
        var rawScoresAboveThreshold = 0
        for (window in windows) {
            val preparationStarted = System.nanoTime()
            if (window == null) detectorWindow.prepare(source) else detectorWindow.prepare(source, window)
            prepareDetectorInput(detectorWindow.bitmap)
            detectorPreprocessingMs += elapsedMs(preparationStarted)
            val detectorStarted = System.nanoTime()
            detector.run { resource ->
                detectorInput.rewind()
                detectorOutput.clear()
                resource.interpreter.run(detectorInput, detectorOutput)
            }
            detectorInferenceMs += elapsedMs(detectorStarted)
            detectorOutput.rewind()
            detectorOutput.asFloatBuffer().get(detectorOutputFloats)
            val decoded = AndroidYoloSignDecoder.decode(detectorOutputFloats,
                window?.width ?: source.width, window?.height ?: source.height, DETECTOR_SIZE, threshold)
            allProposals += decoded.map { proposal ->
                if (window == null) proposal else proposal.copy(box = window.sourceBox(proposal.box, source.width, source.height))
            }
            val raw = TrafficSignTensorDiagnostics.summarize(detectorOutputFloats,
                signOffset = AndroidYoloSignDecoder.SIGN_SCORE_CHANNEL * AndroidYoloSignDecoder.OUTPUT_ELEMENTS,
                signCount = AndroidYoloSignDecoder.OUTPUT_ELEMENTS, minimumScore = threshold)
            rawSignTopScore = listOfNotNull(rawSignTopScore, raw.signTopScore).maxOrNull()
            rawGlobalTopScore = listOfNotNull(rawGlobalTopScore, raw.globalTopScore).maxOrNull()
            rawScoresAboveThreshold += raw.signScoresAboveThreshold
        }
        val merged = AndroidYoloSignDecoder.merge(allProposals)
        val proposals = if (usesGermanD4) merged.filter {
            GermanTownTrialOperatingPoint.readable(it.box, source.width, source.height)
        } else merged
        val lumaMean = sourceLumaMean(source)

        val classified = proposals.map { proposal -> classify(source, proposal) }
        val primaryDetections = classified.mapNotNull(ClassificationResult::detection)
        val detections = cargoPlateReader?.attach(source, primaryDetections) ?: primaryDetections
        return AndroidTrafficSignInferenceResult(
            detections = detections,
            detectorProposalCount = proposals.size,
            detectorTopScore = proposals.maxOfOrNull { it.score.toDouble() },
            classifierInvocationCount = classified.count { it.inferenceMs != null },
            lowBandExitChecks = classified.count { it.exitFaceAccepted != null },
            lowBandExitRejects = classified.count { it.exitFaceAccepted == false },
            classifiedDetectionCount = detections.size,
            classifierTopScore = classified.mapNotNull { it.classifierScore }.maxOrNull(),
            inferenceMs = (System.nanoTime() - startedAtNanos).coerceAtLeast(0L) / 1_000_000.0,
            detectorRawSignTopScore = rawSignTopScore,
            detectorRawGlobalTopScore = rawGlobalTopScore,
            detectorRawSignScoresAboveThreshold = rawScoresAboveThreshold,
            sourceWidthPixels = source.width,
            sourceHeightPixels = source.height,
            sourceLumaMean = lumaMean,
            executionBackend = if (detector.executionBackend == classifier.executionBackend) detector.executionBackend else "mixed",
            accelerationFallbackReason = listOfNotNull(
                detector.accelerationFallbackReason?.let { "detector: $it" },
                classifier.accelerationFallbackReason?.let { "classifier: $it" },
            ).takeIf { it.isNotEmpty() }?.joinToString("; "),
            detectorPreprocessingMs = detectorPreprocessingMs,
            detectorInferenceMs = detectorInferenceMs,
            classifierInferenceMs = classified.sumOf { it.inferenceMs ?: 0.0 },
        )
    }

    private fun sourceLumaMean(source: Bitmap): Double? {
        val sampleStep = 32
        var sum = 0.0
        var count = 0
        var y = 0
        while (y < source.height) {
            var x = 0
            while (x < source.width) {
                val color = source.getPixel(x, y)
                sum += 0.299 * Color.red(color) + 0.587 * Color.green(color) + 0.114 * Color.blue(color)
                count += 1
                x += sampleStep
            }
            y += sampleStep
        }
        return count.takeIf { it > 0 }?.let { sum / it.toDouble() }
    }

    private fun prepareDetectorInput(source: Bitmap) {
        // The reusable recognition window already matches the model tensor.
        source.getPixels(detectorPixels, 0, DETECTOR_SIZE, 0, 0, DETECTOR_SIZE, DETECTOR_SIZE)
        writeRgbFloats(detectorInput, detectorPixels)
    }

    /** Runs the pinned classifier on an explicitly supplied crop; used for reproducible capability probes. */
    internal fun classifyCropForDiagnostic(source: Bitmap): TrafficSignDetection? = classify(
        source, AndroidYoloProposal(1f, NormalizedTrafficSignBoundingBox(0.0, 0.0, 1.0, 1.0)),
        minimumScore = 0.0, verifyTownFace = false,
    ).detection

    private data class ClassificationResult(
        val detection: TrafficSignDetection?,
        val classifierScore: Double?,
        val inferenceMs: Double? = null,
        val exitFaceAccepted: Boolean? = null,
    )

    private fun classify(
        source: Bitmap,
        proposal: AndroidYoloProposal,
        minimumScore: Double = verifiedPack.modelPack.thresholds.unknown,
        verifyTownFace: Boolean = true,
    ): ClassificationResult {
        val box = proposal.box
        val crop = TrafficSignClassifierGeometry.from(box, source.width, source.height, usesS1)
            ?: return ClassificationResult(null, null)

        // In this band only a verified exit can survive. Check the tight source region
        // before running the crop classifier, then reuse its positive result below.
        val exitFaceAccepted = if (usesGermanD4 && verifyTownFace && verifiesGermanTownFaces &&
            GermanTownTrialOperatingPoint.requiresExitFaceFirst(proposal.score.toDouble())) {
            matchesTownFace(source, box, townExit = true) || recoverTownExit(source, box)
        } else null
        if (exitFaceAccepted == false) return ClassificationResult(null, null, exitFaceAccepted = false)

        classifierImage.prepare(source, crop)
        classifierImage.bitmap.getPixels(
            classifierPixels,
            0,
            classifierSize,
            0,
            0,
            classifierSize,
            classifierSize,
        )
        writeRgbFloats(classifierInput, classifierPixels)
        val classifierStartedAtNanos = System.nanoTime()
        classifier.run { resource ->
            classifierInput.rewind()
            classifierOutput.clear()
            resource.interpreter.run(classifierInput, classifierOutput)
        }
        val classifierInferenceMs = elapsedMs(classifierStartedAtNanos)
        classifierOutput.rewind()
        val scores = classifierOutput.asFloatBuffer()
        var bestIndex = -1
        var bestScore = Float.NEGATIVE_INFINITY
        for (index in 0 until classifierClassCount) {
            val score = scores.get(index)
            if (score.isFinite() && score > bestScore) {
                bestIndex = index
                bestScore = score
            }
        }
        if (bestIndex < 0) return ClassificationResult(null, null, classifierInferenceMs, exitFaceAccepted)
        val classId = verifiedPack.displayCatalog.classId(bestIndex)
        if (bestScore < minimumScore || (usesGermanD4 && verifyTownFace &&
                !GermanTownTrialOperatingPoint.admit(proposal.score.toDouble(), classId, bestScore.toDouble()))) {
            return ClassificationResult(null, bestScore.toDouble(), classifierInferenceMs, exitFaceAccepted)
        }
        if (exitFaceAccepted == null && verifyTownFace && verifiesGermanTownFaces && (classId == "city:start" || classId == "city:end") &&
            !matchesTownFace(source, box, townExit = classId == "city:end")) {
            val canRecover = usesGermanD4 && classId == "city:end" &&
                bestScore >= GermanTownTrialOperatingPoint.EXIT_CLASSIFIER_FLOOR
            if (!canRecover || !recoverTownExit(source, box)) {
                return ClassificationResult(null, bestScore.toDouble(), classifierInferenceMs)
            }
        }
        val mapping = mappingsByClassId[classId]
        val combinedScore = min(proposal.score.toDouble(), bestScore.toDouble())
        val detection = TrafficSignDetection(
            candidate = TrafficSignCandidate(
                rawClassId = classId,
                rawLabel = mapping?.label ?: classId,
                semantic = mapping?.semantic ?: TrafficSignSemantic(TrafficSignSemanticKind.UNKNOWN),
                rawScore = combinedScore,
                calibratedConfidence = null,
                boundingBox = box,
                proposalRawScore = proposal.score.toDouble(),
                proposalCalibratedConfidence = null,
                classifierRawScore = bestScore.toDouble(),
                classifierCalibratedConfidence = null,
                conditionState = TrafficSignConditionState.NONE,
                restrictions = emptyList(),
            ),
            cropQuality = box.area,
        )
        return ClassificationResult(
            detection = detection,
            classifierScore = bestScore.toDouble(),
            inferenceMs = classifierInferenceMs,
            exitFaceAccepted = exitFaceAccepted,
        )
    }

    internal fun matchesTownFace(source: Bitmap, box: NormalizedTrafficSignBoundingBox, townExit: Boolean): Boolean {
        sampleTownFace(source, box, townFaceBitmap, townFacePixels)
        return GermanTownSignFace.accepts(townFacePixels, box.width * source.width, box.height * source.height, townExit)
    }

    private fun recoverTownExit(source: Bitmap, box: NormalizedTrafficSignBoundingBox): Boolean {
        val bitmap = checkNotNull(exitRescueBitmap)
        val pixels = checkNotNull(exitRescuePixels)
        sampleTownFace(source, box, bitmap, pixels)
        return GermanTownSignFace.recoverExit(pixels)
    }

    private fun sampleTownFace(source: Bitmap, box: NormalizedTrafficSignBoundingBox, target: Bitmap, pixels: IntArray) {
        val matrix = android.graphics.Matrix().apply {
            setRectToRect(
                RectF(
                    (box.x * source.width).toFloat(), (box.y * source.height).toFloat(),
                    ((box.x + box.width) * source.width).toFloat(), ((box.y + box.height) * source.height).toFloat(),
                ),
                RectF(0f, 0f, target.width.toFloat(), target.height.toFloat()),
                android.graphics.Matrix.ScaleToFit.FILL,
            )
        }
        Canvas(target).apply {
            drawColor(Color.BLACK)
            drawBitmap(source, matrix, paint)
        }
        target.getPixels(pixels, 0, target.width, 0, 0, target.width, target.height)
    }

    override fun close() {
        detector.close()
        classifier.close()
        detectorWindow.close()
        classifierImage.close()
        townFaceBitmap.recycle()
        exitRescueBitmap?.recycle()
        cargoPlateReader?.close()
    }

    private fun writeRgbFloats(buffer: ByteBuffer, pixels: IntArray) {
        rgbTensorEncoder.write(buffer, pixels)
    }

    private fun directFloatBuffer(elementCount: Int): ByteBuffer =
        ByteBuffer.allocateDirect(elementCount * Float.SIZE_BYTES).order(ByteOrder.nativeOrder())

    private fun elapsedMs(startedAtNanos: Long): Double =
        (System.nanoTime() - startedAtNanos).coerceAtLeast(0L) / 1_000_000.0

    private companion object {
        const val DETECTOR_SIZE = 1024
        const val RGB_CHANNELS = 3
    }
}

internal class AndroidLiteRtTrafficSignBackend(
    verifiedPack: AndroidTrafficSignVerifiedPack,
    private val thermalState: () -> String?,
    private val roadPreviewContext: Context? = null,
    private val roadPreviewScope: () -> Long? = { null },
    private val publishRoadPreview: (IntelRoadPreviewFrame) -> Unit = {},
    private val roadsideGeometryProvider: () -> RoadsideSignGeometry? = { null },
    private val cropRequested: (List<String>) -> Boolean = { false },
) : TrafficSignRecognitionBackend<CameraXTrafficSignFrame>, AutoCloseable {
    private val closed = AtomicBoolean(false)
    private val modelPack = verifiedPack.modelPack
    private val supplementaryPictogramClassIds = verifiedPack.displayCatalog.classLabels.filter {
        verifiedPack.displayCatalog.pictogram(it)?.imagePath != null
    }.toSet()
    private val cropFrameOutstanding = AtomicBoolean(false)
    private val executor: ExecutorService = Executors.newSingleThreadExecutor()
    // GPU delegates require initialization, every invocation and disposal on one thread.
    // Construction already runs on the camera's startup executor, so waiting here cannot
    // block camera delivery or the UI thread.
    private val engine = try {
        executor.submit<AndroidLiteRtTrafficSignInferenceEngine> {
            AndroidLiteRtTrafficSignInferenceEngine(verifiedPack, useTwoDetectorWindows = false, liveRightRoadsideOnly = true)
        }.get()
    } catch (failure: Exception) {
        executor.shutdown()
        throw (failure.cause ?: failure)
    }
    private val rotationBuffer = AndroidTrafficSignBitmapRotation()
    private val centerMarkingTracker = IntelCenterMarkingTracker()
    private val roadDetector = lazy {
        roadPreviewContext?.let { context ->
            runCatching { IntelRoadDetector(context.assets) }.onFailure { failure ->
                android.util.Log.w("IntelRoad", "Road mask model unavailable", failure)
            }.getOrNull()
        }
    }

    override fun recognize(
        frame: CameraXTrafficSignFrame,
        completion: (TrafficSignBackendResult) -> Unit,
    ) = recognize(frame, {}, completion)

    override fun recognize(
        frame: CameraXTrafficSignFrame,
        beforeInference: () -> Unit,
        completion: (TrafficSignBackendResult) -> Unit,
    ) {
        val queuedAtNanos = System.nanoTime()
        if (closed.get()) {
            completion(TrafficSignBackendResult.Unavailable("Android LiteRT TSR backend is closed", thermalState()))
            return
        }
        executor.execute {
            val workerStartedAtNanos = System.nanoTime()
            beforeInference()
            frame.roadPathInferenceStartedNanos = System.nanoTime()
            val conversionStartedAtNanos = System.nanoTime()
            var delivered = false
            runCatching {
                frame.withOrientedBitmap(rotationBuffer) { bitmap ->
                    val conversionMs = (System.nanoTime() - conversionStartedAtNanos) / 1_000_000.0
                    // Proposals are projected back onto the upright source before OCR or collection.
                    val (analysisWidth, analysisHeight) = TrafficSignDetectorGeometry.fullHDSize(bitmap.width, bitmap.height)
                    val analysisBitmap = if (analysisWidth == bitmap.width && analysisHeight == bitmap.height) {
                        bitmap
                    } else {
                        Bitmap.createScaledBitmap(bitmap, analysisWidth, analysisHeight, true)
                    }
                    val roadside = if (engine.usesGermanD4) {
                        val input = frame.roadsideFilterFrame(frame.roadsideCaptureScope ?: "no-session")
                        val priorRoad = roadsideGeometryProvider()
                        frame.roadsideGeometrySnapshot = priorRoad
                        frame.roadsideGuidance = RoadsideSignGuidance.resolve(input, frame.visualCalibration, priorRoad)
                        // Invalid/missing geometry keeps one lower-right crop, never a full-frame or second pass.
                        TrafficSignDetectorWindow.rightRoadside(analysisWidth,analysisHeight,frame.roadsideGuidance)
                    } else null
                    if (roadside != null) {
                        frame.recognitionInputMode = when(frame.roadsideGuidance?.source) {
                            null -> "right_default_guidance_unavailable_1024"
                            "default" -> "right_default_window_1024"
                            else -> "right_guided_window_letterbox_1024"
                        }
                        frame.detectorRegion = roadside.sourceBox(NormalizedTrafficSignBoundingBox(0.0, 0.0, 1.0, 1.0),
                            analysisWidth, analysisHeight)
                    }
                    val inference = try {
                        engine.recognizeAllWithDiagnostics(analysisBitmap, roadside)
                    } finally {
                        if (analysisBitmap !== bitmap) analysisBitmap.recycle()
                    }
                    val signsReadyAt = android.os.SystemClock.elapsedRealtimeNanos()
                    detectRoad(frame, bitmap, signsReadyAt, inference.classifierInvocationCount)
                    val detections = inference.detections
                    val hasQualifiedOrdinarySpeed = detections.any { detection ->
                        val candidate = detection.candidate
                        candidate.normalizedPrimarySemantic().kind == TrafficSignSemanticKind.MAXIMUM_SPEED &&
                            candidate.isQualifiedObservation(modelPack.calibration.runtimeOutput,
                                modelPack.thresholds.unknown,
                                modelPack.classFor(candidate.rawClassId)?.threshold ?: 0.0)
                    }
                    // A competing zone-panel read must not delay an ordinary
                    // numeric sign. Zone-only frames still require native proof.
                    val verifiedZones = detections.withIndex().filter {
                        !hasQualifiedOrdinarySpeed && it.value.candidate.semantic.kind == TrafficSignSemanticKind.ZONE_START
                    }.sortedByDescending { it.value.candidate.rawScore }.take(2).filter {
                        AndroidTrafficSignSupplementaryOCR.verifiesZone(bitmap, it.value.candidate)
                    }.map { it.index }.toSet()
                    val primary = primaryDetection(detections)
                    val result = TrafficSignBackendResult.Recognition(
                        detection = primary,
                        supplementaryTextRecognition = AndroidTrafficSignSupplementaryOCR.fromBitmap(bitmap),
                        supplementaryImageWidth = bitmap.width,
                        supplementaryImageHeight = bitmap.height,
                        supplementaryPictogramClassIds = supplementaryPictogramClassIds,
                        collectionCaptureAtUtc = frame.collectionCaptureAtUtc,
                        collectionFrame = if (detections.isNotEmpty() && cropRequested(detections.map { it.candidate.rawClassId }) && cropFrameOutstanding.compareAndSet(false, true)) {
                            try {
                                val owned = checkNotNull(bitmap.copy(Bitmap.Config.ARGB_8888, false))
                                owned.setHasAlpha(false)
                                SignCollectionFrame(frame.frameId, owned) { cropFrameOutstanding.set(false) }
                            } catch (_: Exception) { cropFrameOutstanding.set(false); null }
                        } else null,
                        displayDetections = detections,
                        verifiedZoneIndices = verifiedZones,
                        detectorRegion = frame.detectorRegion,
                        detectorScopeID = "${frame.roadsideCaptureScope}:${frame.widthPixels}x${frame.heightPixels}:${frame.rotationDegrees}:${frame.savedVisualCalibration?.revision ?: "default"}",
                        thermalState = thermalState(),
                        strongPassGeometry = false,
                        diagnostics = TrafficSignInferenceDiagnostics(
                            inferenceMs = inference.inferenceMs,
                            detectorProposalCount = inference.detectorProposalCount,
                            detectorTopScore = inference.detectorTopScore,
                            classifierInvocationCount = inference.classifierInvocationCount,
                            classifiedDetectionCount = inference.classifiedDetectionCount,
                            classifierTopScore = inference.classifierTopScore,
                            primaryClassId = primary?.candidate?.rawClassId,
                            primaryScore = primary?.candidate?.rawScore,
                            detectorRawSignTopScore = inference.detectorRawSignTopScore,
                            detectorRawGlobalTopScore = inference.detectorRawGlobalTopScore,
                            detectorRawSignScoresAboveThreshold = inference.detectorRawSignScoresAboveThreshold,
                            sourceWidthPixels = inference.sourceWidthPixels,
                            sourceHeightPixels = inference.sourceHeightPixels,
                            sourceLumaMean = inference.sourceLumaMean,
                            executionBackend = inference.executionBackend,
                            accelerationFallbackReason = inference.accelerationFallbackReason,
                            detectorPreprocessingMs = inference.detectorPreprocessingMs,
                            detectorInferenceMs = inference.detectorInferenceMs,
                            classifierInferenceMs = inference.classifierInferenceMs,
                            backendQueueWaitMs = (workerStartedAtNanos - queuedAtNanos) / 1_000_000.0,
                            frameConversionMs = conversionMs,
                            cameraReceiptToResultMs = (System.nanoTime() - frame.receivedAtNanos) / 1_000_000.0,
                        ),
                    )
                    // Fusion may request a native crop synchronously. Keep these pixels alive until
                    // completion returns; OCR then owns its independent sub-bitmap on its worker.
                    delivered = true
                    completion(result)
                }
            }.onFailure { failure ->
                if (!delivered) completion(TrafficSignBackendResult.Unavailable(
                    reason = failure.message?.takeIf(String::isNotBlank) ?: failure.javaClass.simpleName,
                    thermalState = thermalState(),
                ))
            }
        }
    }

    private fun detectRoad(frame: CameraXTrafficSignFrame, bitmap: Bitmap, signsReadyAt: Long, classifierCalls: Int) {
        val scope = roadPreviewScope() ?: return
        if (closed.get()) return
        val path = frame.preparedRoadPath?.frame
        val rotated = frame.rotationDegrees == 90 || frame.rotationDegrees == 270
        val geometry = path?.let { LaneImageGeometry(it.rawWidth, it.rawHeight, it.rotationDegrees, it.sensorToBuffer) }
            ?: LaneImageGeometry(if (rotated) frame.heightPixels else frame.widthPixels,
                if (rotated) frame.widthPixels else frame.heightPixels, frame.rotationDegrees, emptyList())
        val captured = frame.capturedAtMonotonicNanos
        val signMs = (signsReadyAt - captured) / 1e6
        fun publish(outcome: String, overlay: IntelRoadOverlay? = null) {
            if (closed.get() || roadPreviewScope() != scope) return
            val completed = android.os.SystemClock.elapsedRealtimeNanos()
            val marks = if (overlay != null) centerMarkingTracker.update(overlay.centerMarkings,
                captured / 1e9, "$scope:${frame.widthPixels}x${frame.heightPixels}:${frame.rotationDegrees}:${frame.visualCalibration?.revision}")
                else { centerMarkingTracker.reset(); emptyList() }
            publishRoadPreview(IntelRoadPreviewFrame(overlay?.outline, geometry, scope, captured,
                centerMarkings = marks, calibrationRevision = frame.visualCalibration?.revision,
                completedAtNanos = completed, outcome = outcome))
        }
        if ((thermalState()?.toIntOrNull() ?: PowerManager.THERMAL_STATUS_NONE) >= PowerManager.THERMAL_STATUS_SEVERE) {
            publish("thermal_paused"); return
        }
        if (path?.clockKnown != true) { publish("capture_clock_unavailable"); return }
        if (signsReadyAt - captured !in 0L..IntelRoadDetector.BUDGET_NANOS) {
            publish("signs_exceeded_budget")
            android.util.Log.d("IntelRoad", "outcome=signs_exceeded_budget sign_ms=$signMs classifier_calls=$classifierCalls")
            return
        }
        runCatching {
            val detector = roadDetector.value
            if (detector == null) { publish("model_unavailable"); return }
            val overlay = detector.overlay(bitmap, frame.visualCalibration)
            val elapsed = android.os.SystemClock.elapsedRealtimeNanos() - captured
            val withinBudget = elapsed in 0L..IntelRoadDetector.BUDGET_NANOS
            android.util.Log.d("IntelRoad", "within_budget=$withinBudget sign_ms=$signMs both_ms=${elapsed / 1e6} classifier_calls=$classifierCalls")
            publish(if (!withinBudget) "budget_exceeded" else if (overlay == null) "no_road" else "observed",
                overlay.takeIf { withinBudget })
        }.onFailure {
            publish("inference_failed")
            android.util.Log.w("IntelRoad", "Road mask inference failed", it)
        }
    }

    override fun close() {
        if (!closed.compareAndSet(false, true)) return
        executor.execute {
            try {
                if (roadDetector.isInitialized()) roadDetector.value?.close()
            } finally {
                try { engine.close() } finally { rotationBuffer.close() }
            }
        }
        executor.shutdown()
    }
}

/** Binds the rear CameraX stream to the verified LiteRT pack and the existing M7 controller lane. */
internal class AndroidTrafficSignCameraRuntime(
    private val context: Context,
    private val lifecycleOwner: LifecycleOwner,
    private val controller: ConsumerSessionController,
    private val onStateChanged: (TrafficSignCameraRuntimeState, String) -> Unit,
    private val onModelPackLoaded: (AndroidTrafficSignVerifiedPack) -> Unit = {},
) : AutoCloseable {
    private val mainExecutor = ContextCompat.getMainExecutor(context)
    private val cameraExecutor = Executors.newSingleThreadExecutor()
    private val startupExecutor = Executors.newSingleThreadExecutor()
    private val generation = AtomicLong(0L)
    private val closed = AtomicBoolean(false)
    private val cameraResourcesReleased = AtomicBoolean(false)
    private val cameraReleaseCallbacks = mutableListOf<() -> Unit>()
    private var cameraProvider: ProcessCameraProvider? = null
    private var boundCamera: androidx.camera.core.Camera? = null
    @Volatile private var expectedAnalysisRotation: Int? = null
    @Volatile private var analysisOrientationEpoch = 0L
    private var imageAnalysis: ImageAnalysis? = null
    private var analyzerAttached = false
    private var lastCalibrationPreviewNanos = 0L
    private var lastLaneGeometryNanos = 0L
    @Volatile private var firstAnalysisFramePending = true
    private val calibrationRotation = AndroidTrafficSignBitmapRotation()
    private val analysisCadence = CameraAnalysisCadenceWindow()
    private var imageCapture: ImageCapture? = null
    private var manualPhotoOutputUnavailable = false
    private var videoCapture: VideoCapture<Recorder>? = null
    private var preview: Preview? = null
    private var previewSurfaceProvider: Preview.SurfaceProvider? = null
    private var modelLoading = false
    private var recognitionRuntimeSerial = 0L
    private var recognitionUnavailable = false
    private var cameraBound = false
    private var cameraBindingInProgress = false
    private var boundGraphPlan: DriveCameraGraphPlan? = null
    private var videoRequested = false
    private var recordingStopRequested = false
    private var videoTerminallyStopped = false
    private var activeRecording: Recording? = null
    private var activeRecordingFile: File? = null
    private var backend: AndroidLiteRtTrafficSignBackend? = null
    @Volatile private var bridge: TrafficSignLiveRuntimeBridge<CameraXTrafficSignFrame>? = null
    @Volatile private var requestedModelCountryCode: String = controller.trafficSignModelCountryCode()
    @Volatile private var loadedModelCountryCode: String? = null
    @Volatile private var laneClockIsRealtime = false
    @Volatile private var pathIntrinsics: RoadPathCameraIntrinsics? = null
    private val laneRuntime = AndroidLaneDetectionRuntime(
        mainExecutor = mainExecutor,
        admission = {
            val thermal = context.getSystemService(PowerManager::class.java)?.currentThermalStatus
                ?: PowerManager.THERMAL_STATUS_NONE
            controller.laneAdmission(thermal >= PowerManager.THERMAL_STATUS_SEVERE)
        },
        clockIsRealtime = { laneClockIsRealtime },
        onResult = controller::onLaneDetectionResult,
        onDiagnostics = controller::onLaneDetectionDiagnostics,
        previewSession = controller.lanePreviewSession,
        roadFrameFactory = { image -> CameraXTrafficSignFrame(image, pathIntrinsics,
            laneClockIsRealtime, generation.get(), controller.visualRoadCalibration).roadPathFrame() },
        onRoadResult = controller::onLanePreviewPrepared,
    )

    // A hidden preview still supplies a surface. Removing the UI must never
    // suspend analysis or movie recording while CameraX waits for its surface.
    private val offscreenPreviewProvider = DrainingCameraPreviewProvider(mainExecutor) { failure ->
        onStateChanged(TrafficSignCameraRuntimeState.UNAVAILABLE,
            failure.message ?: ConsumerRuntimeText.REAR_CAMERA_UNAVAILABLE.text())
    }

    fun start() {
        if (closed.get()) return
        generation.incrementAndGet()
        onStateChanged(TrafficSignCameraRuntimeState.STARTING, ConsumerRuntimeText.CAMERA_MODEL_LOADING.text())
        refreshConfiguration()
    }

    fun setPreviewSurfaceProvider(provider: Preview.SurfaceProvider?) {
        previewSurfaceProvider = provider
        preview?.setSurfaceProvider(mainExecutor, provider ?: offscreenPreviewProvider)
    }

    /** Update the selected mount without unbinding the photo/recognition graph. */
    fun updateTargetRotation(rotation: Int) {
        if (closed.get()) return
        analysisOrientationEpoch++
        expectedAnalysisRotation = boundCamera?.cameraInfo?.getSensorRotationDegrees(rotation)
        // Discard buffered frames; the analyzer also checks each frame's actual
        // rotation before it can acquire the new recognition generation.
        imageAnalysis?.clearAnalyzer()
        analyzerAttached = false
        preview?.targetRotation = rotation
        imageAnalysis?.targetRotation = rotation
        imageCapture?.targetRotation = rotation
        // Button actions finalize an existing movie before changing this value.
        videoCapture?.targetRotation = rotation
        refreshAnalysisConsumer()
    }

    /** Module changes preserve the camera and any independently running movie. */
    fun refreshConfiguration() {
        if (closed.get()) return
        videoRequested = controller.isDashcamRecordingEnabled()
        if (!controller.isTrafficSignRecognitionRuntimeEnabled()) {
            bridge?.close()
            bridge = null
            backend?.close()
            backend = null
            recognitionUnavailable = false
        } else if (bridge == null && !modelLoading && !recognitionUnavailable) {
            loadRecognitionRuntime()
        }
        refreshAnalysisConsumer()
        bindCamera(generation.get())
        setDashcamRecordingEnabled(videoRequested)
    }

    /** Select the bundled model for the current route without rebinding CameraX. */
    fun selectModelPack(countryCode: String?, reason: String = "bundle_selection") {
        val selected = AndroidTrafficSignModelPackSelection.availableCountryCode(countryCode) ?: return
        mainExecutor.execute {
            if (closed.get()) return@execute
            if (requestedModelCountryCode == selected &&
                (modelLoading || recognitionUnavailable || !controller.isTrafficSignRecognitionRuntimeEnabled() ||
                    (loadedModelCountryCode == selected && bridge != null))
            ) return@execute
            requestedModelCountryCode = selected
            recognitionRuntimeSerial++
            modelLoading = false
            bridge?.close()
            bridge = null
            backend?.close()
            backend = null
            loadedModelCountryCode = null
            recognitionUnavailable = false
            refreshAnalysisConsumer()
            appendModelSwitchDiagnostic(selected, reason)
            if (controller.isTrafficSignRecognitionRuntimeEnabled()) loadRecognitionRuntime()
        }
    }

    private fun appendModelSwitchDiagnostic(countryCode: String, reason: String) {
        controller.onTrafficSignModelPackSwitchRequested(countryCode, reason)
    }

    /** Suspend delivery while recognition is disabled/loading without interrupting a movie. */
    private fun refreshAnalysisConsumer() {
        val analysis = imageAnalysis ?: return
        val needed = bridge != null || controller.isVisualCalibrationActive() || (controller.uiState.showDetectedLanes && controller.isDriveRecorderSessionActive())
        if (needed == analyzerAttached) return
        analyzerAttached = needed
        controller.onTrafficSignCameraAnalysisDiagnostic("consumer_changed", mapOf(
            "attached" to needed, "recognitionReady" to (bridge != null)))
        if (needed) {
            firstAnalysisFramePending = true
            val orientationEpoch = analysisOrientationEpoch
            analysis.setAnalyzer(cameraExecutor) { image ->
                val deliveredAt = System.nanoTime()
                analysisCadence.delivered(deliveredAt)
                controller.withCameraOrientation {
                    val current = bridge
                    if (firstAnalysisFramePending) {
                        firstAnalysisFramePending = false
                        controller.onTrafficSignCameraAnalysisDiagnostic("first_frame", mapOf(
                            "width" to image.width, "height" to image.height,
                            "rotation" to image.imageInfo.rotationDegrees, "expectedRotation" to expectedAnalysisRotation,
                            "orientationCurrent" to (orientationEpoch == analysisOrientationEpoch),
                            "recognitionReady" to (current != null)))
                    }
                    if (orientationEpoch != analysisOrientationEpoch ||
                        image.imageInfo.rotationDegrees != expectedAnalysisRotation) {
                        image.close(); analysisCadence.closed("orientation_discarded", (System.nanoTime()-deliveredAt)/1e6)
                    }
                    else {
                        val receivedAt = android.os.SystemClock.elapsedRealtimeNanos()
                        val previewScope = controller.lanePreviewSourceScope()
                        if (previewScope != null && receivedAt - lastLaneGeometryNanos >= 200_000_000L) {
                            lastLaneGeometryNanos = receivedAt
                            val matrix = FloatArray(9).also { image.imageInfo.sensorToBufferTransformMatrix.getValues(it) }
                            val thermal = context.getSystemService(PowerManager::class.java)?.currentThermalStatus
                                ?: PowerManager.THERMAL_STATUS_NONE
                            controller.onLanePreviewSource(LanePreviewSourceGeometry(previewScope,
                                LaneImageGeometry(image.width, image.height, image.imageInfo.rotationDegrees, matrix.map { it.toDouble() }),
                                receivedAt, thermal >= PowerManager.THERMAL_STATUS_SEVERE))
                        }
                        if (controller.isVisualCalibrationActive() && System.nanoTime() - lastCalibrationPreviewNanos >= 200_000_000L) {
                            lastCalibrationPreviewNanos = System.nanoTime()
                            runCatching {
                                val raw = image.toBitmap()
                                try {
                                    val upright = calibrationRotation.orient(raw, image.imageInfo.rotationDegrees)
                                    val scale = minOf(960.0 / upright.width, 540.0 / upright.height, 1.0)
                                    val display = Bitmap.createScaledBitmap(upright, maxOf(1, (upright.width * scale).toInt()),
                                        maxOf(1, (upright.height * scale).toInt()), true).let {
                                            if (it === raw || it === upright) it.copy(Bitmap.Config.ARGB_8888, false) else it
                                        }
                                    controller.onVisualCalibrationPreview(VisualRoadCalibrationPreview(display,
                                        upright.width, upright.height, "rear:rotation:${image.imageInfo.rotationDegrees}",
                                        android.os.SystemClock.elapsedRealtime()))
                                } finally { raw.recycle() }
                            }
                        }
                        // Copy admitted lane luminance before TSR takes ownership.
                        laneRuntime.submit(image)
                        if (current == null) {
                            image.close(); analysisCadence.closed("no_tsr_consumer", (System.nanoTime()-deliveredAt)/1e6)
                        } else {
                            analysisCadence.event("tsr_submitted")
                            val frame = CameraXTrafficSignFrame(image, pathIntrinsics, laneClockIsRealtime,
                                generation.get(), controller.visualRoadCalibration,
                                controller.trafficSignRoadsideCountryCode(),
                                roadsideCaptureScope = controller.lanePreviewSourceScope()?.toString()) { reason, _ ->
                                analysisCadence.closed(reason, (System.nanoTime()-deliveredAt)/1e6)
                            }
                            try { current.submitCameraFrame(frame) { reason -> analysisCadence.event("source_drop_$reason") } }
                            catch (failure: RuntimeException) { frame.release(); throw failure }
                        }
                    }
                }
                analysisCadence.reportIfDue(System.nanoTime())?.let { report ->
                    controller.onTrafficSignCameraAnalysisDiagnostic("cadence", report + ("lanes" to laneRuntime.cadenceDiagnostics()))
                }
            }
        } else analysis.clearAnalyzer()
    }

    private fun loadRecognitionRuntime() {
        val startGeneration = generation.get()
        val recognitionGeneration = controller.uiState.trafficSignGeneration
        val runtimeSerial = ++recognitionRuntimeSerial
        val countryCode = requestedModelCountryCode
        modelLoading = true
        startupExecutor.execute {
            val loaded = runCatching {
                val pack = AndroidTrafficSignModelPackLoader.load(context, countryCode)
                val runtimeBackend = AndroidLiteRtTrafficSignBackend(pack, ::currentThermalState,
                    roadPreviewContext = context, roadPreviewScope = controller::lanePreviewSourceScope,
                    publishRoadPreview = controller::publishRoadPreview,
                    roadsideGeometryProvider = controller::roadsideSignGeometry) { labels ->
                    controller.signCollection.wantsCropFrame(
                        pack.modelPack.countries.firstOrNull() ?: "unknown",
                        pack.manifestSHA256, pack.classifierArtifact.sha256, labels)
                }
                val roadsideFilter = RoadsideSignFilter()
                val runtimeBridge = try { TrafficSignLiveRuntimeBridge(
                    pathPreparer = { frame: CameraXTrafficSignFrame, preparation ->
                        val thermal = context.getSystemService(PowerManager::class.java)?.currentThermalStatus ?: PowerManager.THERMAL_STATUS_NONE
                        if (thermal >= PowerManager.THERMAL_STATUS_SEVERE) {
                            frame.roadPathPreparationFailure = "thermal_paused"
                            controller.roadPathSession.invalidateOverlay()
                        } else runCatching {
                            val input = frame.roadPathFrame()
                            if (input == null) {
                                frame.roadPathPreparationFailure = "frame_input_unavailable"
                                controller.roadPathSession.invalidateOverlay()
                            } else frame.preparedRoadPath = controller.roadPathSession.prepare(input, frame.frameId,
                                preparation.scope, publishIfCurrent = preparation.publishIfCurrent)
                        }.onFailure {
                            frame.roadPathPreparationFailure = "path_processing_failed"
                            controller.roadPathSession.invalidateOverlay()
                        }
                    },
                    pathInvalidated = controller.roadPathSession::invalidateOverlay,
                    roadsideEvaluator = { frame: CameraXTrafficSignFrame, diagnostic ->
                        val started = System.nanoTime()
                        val batch = diagnostic.batch
                        val road = batch.road
                        val reliable = road != null && road.scope == batch.scope && road.wayId != null && road.matchedStable &&
                            batch.capturedAtMs - road.capturedAtMs in 0.0..1500.0 &&
                            road.horizontalAccuracyM?.let { it.isFinite() && it in 0.0..20.0 } == true &&
                            road.courseAccuracyDeg?.let { it.isFinite() && it in 0.0..25.0 } == true &&
                            road.courseDeg?.isFinite() == true && road.localTangentDeg?.isFinite() == true
                        val input = frame.roadsideFilterFrame(batch.scope.toString(), reliable)
                        val candidates = batch.candidates.map { candidate ->
                            val track = diagnostic.tracks.firstOrNull { !it.associationAmbiguous && it.visibility == "observed" &&
                                it.samples.lastOrNull()?.frameId == batch.frameId && it.samples.lastOrNull()?.candidate?.candidateId == candidate.candidateId }
                            RoadsideSignObservation(candidate.candidateId, track?.trackId, candidate.rawClassId.orEmpty(),
                                candidate.box.x, candidate.box.y, candidate.box.width, candidate.box.height, candidate.recognitionEligible)
                        }
                        frame.roadsideSignDecisions = roadsideFilter.evaluate(input, frame.roadsideGeometrySnapshot, candidates, frame.roadsideGuidance)
                        frame.roadsideSignProcessingMs = (System.nanoTime() - started) / 1e6
                        frame.roadsideSignDecisions
                    },
                    pathEvaluator = { frame: CameraXTrafficSignFrame, diagnostic ->
                        val prepared = frame.preparedRoadPath
                        val result = if (prepared != null) controller.roadPathSession.evaluate(prepared, diagnostic, associateSigns = false) else
                            org.json.JSONObject().apply {
                                put("schemaVersion", 1); put("mode", "shadow"); put("frameId", frame.frameId)
                                put("reason", frame.roadPathPreparationFailure ?: "frame_not_prepared")
                                put("capturedAtSeconds", frame.capturedAtUtc.toEpochMilli() / 1000.0)
                                put("captureClockKnown", false); put("geometryId", "unavailable:${frame.widthPixels}x${frame.heightPixels}")
                                put("boundaries", org.json.JSONArray()); put("associations", org.json.JSONArray())
                            }.toString()
                        // Same worker's monotonic values demonstrate ordering; this is not UI render telemetry.
                        org.json.JSONObject(result).apply {
                            frame.roadPathInferenceStartedNanos?.let { put("inferenceStartedNanos", it) }
                            frame.visualCalibration?.let {
                                put("visualCalibration", org.json.JSONObject(it.encode()))
                            }
                            put("recognitionInputMode", frame.recognitionInputMode)
                            frame.detectorRegion?.let { put("detectorRegion", org.json.JSONObject(mapOf(
                                "x" to it.x, "y" to it.y, "width" to it.width, "height" to it.height))) }
                            frame.roadsideGuidance?.let { put("roadsideGuidance", org.json.JSONObject(mapOf(
                                "source" to it.source, "horizonY" to it.horizonY, "roadBottomY" to it.roadBottomY,
                                "leftAnchorX" to it.leftAnchorX, "rightAnchorX" to it.rightAnchorX,
                                "detectorTop" to it.detectorTop, "detectorBottom" to it.detectorBottom,
                                "detectorLeft" to it.detectorLeft, "detectorRight" to it.detectorRight))) }
                            put("signCoordinateSpace", "full_frame")
                            put("roadsideSignFilter", org.json.JSONObject().apply {
                                put("schemaVersion", 2)
                                put("processingMs", frame.roadsideSignProcessingMs)
                                put("decisions", org.json.JSONArray(frame.roadsideSignDecisions.map { org.json.JSONObject(it.diagnosticFields()) }))
                            })
                        }.toString()
                    },
                    controller = controller,
                    modelPack = pack.modelPack,
                    runtimeArtifact = pack.detectorArtifact,
                    backend = runtimeBackend,
                    conditionsSnapshot = ::analysisConditions,
                    onRuntimeUnavailable = { detail, failedGeneration -> mainExecutor.execute {
                        if (!closed.get() && generation.get() == startGeneration && recognitionRuntimeSerial == runtimeSerial) {
                            stopRecognitionAfterFailure(
                                "Speed-sign recognition stopped after three camera-processing errors in a row. " +
                                    "Turn recognition off and on to retry. $detail",
                                failedGeneration,
                            )
                        }
                    } },
                ) } catch (failure: Throwable) {
                    runtimeBackend.close()
                    throw failure
                }
                LoadedRuntime(pack, runtimeBackend, runtimeBridge)
            }
            mainExecutor.execute main@{
                if (closed.get() || generation.get() != startGeneration || recognitionRuntimeSerial != runtimeSerial) {
                    loaded.getOrNull()?.close()
                    return@main
                }
                modelLoading = false
                if (!controller.isTrafficSignRecognitionRuntimeEnabled()) {
                    loaded.getOrNull()?.close()
                    return@main
                }
                loaded.onFailure { failure ->
                    Log.w("YouSpeedTSR", "Recognition startup failed for $countryCode", failure)
                    if (controller.uiState.trafficSignGeneration != recognitionGeneration) loadRecognitionRuntime()
                    else stopRecognitionAfterFailure(failure.message?.takeIf(String::isNotBlank) ?: failure.javaClass.simpleName,
                        recognitionGeneration)
                }.onSuccess { runtime ->
                    runtime.pack?.let {
                        Log.i("YouSpeedTSR", "Loaded ${it.modelPack.packId}: " +
                            "${it.detectorArtifact.path}, ${it.classifierArtifact.path}")
                        loadedModelCountryCode = AndroidTrafficSignModelPackSelection.availableCountryCode(
                            it.modelPack.countries.firstOrNull()
                        )
                        onModelPackLoaded(it)
                    }
                    backend = runtime.backend
                    bridge = runtime.bridge
                    refreshAnalysisConsumer()
                    bindCamera(startGeneration)
                }
            }
        }
    }

    private fun stopRecognitionAfterFailure(detail: String, recognitionGeneration: Long) {
        if (controller.uiState.trafficSignGeneration != recognitionGeneration) {
            // The controller may reset its generation before another frame
            // reaches the orchestrator. Its terminal old scope must not make
            // the newly authorized scope permanently reject every frame.
            bridge?.close()
            bridge = null
            backend?.close()
            backend = null
            refreshAnalysisConsumer()
            recognitionUnavailable = false
            if (controller.isTrafficSignRecognitionRuntimeEnabled() && !modelLoading) loadRecognitionRuntime()
            return
        }
        recognitionUnavailable = true
        bridge?.close()
        bridge = null
        backend?.close()
        backend = null
        refreshAnalysisConsumer()
        controller.onTrafficSignRecognitionUnavailable(detail, recognitionGeneration)
    }

    @androidx.annotation.OptIn(ExperimentalCamera2Interop::class)
    private fun bindCamera(startGeneration: Long) {
        var graphPlan = DriveCameraGraphPlan.resolve(controller.isDriveRecorderSessionActive(),
            controller.isPhotoOutputRequested() || controller.isPanoramaxCaptureEnabled(), boundGraphPlan)
        if (manualPhotoOutputUnavailable && !controller.isPanoramaxCaptureEnabled())
            graphPlan = graphPlan.copy(photoOutput = false)
        if (cameraBindingInProgress || (cameraBound && graphPlan == boundGraphPlan)) return
        cameraBindingInProgress = true
        val providerFuture = ProcessCameraProvider.getInstance(context)
        providerFuture.addListener({
            if (closed.get() || generation.get() != startGeneration) {
                cameraBindingInProgress = false
                return@addListener
            }
            runCatching {
                val provider = providerFuture.get()
                val rotation = controller.uiState.manualOrientation.targetRotation
                val analysis = imageAnalysis ?: run {
                    val builder = ImageAnalysis.Builder()
                    configureInfinityFocus(builder)
                    builder
                        .setTargetRotation(rotation)
                        .setResolutionSelector(
                            ResolutionSelector.Builder()
                                .setAspectRatioStrategy(AspectRatioStrategy.RATIO_16_9_FALLBACK_AUTO_STRATEGY)
                                .setResolutionStrategy(
                                    ResolutionStrategy(
                                        Size(TrafficSignDetectorGeometry.FULL_HD_LONG_EDGE,
                                            TrafficSignDetectorGeometry.FULL_HD_SHORT_EDGE),
                                        ResolutionStrategy.FALLBACK_RULE_CLOSEST_HIGHER_THEN_LOWER,
                                    ),
                                )
                                .build(),
                        )
                        .setBackpressureStrategy(ImageAnalysis.STRATEGY_KEEP_ONLY_LATEST)
                        .build()
                }
                // Keep still/movie outputs optional, and retain them once bound
                // so consumer toggles do not interrupt independent analysis.
                var capture = if (graphPlan.photoOutput) imageCapture ?: run {
                    val builder = ImageCapture.Builder()
                    configureInfinityFocus(builder)
                    builder
                        .setTargetRotation(rotation)
                        .setResolutionSelector(
                            ResolutionSelector.Builder()
                                .setAspectRatioStrategy(AspectRatioStrategy.RATIO_4_3_FALLBACK_AUTO_STRATEGY)
                                .setResolutionStrategy(ResolutionStrategy.HIGHEST_AVAILABLE_STRATEGY)
                                .build(),
                        )
                        .setCaptureMode(ImageCapture.CAPTURE_MODE_MINIMIZE_LATENCY)
                        .build()
                } else null
                val video = if (graphPlan.movieOutput) videoCapture ?: run {
                    val builder = VideoCapture.Builder(Recorder.Builder().build())
                    configureInfinityFocus(builder)
                    builder.setTargetRotation(rotation).build()
                } else null
                // A repeating preview surface must exist even while the model
                // loads and no analyzer is attached yet. On the Moto G86 the
                // startup graph produced no recognition until recording added
                // a preview. The offscreen consumer starts the same stream
                // without requiring a displayed preview or a saved movie.
                val currentPreview = run {
                    val builder = Preview.Builder()
                    configureInfinityFocus(builder)
                    preview ?: builder.setTargetRotation(rotation).build().also {
                        it.setSurfaceProvider(mainExecutor, previewSurfaceProvider ?: offscreenPreviewProvider)
                    }
                }
                currentPreview.targetRotation = rotation
                analysis.targetRotation = rotation
                capture?.targetRotation = rotation
                video?.targetRotation = rotation
                val oldUseCases = listOfNotNull(preview, imageAnalysis, imageCapture, videoCapture)
                if (cameraBound) provider.unbind(*oldUseCases.toTypedArray())
                // Keep the still and movie consumers ahead of analysis in the
                // binding order so constrained devices reserve recorder outputs
                // before the optional recognition stream.
                val useCases = graphPlan.bindOrder<androidx.camera.core.UseCase>(currentPreview, analysis, capture, video)
                boundCamera = try {
                    provider.bindToLifecycle(lifecycleOwner, CameraSelector.DEFAULT_BACK_CAMERA, *useCases.toTypedArray())
                } catch (failure: Exception) {
                    // A dormant manual shutter is optional. A constrained camera must
                    // retain its movie/recognition streams if the extra still output
                    // is unsupported. Never change the graph in response to a tap.
                    val fallbackPlan = graphPlan.withoutOptionalManualPhoto(controller.isPanoramaxCaptureEnabled())
                        ?: throw failure
                    provider.unbind(*useCases.toTypedArray())
                    graphPlan = fallbackPlan
                    capture = null
                    manualPhotoOutputUnavailable = true
                    val fallback = graphPlan.bindOrder<androidx.camera.core.UseCase>(currentPreview, analysis, null, video)
                    provider.bindToLifecycle(lifecycleOwner, CameraSelector.DEFAULT_BACK_CAMERA, *fallback.toTypedArray())
                }
                expectedAnalysisRotation = boundCamera?.cameraInfo?.getSensorRotationDegrees(rotation)
                pathIntrinsics = runCatching {
                    val info = Camera2CameraInfo.from(boundCamera!!.cameraInfo)
                    RoadPathCameraIntrinsics.from { key -> info.getCameraCharacteristic(key) }
                }.getOrNull()
                laneClockIsRealtime = runCatching {
                    Camera2CameraInfo.from(boundCamera!!.cameraInfo).getCameraCharacteristic(CameraCharacteristics.SENSOR_INFO_TIMESTAMP_SOURCE) ==
                        CameraCharacteristics.SENSOR_INFO_TIMESTAMP_SOURCE_REALTIME
                }.getOrDefault(false)
                cameraProvider = provider
                imageAnalysis = analysis
                imageCapture = capture
                videoCapture = video
                preview = currentPreview
                boundGraphPlan = graphPlan
                controller.onPanoramaxPhotoOutputReadyChanged(capture != null)
                controller.onTrafficSignCameraAnalysisDiagnostic("graph_bound", mapOf(
                    "preview" to true, "analysis" to true, "photoOutput" to graphPlan.photoOutput,
                    "movieOutput" to graphPlan.movieOutput, "expectedRotation" to expectedAnalysisRotation,
                    "analysisResolution" to analysis.resolutionInfo?.resolution?.toString(),
                    "stillResolution" to capture?.resolutionInfo?.resolution?.toString()))
                refreshAnalysisConsumer()
            }.onFailure { failure ->
                controller.onPanoramaxPhotoOutputReadyChanged(false)
                cameraBindingInProgress = false
                onStateChanged(
                    TrafficSignCameraRuntimeState.UNAVAILABLE,
                    failure.message?.takeIf(String::isNotBlank) ?: ConsumerRuntimeText.REAR_CAMERA_UNAVAILABLE.text(),
                )
            }.onSuccess {
                cameraBindingInProgress = false
                if (!cameraBound) {
                    cameraBound = true
                    onStateChanged(TrafficSignCameraRuntimeState.ACTIVE, ConsumerRuntimeText.CAMERA_ACTIVE.text())
                }
                setDashcamRecordingEnabled(controller.isDashcamRecordingEnabled())
            }
        }, mainExecutor)
    }

    /**
     * The camera is mounted behind the windscreen, where autofocus can settle
     * on dirt or reflections close to the lens instead of the road ahead.
     * Camera2 expresses infinity as a zero-diopter focus distance.
     */
    @androidx.annotation.OptIn(ExperimentalCamera2Interop::class)
    private fun <T> configureInfinityFocus(builder: ExtendableBuilder<T>) {
        Camera2Interop.Extender(builder)
            .setCaptureRequestOption(
                CaptureRequest.CONTROL_AF_MODE,
                CaptureRequest.CONTROL_AF_MODE_OFF,
            )
            .setCaptureRequestOption(CaptureRequest.LENS_FOCUS_DISTANCE, 0.0f)
    }

    fun setDashcamRecordingEnabled(enabled: Boolean) {
        videoRequested = enabled
        if (!enabled) {
            videoTerminallyStopped = false
            activeRecording?.let {
                recordingStopRequested = true
                activeRecordingFile?.absolutePath?.let { path ->
                    controller.onDashcamRecordingStateChanged(active = true, transitioning = true, path = path)
                }
                it.stop()
            }
        } else if (cameraBound) {
            videoCapture?.let(::startDashcamRecording)
        }
    }

    private var lastPathRecordingAnchorNanos = 0L
    private fun startDashcamRecording(video: VideoCapture<Recorder>) {
        if (closed.get() || activeRecording != null || videoTerminallyStopped || !videoRequested ||
            !controller.isDashcamRecordingEnabled()) return
        val file = controller.nextDashcamRecordingFile()
        val output = FileOutputOptions.Builder(file).setFileSizeLimit(MAXIMUM_DASHCAM_FILE_BYTES).build()
        activeRecordingFile = file
        recordingStopRequested = false
        controller.onDashcamRecordingStateChanged(active = false, transitioning = true, path = file.absolutePath)
        runCatching { video.output
            .prepareRecording(context, output)
            .start(mainExecutor) { event ->
                when (event) {
                    is VideoRecordEvent.Start -> if (!closed.get()) {
                        controller.onDashcamRecordingStateChanged(active = true, path = file.absolutePath)
                        controller.onRoadPathRecording("start", file.absolutePath, event.recordingStats.recordedDurationNanos / 1e9)
                    }
                    is VideoRecordEvent.Status -> {
                        val now = System.nanoTime()
                        if (now-lastPathRecordingAnchorNanos >= 5_000_000_000L) {
                            lastPathRecordingAnchorNanos = now
                            controller.onRoadPathRecording("progress", file.absolutePath, event.recordingStats.recordedDurationNanos / 1e9)
                        }
                    }
                    is VideoRecordEvent.Finalize -> {
                        controller.onRoadPathRecording("stop", file.absolutePath, event.recordingStats.recordedDurationNanos / 1e9)
                        val resumeAfterStop = recordingStopRequested && videoRequested
                        val stoppedByUser = recordingStopRequested
                        recordingStopRequested = false
                        activeRecording = null
                        activeRecordingFile = null
                        controller.onDashcamRecordingStateChanged(active = false, path = file.absolutePath)
                        val reachedLimit = event.error == VideoRecordEvent.Finalize.ERROR_FILE_SIZE_LIMIT_REACHED
                        val succeeded = event.error == VideoRecordEvent.Finalize.ERROR_NONE || reachedLimit
                        videoTerminallyStopped = !stoppedByUser || reachedLimit
                        if (!succeeded) file.delete()
                        controller.onDashcamRecordingFinalized(
                            path = file.absolutePath,
                            success = succeeded,
                            detail = event.cause?.message ?: "Video recording failed (${event.error})",
                        )
                        // A user stop leaves the other camera modules running.
                        // A 5 GB cap is a completed movie, never an upload trigger.
                        if (resumeAfterStop && !reachedLimit && controller.isDashcamRecordingEnabled() && !closed.get()) {
                            startDashcamRecording(video)
                        }
                        if (closed.get()) releaseCameraResources()
                    }
                }
            }
        }.onSuccess { activeRecording = it }.onFailure { failure ->
            file.delete()
            activeRecordingFile = null
            videoTerminallyStopped = true
            controller.onDashcamRecordingStateChanged(active = false, path = file.absolutePath)
            controller.onDashcamRecordingFinalized(file.absolutePath, false,
                failure.message ?: "Video recording could not start")
        }
    }

    private fun analysisConditions(): TrafficSignAnalysisConditions {
        val powerManager = context.getSystemService(PowerManager::class.java)
        val pressure = when (powerManager?.currentThermalStatus) {
            PowerManager.THERMAL_STATUS_CRITICAL,
            PowerManager.THERMAL_STATUS_EMERGENCY,
            PowerManager.THERMAL_STATUS_SHUTDOWN,
            -> TrafficSignThermalPressure.CRITICAL
            PowerManager.THERMAL_STATUS_SEVERE -> TrafficSignThermalPressure.SERIOUS
            PowerManager.THERMAL_STATUS_MODERATE -> TrafficSignThermalPressure.FAIR
            else -> TrafficSignThermalPressure.NOMINAL
        }
        return TrafficSignAnalysisConditions(
            speedMetersPerSecond = controller.currentSpeedMetersPerSecondForTrafficSignAnalysis(),
            hasActiveTrack = false,
            powerSaveMode = powerManager?.isPowerSaveMode == true,
            thermalPressure = pressure,
        )
    }

    private fun currentThermalState(): String? =
        context.getSystemService(PowerManager::class.java)?.currentThermalStatus?.toString()

    fun capturePanoramaxPhoto(requestId: String) {
        val captureGeneration = generation.get()
        fun fail(detail: String) = controller.onPanoramaxPhotoCaptureFailed(detail, requestId)
        if (closed.get() || !cameraBound) return fail("Camera session has stopped")
        val capture = imageCapture ?: return fail("Still camera is unavailable")
        val sample = controller.currentPanoramaxLocationSample() ?: return fail("No current GPS fix for photo")
        val file = runCatching { File.createTempFile("panoramax-", ".jpg", context.cacheDir) }
            .getOrElse { return fail(it.message ?: "Could not create photo file") }
        val options = ImageCapture.OutputFileOptions.Builder(file).build()
        runCatching { capture.takePicture(
            options,
            cameraExecutor,
            object : ImageCapture.OnImageSavedCallback {
                override fun onImageSaved(outputFileResults: ImageCapture.OutputFileResults) {
                    if (closed.get() || generation.get() != captureGeneration) {
                        file.delete()
                        fail("Camera session changed before photo completed")
                    } else controller.onPanoramaxPhotoCaptured(file.absolutePath, sample, requestId)
                }

                override fun onError(exception: ImageCaptureException) {
                    file.delete()
                    fail(exception.message ?: "Still capture failed")
                }
            },
        ) }.onFailure { file.delete(); fail(it.message ?: "Still capture failed") }
    }

    /** Main-thread completion barrier before a replacement runtime binds this camera. */
    fun closeAfterFinalization(onReleased: () -> Unit) {
        if (cameraResourcesReleased.get()) onReleased() else {
            cameraReleaseCallbacks += onReleased
            close()
        }
    }

    override fun close() {
        if (!closed.compareAndSet(false, true)) return
        generation.incrementAndGet()
        videoRequested = false
        laneRuntime.close()
        bridge?.close()
        bridge = null
        backend?.close()
        backend = null
        imageAnalysis?.clearAnalyzer()
        startupExecutor.shutdown()
        // Keep the movie's surface alive until CameraX finalizes the local
        // file, with the same bounded five-second stop recovery as iPhone.
        val wasRecording = activeRecording != null
        activeRecording?.stop()
        if (wasRecording) {
            Handler(Looper.getMainLooper()).postDelayed(::releaseCameraResources, 5_000L)
        } else releaseCameraResources()
    }

    private fun releaseCameraResources() {
        if (!cameraResourcesReleased.compareAndSet(false, true)) return
        activeRecording = null
        activeRecordingFile = null
        cameraProvider?.unbind(*listOfNotNull(imageAnalysis, imageCapture, videoCapture, preview).toTypedArray())
        imageAnalysis = null
        imageCapture = null
        controller.onPanoramaxPhotoOutputReadyChanged(false)
        videoCapture = null
        preview = null
        cameraProvider = null
        boundCamera = null
        expectedAnalysisRotation = null
        cameraExecutor.execute { calibrationRotation.close() }
        cameraExecutor.shutdown()
        controller.onDashcamCameraReleased()
        val completions = cameraReleaseCallbacks.toList()
        cameraReleaseCallbacks.clear()
        completions.forEach { it() }
    }

    private companion object { const val MAXIMUM_DASHCAM_FILE_BYTES = 5_000_000_000L }

    private data class LoadedRuntime(
        val pack: AndroidTrafficSignVerifiedPack?,
        val backend: AndroidLiteRtTrafficSignBackend?,
        val bridge: TrafficSignLiveRuntimeBridge<CameraXTrafficSignFrame>?,
    ) : AutoCloseable {
        override fun close() {
            bridge?.close()
            backend?.close()
        }
    }
}
