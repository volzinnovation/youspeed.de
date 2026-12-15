package de.youspeed.android.alpha

import android.annotation.SuppressLint
import android.content.Context
import android.content.SharedPreferences
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.media.AudioManager
import android.media.ToneGenerator
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.os.SystemClock
import android.os.VibrationEffect
import android.os.VibratorManager
import androidx.camera.core.Preview
import java.time.Duration
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.io.BufferedInputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.InputStream
import java.security.MessageDigest
import java.time.Clock
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.util.Locale
import java.util.UUID
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import java.util.zip.InflaterInputStream
import kotlin.math.abs
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin
import org.json.JSONArray
import org.json.JSONObject
import org.vosk.Model

enum class StartupDataState {
    LOADING,
    READY,
    FAILED,
}

enum class TunnelModeState {
    INACTIVE,
    ACTIVE,
}

enum class TrafficSignDebugIndicator {
    NORMAL,
    INVALID_ROAD_CONTEXT,
    GENERATION_SESSION_CONTEXT_MISMATCH,
    RUNTIME_UNHEALTHY,
}

enum class DriveRecorderState {
    DISABLED,
    REQUESTING_PERMISSION,
    PREPARING,
    RECORDING,
    STOPPING,
    DENIED,
    UNAVAILABLE,
    FAILED,
}

data class DashcamRecording(
    val path: String,
    val createdAt: Instant,
    val bytes: Long,
)

data class LocalObservation(
    val id: String,
    val modality: LocalObservationModality,
    val intentType: LocalObservationIntentType,
    val value: String?,
    val lat: Double?,
    val lon: Double?,
    val headingDeg: Double?,
    val roadCandidateIds: List<String>,
    val cityContext: String?,
    val streetContext: String?,
    val capturedAtUTC: String,
    val confidenceCalibrated: Double?,
    val sourceVersion: String,
    val state: LocalObservationState,
    val devicePseudoId: String,
    val updatedAtUTC: String,
    val exportId: String?,
    val oldSpeedKmh: Int?,
    val newSpeedKmh: Int?,
    val evidenceJson: String? = null,
    val evidenceSummary: String? = null,
    val primaryWayId: String? = null,
    val effectiveAtUTC: String = capturedAtUTC,
    val finalizedEventId: String? = null,
    val runtimeApplicable: Boolean = false,
    val actionKind: TrafficSignActionKind? = null,
    val resolvedLimitKind: TrafficSignResolvedLimitKind? = null,
    val directionScope: TrafficSignTravelDirection = TrafficSignTravelDirection.UNKNOWN,
    val permanent: Boolean = true,
    val unconditional: Boolean = true,
    val osmTagKey: String? = null,
    val canonicalValue: String? = null,
    val supersededForExport: Boolean = false,
) {
    val streetName: String
        get() = streetContext?.trim().orEmpty().ifBlank { ConsumerRuntimeText.STREET_UNKNOWN.text() }

    val wayId: String?
        get() = primaryWayId?.trim()?.ifBlank { null }
            ?: roadCandidateIds.firstOrNull()?.trim()?.ifBlank { null }

    val newSpeedValue: String?
        get() = canonicalValue?.trim()?.ifBlank { null }
            ?: value?.trim()?.ifBlank { null }
            ?: newSpeedKmh?.toString()
}

internal data class ActiveLocalSpeedCorrection(
    val wayId: String,
    val maxspeedValue: String,
    val numericSpeedKmh: Int?,
    val roadIdentity: String? = null,
    val direction: TrafficSignTravelDirection = TrafficSignTravelDirection.UNKNOWN,
    val observationId: String? = null,
    val startedAt: Instant = Instant.now(),
    val lastMatchedAt: Instant = startedAt,
)

internal enum class LocalSpeedCorrectionDecision {
    KEEP_WAITING,
    APPLY,
    EXPIRE,
}

internal object LocalSpeedCorrectionPolicy {
    fun decide(correction: ActiveLocalSpeedCorrection, matchedWayId: String?, roadIdentity: String?,
               direction: TrafficSignTravelDirection, now: Instant): LocalSpeedCorrectionDecision {
        if (Duration.between(correction.startedAt, now).seconds >= DrivingRoadIdentity.MAXIMUM_ASSERTION_AGE_SECONDS)
            return LocalSpeedCorrectionDecision.EXPIRE
        val way = matchedWayId?.trim().orEmpty()
        if (way.isEmpty()) return if (Duration.between(correction.lastMatchedAt, now).seconds > 8)
            LocalSpeedCorrectionDecision.EXPIRE else LocalSpeedCorrectionDecision.KEEP_WAITING
        val changedIdentity = correction.roadIdentity != null && roadIdentity != null && correction.roadIdentity != roadIdentity
        val reversed = way == correction.wayId && correction.direction != TrafficSignTravelDirection.UNKNOWN && direction != TrafficSignTravelDirection.UNKNOWN && correction.direction != direction
        if (changedIdentity || reversed || (way != correction.wayId && (roadIdentity == null || roadIdentity != correction.roadIdentity)))
            return LocalSpeedCorrectionDecision.EXPIRE
        return LocalSpeedCorrectionDecision.APPLY
    }

    fun decide(activeWayId: String, matchedWayId: String?): LocalSpeedCorrectionDecision {
        val normalizedMatchedWayId = matchedWayId?.trim().orEmpty()
        if (normalizedMatchedWayId.isEmpty()) {
            return LocalSpeedCorrectionDecision.KEEP_WAITING
        }
        return if (normalizedMatchedWayId == activeWayId) {
            LocalSpeedCorrectionDecision.APPLY
        } else {
            LocalSpeedCorrectionDecision.EXPIRE
        }
    }
}

private data class TrafficSignEvaluationOutcome(
    val effective: EffectiveSpeedLimit,
    val activatedPassage: TrafficSignPassageEvent?,
    val persistablePassage: TrafficSignPassageEvent?,
    val generation: Long,
    val revision: Long,
    val tsrWasEnabled: Boolean,
    val invalidatedByCityContextTransition: Boolean = false,
)

private data class PendingStartupData(
    val startupDetail: String,
    val activeBundleVersion: String,
    val activeDBPath: String,
    val syncStatus: String,
    val localObservations: List<LocalObservation>,
)

data class ConsumerUiState(
    val startupLogReviewState: StartupLogReviewState = StartupLogReviewState.CHECKING,
    val startupLogError: String = "",
    val debugLoggingEnabled: Boolean = true,
    val startupDataState: StartupDataState = StartupDataState.LOADING,
    val startupProgress: Double = 0.0,
    val startupDetail: String = ConsumerRuntimeText.STARTUP_PREPARING.text(),
    val syncStatus: String = "not_synced",
    val syncProgressDetail: String = "",
    val syncValidationDeadlineMs: Long? = null,
    val syncProgressCompletedBytes: Long = 0L,
    val syncProgressTotalBytes: Long = 0L,
    val maintenanceMessage: String = "",
    val activeDownloadOptionId: String? = null,
    val queuedBundleDownloadIds: List<String> = emptyList(),
    val bundleDownloadErrors: Map<String, String> = emptyMap(),
    val missingCoverageDownloadOptionId: String? = null,
    val activeBundleVersion: String = "none",
    val activeDBPath: String = "",
    val currentSpeedKmh: Double = 0.0,
    val speedLimitKmh: Int? = null,
    val speedLimitDisplayText: String? = null,
    val isUnlimitedSpeedLimitActive: Boolean = false,
    val upcomingSpeedLimit: UpcomingSpeedLimitCandidate? = null,
    val inactiveSpeedLimitPreview: ConditionalSpeedPreview? = null,
    val activeConditionalRestrictionText: String? = null,
    val limitWayId: String? = null,
    val limitStreetName: String? = null,
    val limitStreetBaseName: String? = null,
    val limitStreetRef: String? = null,
    val limitCityName: String? = null,
    val limitCityPlaceName: String? = null,
    val limitCityDistrictName: String? = null,
    val currentLatitude: Double? = null,
    val currentLongitude: Double? = null,
    val gpsHorizontalAccuracyM: Double? = null,
    val gpsSignalBars: Int = 0,
    val gpsFixCount: Int = 0,
    val coarseLatitude: Double? = null,
    val coarseLongitude: Double? = null,
    val coarseHorizontalAccuracyM: Double? = null,
    val coarseLocationSource: String? = null,
    val coarseCityName: String? = null,
    val coarseCityPlaceName: String? = null,
    val coarseCityDistrictName: String? = null,
    val coarseCitySource: String? = null,
    val gpsLogPath: String = "",
    val matchLogPath: String = "",
    val runtimeDiagnosticsLogPath: String = "",
    val lastLookupQueryMs: Double = 0.0,
    val lastLookupCandidateCount: Int = 0,
    val lastLookupSpeedCandidateCount: Int = 0,
    val lastLookupNearestCandidateM: Double? = null,
    val lastLookupNearestSpeedCandidateM: Double? = null,
    val lastLookupCitySource: String = "n/a",
    val driveStatus: String = "stopped",
    val lastError: String = "",
    val legalText: String = "",
    val audioAlertsEnabled: Boolean = true,
    val audioAlertThresholdKmh: Int = 8,
    val hideWelcomeScreen: Boolean = false,
    val manualOrientation: ManualOrientation = ManualOrientation.PORTRAIT,
    val drivingControlsAllowed: Boolean = true,
    val phoneIsFlat: Boolean = false,
    val drivingControlHasSignal: Boolean = false,
    val stationarySpeedObservedAt: Instant? = null,
    val dashcamButtonActionPending: Boolean = false,
    val dashcamButtonActionError: String? = null,
    val onboardingCompleted: Boolean = false,
    val onboardingStep: Int = 0,
    val onboardingSelectedMapId: String? = null,
    val onboardingSuggestedMapId: String? = null,
    val onboardingLocationRequested: Boolean = false,
    val onboardingLocating: Boolean = false,
    val preciseLocationGranted: Boolean = false,
    val bundleDownloadSections: List<BundleDownloadCountrySection> = emptyList(),
    val firstLocationPackStatus: String = ConsumerRuntimeText.FIRST_LOCATION_WAITING.text(),
    val countryModelPackStatus: String = ConsumerRuntimeText.MODEL_COUNTRY_PENDING.text(),
    val downloadedBundleCountByRegion: Map<String, Int> = emptyMap(),
    val downloadedBundleLatestVersionByRegion: Map<String, String> = emptyMap(),
    val dataManagerSelectedRegionId: String? = null,
    val dataManagerMetadataByRegion: Map<String, DataManagerMetadataState> = emptyMap(),
    val dataManagerInstalledRegions: Map<String, DataManagerInstalledRegion> = emptyMap(),
    val activeBundleDeletionOptionId: String? = null,
    val dataManagerInventoryAvailable: Boolean = false,
    val configuredManifestEndpointCount: Int = 0,
    val configuredManifestCountryCodes: String = "n/a",
    val activePenaltyRules: ActivePenaltyRules = ActivePenaltyRules.unavailable(),
    val localObservations: List<LocalObservation> = emptyList(),
    val localObservationStatus: String = "",
    val speedCaptureMode: SpeedCaptureModeState = SpeedCaptureModeState.IDLE,
    val speedCaptureTranscript: String = "",
    val visionDismissalListening: Boolean = false,
    val germanSpeechModelState: GermanSpeechModelState = GermanSpeechModelState.CHECKING,
    val germanSpeechModelStatus: String = ConsumerRuntimeText.SPEECH_MODEL_PREPARING.text(),
    val lastExportDirectoryPath: String = "",
    val appScreenshotState: AppScreenshotState? = null,
    val lastLookupInsideCity: Boolean? = null,
    val lastLookupHighway: String? = null,
    val tunnelModeState: TunnelModeState = TunnelModeState.INACTIVE,
    val isLowSpeedMatchingRuleActive: Boolean = false,
    val matcherDebugProfile: MatcherDebugProfile = MatcherDebugProfile.default,
    val trafficSignRecognitionEnabled: Boolean = false,
    val trafficSignRuntimeStatus: TrafficSignRuntimeStatus = TrafficSignRuntimeStatus.DISABLED,
    val trafficSignRecognitionIndependentEnabled: Boolean = false,
    val trafficSignFeedbackMode: TrafficSignFeedbackMode = TrafficSignFeedbackMode.SOUND,
    val trafficSignLastEvent: TrafficSignRecognitionEvent? = null,
    val trafficSignRecognitionUnavailable: Boolean = false,
    val trafficSignDebugRoadContextInvalid: Boolean = false,
    val trafficSignDebugGenerationSessionContextMismatch: Boolean = false,
    val trafficSignDebugRuntimeUnhealthy: Boolean = false,
    val otherTrafficSignDisplayEnabled: Boolean = false,
    val lastTrafficSignPictogram: TrafficSignPictogram? = null,
    val trafficSignSupplementaryText: TrafficSignSupplementaryTextObservation? = null,
    val retainedTrafficSignSupplementaryText: TrafficSignSupplementaryTextObservation? = null,
    val trafficSignPendingSpeedKmh: Int? = null,
    val isTrafficSignEndOverlayVisible: Boolean = false,
    val trafficSignEndPictogram: TrafficSignPictogram? = null,
    val trafficSignCameraRuntimeState: TrafficSignCameraRuntimeState = TrafficSignCameraRuntimeState.DISABLED,
    val trafficSignCameraRuntimeDetail: String = ConsumerRuntimeText.CAMERA_DISABLED.text(),
    val panoramaxCaptureEnabled: Boolean = true,
    val panoramaxRecognizedSignsOnly: Boolean = false,
    val panoramaxInventorySignsOnly: Boolean = false,
    val inventorySignPictogram: TrafficSignPictogram? = null,
    val inventorySignParameterText: String? = null,
    val inventorySignCode: String? = null,
    val inventorySignSourceId: String? = null,
    val inventorySignPresentationId: String? = null,
    val cameraSecondaryPresentationId: String? = null,
    val cameraSecondaryExpired: Boolean = false,
    val presentationForeground: Boolean = true,
    val inventorySignLogPath: String = "",
    val panoramaxTriggerMode: PanoramaxCaptureTriggerMode = PanoramaxCaptureTriggerMode.DISTANCE,
    val panoramaxMinimumDistanceMeters: Double = 25.0,
    val panoramaxMinimumIntervalSeconds: Double = 5.0,
    val panoramaxUnlimitedStorage: Boolean = false,
    val panoramaxStorageLimitMB: Double = 1000.0,
    val panoramaxDeleteUploadedImages: Boolean = false,
    val panoramaxMaintenanceIssue: String? = null,
    val panoramaxMaintenanceInProgress: Boolean = true,
    val panoramaxAccountConnected: Boolean = false,
    val panoramaxAccountHasToken: Boolean = false,
    val panoramaxAccountBusy: Boolean = false,
    val panoramaxAccountStatus: String = "",
    val panoramaxAccountInstanceName: String = PanoramaxServerCatalog.default.name,
    val panoramaxActiveUploadBatchIds: Set<String> = emptySet(),
    val panoramaxUploadStatusByBatch: Map<String, String> = emptyMap(),
    val panoramaxUploadProgressByBatch: Map<String, PanoramaxUploadProgress> = emptyMap(),
    val drivingPhotoCaptureFailed: Boolean = false,
    val panoramaxPhotoOutputReady: Boolean = false,
    val panoramaxPhotoCaptureInFlight: Boolean = false,
    val panoramaxCaptureBatchReady: Boolean = false,
    val panoramaxCaptureCount: Int = 0,
    val panoramaxLastCaptureAt: Instant? = null,
    val panoramaxLastCaptureDetail: String = "No photo captured",
    val panoramaxBatches: List<PanoramaxBatchRecord> = emptyList(),
    val driveRecorderState: DriveRecorderState = DriveRecorderState.DISABLED,
    val driveRecorderStartedAt: Instant? = null,
    val dashcamRecordingEnabled: Boolean = false,
    val showDetectedLanes: Boolean = false,
    val driveRecorderDashcamActive: Boolean = false,
    val driveRecorderDashcamTransitioning: Boolean = false,
    val driveRecorderPanoramaxActive: Boolean = false,
    val dashcamRecordings: List<DashcamRecording> = emptyList(),
    val trafficSignGeneration: Long = 0L,
    val effectiveSpeedLimitSource: EffectiveSpeedLimitSource = EffectiveSpeedLimitSource.NONE,
    val effectiveSpeedLimitReason: String = "no_limit",
    val bundleSpeedProvenance: BundleSpeedProvenance? = null,
    val cameraSpeedLimitEvidence: Boolean = false,
    val trafficSignFinalConfidence: Double? = null,
    val trafficSignAccumulatedSupport: Double? = null,
) {
    val isDatabaseReadyForQueries: Boolean
        get() = startupDataState == StartupDataState.READY && activeDBPath.isNotBlank()
}

data class BundleDownloadOption(
    val id: String,
    val countryCode: String,
    val countryName: String,
    val displayName: String,
    val endpoint: V3ManifestEndpoint,
)

data class BundleDownloadCountrySection(
    val id: String,
    val countryCode: String,
    val countryName: String,
    val options: List<BundleDownloadOption>,
)

data class AppScreenshotFixture(
    val currentSpeedKmh: Double,
    val speedLimitKmh: Int?,
    val speedLimitDisplayText: String?,
    val isUnlimitedSpeedLimitActive: Boolean,
    val streetName: String,
    val cityName: String,
    val wayId: String,
    val insideCity: Boolean,
    val latitude: Double,
    val longitude: Double,
    val gpsHorizontalAccuracyM: Double,
    val gpsSignalBars: Int,
)

enum class AppScreenshotState(val rawValue: String) {
    WARN_LEVEL_0("warn-level-0"),
    WARN_LEVEL_1("warn-level-1"),
    WARN_LEVEL_2("warn-level-2"),
    WARN_LEVEL_3("warn-level-3"),
    CAMERA_LIMIT_ACTIVE("camera-limit-active"),
    MOBIDATA_SIGNS("mobidata-signs"),
    OSM_INVENTORY_SIGNS("osm-inventory-signs"),
    OTHER_SIGN_GIVE_WAY("other-sign-give-way"),
    OTHER_SIGN_STOP("other-sign-stop"),
    OTHER_SIGN_CLEARED("other-sign-cleared"),
    PEDESTRIAN_ZONE("pedestrian-zone"),
    AUTOBAHN_UNLIMITED_ABOVE_130("autobahn-unlimited-above-130");

    val fixture: AppScreenshotFixture
        get() = when (this) {
            WARN_LEVEL_0 -> AppScreenshotFixture(47.0, 50, null, false, "Durlacher Allee", "Karlsruhe", "karlsruhe-warn-0", true, 49.0102, 8.4266, 6.0, 4)
            WARN_LEVEL_1 -> AppScreenshotFixture(67.0, 50, null, false, "Durlacher Allee", "Karlsruhe", "karlsruhe-warn-1", true, 49.0102, 8.4266, 6.0, 4)
            WARN_LEVEL_2 -> AppScreenshotFixture(73.0, 50, null, false, "Durlacher Allee", "Karlsruhe", "karlsruhe-warn-2", true, 49.0102, 8.4266, 6.0, 4)
            WARN_LEVEL_3 -> AppScreenshotFixture(86.0, 50, null, false, "Durlacher Allee", "Karlsruhe", "karlsruhe-warn-3", true, 49.0102, 8.4266, 6.0, 4)
            CAMERA_LIMIT_ACTIVE, MOBIDATA_SIGNS, OSM_INVENTORY_SIGNS, OTHER_SIGN_GIVE_WAY, OTHER_SIGN_STOP, OTHER_SIGN_CLEARED -> AppScreenshotFixture(0.0, 30, null, false, "Lindenweg", "Bad Herrenalb", "bad-herrenalb-camera-limit-active", true, 48.7966, 8.4361, 5.0, 4)
            PEDESTRIAN_ZONE -> AppScreenshotFixture(5.0, null, "Schritt", false, "Im Kloster", "Bad Herrenalb", "bad-herrenalb-pedestrian-zone", true, 48.7966, 8.4361, 5.0, 4)
            AUTOBAHN_UNLIMITED_ABOVE_130 -> AppScreenshotFixture(142.0, null, null, true, "A 5", "Karlsruhe", "autobahn-unlimited-130-plus", false, 49.0180, 8.3501, 5.0, 4)
        }

    companion object {
        fun fromRaw(raw: String?): AppScreenshotState? {
            val normalized = raw?.trim()?.lowercase(Locale.US).orEmpty()
            return entries.firstOrNull { it.rawValue == normalized }
        }
    }
}

object ConsumerAppLogic {
    private val ymdFormatter = DateTimeFormatter.ofPattern("yyyy-MM-dd")
    private val compactFormatter = DateTimeFormatter.ofPattern("yyyyMMdd")

    fun requiresWelcome(bundleVersion: String, now: Instant): Boolean {
        val normalized = bundleVersion.trim().lowercase(Locale.US)
        if (normalized.isEmpty() || normalized == "none" || normalized == "seed") {
            return true
        }
        val bundleDate = parseBundleDate(normalized) ?: return true
        val bundleInstant = bundleDate.atStartOfDay().toInstant(ZoneOffset.UTC)
        val ageSeconds = now.epochSecond - bundleInstant.epochSecond
        return ageSeconds > 30L * 24L * 60L * 60L
    }

    fun parseBundleDate(version: String): LocalDate? {
        val longMatch = Regex("""\d{4}-\d{2}-\d{2}""").find(version)?.value
        if (longMatch != null) {
            return runCatching { LocalDate.parse(longMatch, ymdFormatter) }.getOrNull()
        }
        val compactMatch = Regex("""\d{8}""").find(version)?.value
        if (compactMatch != null) {
            return runCatching { LocalDate.parse(compactMatch, compactFormatter) }.getOrNull()
        }
        return null
    }
}

class ConsumerSessionController(
    context: Context,
    private val rootDir: File,
    private val preferences: SharedPreferences,
    private val clock: Clock,
    launchScreenshotState: AppScreenshotState?,
    private val countryScreenshotScenario: CountryPenaltyScreenshotScenario? = null,
    private val launchScreenshotDashcam: Boolean = false,
    private val launchScreenshotSpeedKmh: Double? = null,
) {
    private val debugLogPersistence = DebugLogPersistence(
        preferences.getBoolean(DebugLogPersistence.PREFERENCE_KEY, true),
    )
    private val diagnosticJournalPolicy = AppDiagnosticJournalPolicy()
    private val appContext = context.applicationContext
    internal val tripJournal = TripJournal.get(appContext)
    // Shared v1.4 collection storage and automatic upload coordinator.
    internal val signCollectionFoundation = SignCollectionFoundation(appContext)
    internal val signCollection by lazy { SignCollectionCoordinator(appContext, signCollectionFoundation) }
    private val mainHandler = Handler(Looper.getMainLooper())
    private val executor: ExecutorService = Executors.newSingleThreadExecutor()
    private val panoramaxStorageWorker = PanoramaxStorageWorker()
    private val dataManagerMetadataExecutor = Executors.newSingleThreadExecutor { task -> Thread(task, "region-metadata") }
    private val dataManagerManifestReader = DataManagerManifestReader(clock)
    private val bundleTargetsSource = BundleTargetsSource(appContext.cacheDir)
    private var bundleTargetsInFlight = false
    private var bundleTargetsCheckedAt: Long? = null
    private var dataManagerMetadataIndexInFlight = false
    private var dataManagerMetadataIndexCheckedAt: Long? = null
    private var dataManagerMetadataIndexCacheLoaded = false
    private var dataManagerMetadataInFlight: String? = null
    private var pendingDataManagerMetadata: BundleDownloadOption? = null
    private val trafficSignDeliveryExecutor = Executors.newSingleThreadExecutor { task ->
        Thread(task, "traffic-sign-delivery")
    }
    private val diagnosticsExecutor = ThreadPoolExecutor(
        1, 1, 0L, TimeUnit.MILLISECONDS, ArrayBlockingQueue(128),
        { task -> Thread(task, "runtime-diagnostics") }, ThreadPoolExecutor.DiscardOldestPolicy(),
    )
    private val trafficSignDiagnosticsLock = Any()
    private val isDisposed = AtomicBoolean(false)
    private val assetReader = AndroidAssetReader(appContext)
    private var trafficSignDisplayCatalog = TrafficSignDisplayCatalog.bundled(appContext.assets, "DE")
    @Volatile private var activeMapCountryCode: String? = null
    @Volatile private var selectedLookupCountrySource: LookupCountrySource? = null
    private val bootstrapper = BundleBootstrapper(
        rootDir = rootDir,
        httpFetcher = HttpUrlFetcher(),
        clock = clock,
        assetReader = assetReader,
    )
    private val locationManager = appContext.getSystemService(Context.LOCATION_SERVICE) as LocationManager
    @Volatile private var targetsConfig = (if (launchScreenshotState == null) bundleTargetsSource.cached() else null) ?: runCatching {
        ContractJson.decodeBundleTargets(assetReader.readText("BundleTargets.top10.json"))
    }.getOrNull()
    private val manifestEndpoints get() = targetsConfig?.manifestEndpoints(preferredCountryCode = "DEU").orEmpty()
    private data class BundleDownloadRequest(
        val option: BundleDownloadOption,
        val initialDownloader: BundleBootstrapper?,
        val firstLocationSetup: Boolean,
    )
    private val bundleDownloadQueue = BundleDownloadQueue<BundleDownloadRequest> { it.option.id }
    @Volatile private var bundleDownloadWorkerRunning = false

    private val regionalPackCatalog = runCatching {
        RegionalPackCatalog.decode(assetReader.readText("RegionalCoverage/catalog-v1.json").toByteArray())
    }.getOrNull()
    private val speedRegulationRegions = runCatching {
        SpeedRegulationRegions(RegionalPackCatalog.decode(assetReader.readText("RegionalCoverage/speed-regulation-regions-v1.json").toByteArray(), "administrative_regulation_regions"))
    }.getOrNull()
    private val countryPackRegistry = runCatching {
        TrafficSignCountryPackRegistry.decodeBundled(assetReader.readText("tsr/country-pack-registry-v1.json").toByteArray())
    }.getOrNull()
    private val countryPackSelection = TrafficSignCountrySelection()
    private val penaltyCountrySelection = PenaltyCountrySelection()
    private var lastPenaltyRulesDiagnostic: Triple<String, String, Int>? = null
    private val penaltyCountryExpiry = Runnable {
        val country = penaltyCountrySelection.expire(clock.millis() / 1000.0)
        applyPenaltyCountry(country, "location_expiry")
    }
    private var firstLocationRegion: RegionalPackCatalog.Region? = null
    private var firstLocationRequested = false
    private var locationSuggestionGeneration = 0L
    private val firstLocationListener = object : LocationListener {
        override fun onLocationChanged(location: Location) { discoverPacks(location) }
    }
    private val lookupToken = TrafficSignLookupMutationGate()
    private val upcomingSpeedLimitTracker = UpcomingSpeedLimitTracker()
    @Volatile private var upcomingSpeedLimitEpoch = 0L
    private var upcomingSpeedLimitExpiry: Runnable? = null
    private var upcomingBundlePath: String? = null
    private var upcomingBundleVersion: String? = null
    private fun clearUpcomingSpeedLimit(newDrive: Boolean = false) {
        upcomingSpeedLimitEpoch++
        upcomingSpeedLimitExpiry?.let(mainHandler::removeCallbacks)
        upcomingSpeedLimitExpiry = null
        if (newDrive) upcomingSpeedLimitTracker.reset() else upcomingSpeedLimitTracker.hide()
    }
    private fun consumeUpcomingSpeedLimit(result: SpeedLookupResult, identity: String, location: Location, epoch: Long) {
        if (epoch != upcomingSpeedLimitEpoch || !isDriving || !applicationActive || lookupToken.isPaused()) return
        upcomingBundlePath = identity.substringBefore('|')
        upcomingBundleVersion = identity.substringAfter('|').substringBefore('|')
        val snapshot = result.upcomingSpeedLimits?.takeIf { result.matchedWayStable || upcomingSpeedLimitTracker.certifiesContinuation(it,identity) }
        upcomingSpeedLimitTracker.consume(snapshot, identity, location.time, clock.millis())
        upcomingSpeedLimitExpiry?.let(mainHandler::removeCallbacks)
        upcomingSpeedLimitExpiry = null
        val acceptedFixAt = upcomingSpeedLimitTracker.fixTimestampMs ?: return
        val callback = Runnable {
            if (epoch == upcomingSpeedLimitEpoch && upcomingSpeedLimitTracker.fixTimestampMs == acceptedFixAt) {
                upcomingSpeedLimitTracker.hide()
                updateState { this }
            }
        }
        upcomingSpeedLimitExpiry = callback
        mainHandler.postDelayed(callback, (acceptedFixAt + 3000 - clock.millis()).coerceAtLeast(1))
    }
    private val preciseLocationIntake = PreciseLocationIntake()
    private var lastPreciseLocationDiagnosticAtMs = 0L
    @Volatile private var resetLookupHistoryOnResume = false
    private val lookupWorker = LatestPendingLookupWorker(onFailure = { error ->
        postState { upcomingSpeedLimitTracker.hide(); this }
        appendRuntimeDiagnosticEvent("lookup_worker_failed", mapOf("error" to (error.message ?: error.javaClass.simpleName)))
    })
    private val trafficSignStateRevision = AtomicLong(0L)
    private val trafficSignGeneration = TrafficSignWriteGate()
    private val localObservationStore = LocalObservationStore(appContext, rootDir, preferences, clock)
    private val panoramaxQueueStore = PanoramaxQueueStore(appContext)
    private val panoramaxGalleryLoader = PanoramaxGalleryLoader(
        execute = ::submitPanoramaxStorageTask,
        load = panoramaxQueueStore::listBatches,
        publish = { batches, count ->
            postState { copy(panoramaxBatches = batches, panoramaxCaptureCount = count) }
        },
        onFailure = { error -> postState { copy(panoramaxMaintenanceIssue = error.message) } },
    )
    private val panoramaxAccount by lazy {
        PanoramaxAccount(appContext).also { account ->
            account.onChange = { postState { copy(panoramaxAccountConnected = account.state.isConnected,
                panoramaxAccountHasToken = account.state.hasToken, panoramaxAccountBusy = account.state.isBusy,
                panoramaxAccountStatus = account.state.status, panoramaxAccountInstanceName = account.state.instanceName) } }
        }
    }
    private val panoramaxUploader by lazy {
        PanoramaxUploadCoordinator(panoramaxQueueStore, panoramaxAccount,
            canProcessUploads = ::canProcessPanoramaxUploads,
            deleteUploadedImages = { uiState.panoramaxDeleteUploadedImages },
            onChange = { refreshPanoramaxUploadState() })
    }
    private val dashcamDirectory = File(appContext.filesDir, "dashcam").apply { mkdirs() }
    private var testDashcamOutputDirectory: File? = null
    // Exact paths retain their exemption across late callbacks after the test clears its directory.
    private val isolatedTestDashcamPaths = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
    private val wayMatchTracker = WayMatchSessionTracker()
    private val trafficSignResolver = TrafficSignRuntimeSourceResolver()
    private var trafficSignEndOverlayGeneration = 0L
    private var trafficSignEndOverlayHideRunnable: Runnable? = null
    @Volatile private var pendingTrafficSignEndDisplay: Pair<String, Long>? = null
    private val trafficSignEndOverlayDurationMs = 2_000L
    private val trafficSignStateLock = Any()
    private var visionDismissalGate = VisionDismissalGate()
    private val bundledVoskModelStore = BundledVoskModelStore(appContext, rootDir)
    private val initialMatcherDebugProfile: MatcherDebugProfile =
        MatcherDebugProfile.resolveInitialProfile(
            raw = preferences.getString(KEY_MATCHER_DEBUG_PROFILE, null),
            forcedVersion = preferences.getInt(KEY_MATCHER_DEBUG_PROFILE_FORCED_VERSION, 0),
        ).also { profile ->
            val storedForcedVersion = preferences.getInt(KEY_MATCHER_DEBUG_PROFILE_FORCED_VERSION, 0)
            val storedProfile = preferences.getString(KEY_MATCHER_DEBUG_PROFILE, null)
            if (storedForcedVersion < MatcherDebugProfile.forcedProfileVersion || storedProfile != profile.storageValue) {
                preferences.edit()
                    .putString(KEY_MATCHER_DEBUG_PROFILE, profile.storageValue)
                    .putInt(KEY_MATCHER_DEBUG_PROFILE_FORCED_VERSION, MatcherDebugProfile.forcedProfileVersion)
                    .apply()
            }
        }

    private var host: ConsumerHost? = null
    private val lastKnownLimitPresentation = LastKnownSpeedLimitPresentation()
    private val speedReference = SpeedReferenceRuntime(runCatching {
        SpeedLimitReferenceModel.load { name -> appContext.assets.open("${SpeedLimitReferenceModel.DIRECTORY}/$name").use { it.readBytes() } }
    }.getOrNull())
    @Volatile private var cameraTSRDaylightAllowed = false
    private var cameraDaylightDiagnosticReason: String? = null
    private var daylightTransitionGeneration = 0
    @Volatile private var latestBundleReference: Pair<String, SpeedReferenceValue?> = "none" to null
    private var speedReferenceLastLocation: Location? = null
    private data class ConditionalClockContext(val rule: ConditionalSpeedRules.Reevaluation, val way: String,
        val path: String, val generation: Long, val evaluation: ConditionalSpeedRules.Result?)
    @Volatile private var conditionalCameraPreview: Pair<String, ConditionalSpeedPreview>? = null
    @Volatile private var conditionalClockContext: ConditionalClockContext? = null
    private var conditionalClockMinute: Long? = null
    private val conditionalOCRAuthorityGate = ConditionalOCRInterpretation.AuthorityGate()
    private class ConditionalCameraTrack(val id:String,val context:TrafficSignDetectionContext?,val originAt:Instant,
        val originElapsed:Double,val originDistance:Double,val scope:String,val generation:Long) {
        val aliases=mutableSetOf(id)
        val tracker=ConditionalOCRInterpretation.Tracker()
        var record:ConditionalOCRInterpretation.Record?=null
        var knownPlate=false
        var vehiclePlate: String? = null
        var plainFirst:TrafficSignSupplementaryTextAnnotation?=null
        var plainModelKey:String?=null
        var lastFrame:String?=null
        var freshVerification=false
        var suppressedByVoice=false
        var voiceBarrierAt:Instant?=null
        var retired=false
        var applied=false
        var speedKmh:Int?=null
        var lastOCRStatus="not_returned"
        var bundleLinkDiagnostic:String?=null
        var lastVerdict:ConditionalOCRInterpretation.Verdict?=null
    }
    private val conditionalCameraTracks=linkedMapOf<String,ConditionalCameraTrack>()
    private var conditionalCameraScope=""
    private var conditionalCameraLeader:String?=null

    private val speedReferenceTick = object : Runnable {
        override fun run() {
            if (!isDriving || isDisposed.get()) return
            refreshCameraDaylight()
            updateDrivingControlPosture(phoneScreenAngleDegrees)
            reevaluateConditionalClock()
            reevaluateConditionalCamera()
            speedReference.tick()
            updateState { this }
            mainHandler.postDelayed(this, 1_000)
        }
    }
    @Volatile private var isDriving = false
    @Volatile private var trafficSignDriveSessionId: String? = null
    private val lookupResources = LookupSessionResources { key ->
        V3SpeedLimitLookup(key.dbPath, countryCode = key.countryCode,
            matchingModel = key.matcherProfile.lookupModel,
            regulationRegion = { lat, lon -> speedRegulationRegions?.region(lat, lon) })
    }
    private var localSpeedOverridesByWayId: Map<String, Int> = emptyMap()
    private var localSpeedOverrideValuesByWayId: Map<String, String> = emptyMap()
    private var latestTrafficSignMapFix: TSRMapFix? = null
    private var latestTrafficSignContext: TrafficSignDetectionContext? = null
    private var latestTrafficSignMatchedPosition: TrafficSignPositionSample? = null
    private var latestCollectionPhoneRoadMatch: SignCollectionPhoneRoadMatch? = null
    @Volatile private var latestTrafficSignPosition: TrafficSignPositionSample? = null
    private var lastTrafficSignDebugLogSignature: String? = null
    private var lastTrafficSignDebugLogAtMs = 0L
    private var latestTrafficSignBase = TrafficSignBaseLimit(null, EffectiveSpeedLimitSource.NONE, "no_limit")
    private var lastKnownBundleSpeedLimitKmh: Int? = null
    private var lastKnownBundleSpeedLimitAtMs: Long? = null
    private var lastKnownBundleSpeedLimitLocation: Location? = null
    private var lastKnownBundleDBPath: String? = null
    /** Confirmed-frame presentation layer; passage commit remains durable state. */
    private var immediateTrafficSignOverride: TrafficSignSpeedOverride? = null
    private var latestResolverLocation: Location? = null
    @Volatile private var latestCaptureLocation: Location? = null
    private val lastLookupDiscardDiagnosticAtMs = AtomicLong(0L)
    private var coarseLocationSequence = 0L
    private var latestTrafficSignDirection = TrafficSignTravelDirection.UNKNOWN
    private var latestTrafficSignInsideCity: Boolean? = null
    private val cameraTownLocality = CameraTownLocalityLatch()
    private var latestTrafficSignCitySource: String? = null
    private val trafficSignCityEntryTracker = TrafficSignCityEntryTracker()
    private val trafficSignTraversalTracker = TrafficSignTraversalTracker()
    private var trafficSignTraversalEpoch = 1L
    private var lastTrafficSignInferenceLogAtMs = 0L
    private var lastAudioFeedbackAtMs = 0L
    private var lastAnnouncedSpeechText: String? = null
    private var wasDrivingBanWarningActive = false
    private var lastDrivingBanWarningAtMs = 0L
    private val recentSpeedSampleLocations: MutableList<Location> = mutableListOf()
    private var textToSpeech: TextToSpeech? = null
    private var textToSpeechReady = false
    // isSpeaking can remain false until Android starts a submitted utterance.
    private val speechPlaybackState = TrafficSignSpeechPlaybackState()
    private val secondarySignSpeechGate = SecondaryTrafficSignSpeechGate()
    private val supplementarySignSpeechGate = SecondaryTrafficSignSpeechGate()
    private var supplementarySpeechIncludedKey: String? = null
    private var supplementaryExpiry: Runnable? = null
    private var cameraSecondaryWindowSession: String? = null
    private var cameraSecondaryDisplayWindow = SecondarySignDisplayWindow()
    private var cameraSecondaryDeadline: Long? = null
    private var cameraSecondaryExpiry: Runnable? = null
    private var inventorySecondaryExpiry: Runnable? = null
    private var lastNumericSignFeedback: Triple<Long, Int, Instant>? = null
    private var lastSupplementarySpeechDiagnostic: String? = null
    private val trafficSignDisplayDeliveryGate = TrafficSignDisplayDeliveryGate()
    private var secondarySpeechGeneration = trafficSignGeneration.get()
    private var secondarySpeechCountryCode = "DE"
    private val speechLanguage = SpeedCaptureSpeech.languageFor(Locale.getDefault())
    private var bundledVoskModel: Model? = null
    private var bundledVoskModelPath: String? = null
    private var activeVoskSpeedCaptureSession: VoskSpeedCaptureSession? = null
    private val visionDismissalWindow = VisionDismissalWindow()
    @Volatile private var offeredVisionDismissalEvidence: VisionDismissalEvidence? = null
    private var lastCameraReferenceOfferDiagnostic: Map<String, Any?>? = null
    private var activeVisionDismissalSession: VoskSpeedCaptureSession? = null
    private var visionDismissalReconciliationActive = false
    private var visionDismissalPermissionRequested = false
    private val visionDismissalStartRunnable = Runnable { startVisionDismissalListeningIfReady() }
    private val visionDismissalTimeoutRunnable = Runnable { cancelVisionDismissalListening() }
    private var speedCapturePromptUtteranceId: String? = null
    private var isAwaitingSpeedCapturePromptCompletion = false
    private var isSpeedCaptureResolved = false
    private var activeLocalSpeedCorrection: ActiveLocalSpeedCorrection? = null
    private var panoramaxCaptureEnabled = preferences.getBoolean(KEY_PANORAMAX_CAPTURE_ENABLED, true)
    @Volatile private var driveRecorderEnabled = false
    @Volatile private var applicationActive = true
    // Keep the GPS latch separate: a handheld posture must not erase a moving lock.
    private var speedControlsAllowed = true
    private var phoneScreenAngleDegrees: Double? = null
    private var drivingControlObservedAt: Instant? = null
    private var drivingControlAccuracy: Double? = null
    private val laneDepartureEvaluator = LaneDepartureEvaluator()
    private val laneDepartureMotionHistory = LaneDepartureMotionHistory()
    private var roadAssistanceScope: String? = null
    private var lastDepartureFixNanos = Long.MIN_VALUE
    private var lastRoadGeometryLogTime = Double.NEGATIVE_INFINITY
    private var lastDepartureDiagnostic: String? = null
    private var lastDepartureLogTime = Double.NEGATIVE_INFINITY
    private val drivingControlPostureMotion = DrivingControlPostureMotion(appContext, ::updateDrivingControlPosture).apply {
        onRotation = { time, rate -> laneDepartureMotionHistory.recordRotation(time, rate) }
    }
    @Volatile private var lanePreviewVisible = false
    @Volatile private var lanePreviewScope = 0L
    @Volatile internal var lanePreviewSource: LanePreviewSourceGeometry? = null
        private set
    private val legacyLanePresentation = RoadBoundaryPresentationGate()
    private var lanePresentationDiagnosticKey: String? = null
    private var lanePresentationDiagnosticAt = 0L
    internal var lanePreviewGeometry by mutableStateOf<LanePreviewGeometry?>(null)
        private set
    internal var laneRuntimeSnapshot by mutableStateOf(LaneRuntimeSnapshot())
        private set
    private data class LanePaintMetric(val scope: Long, val frameId: Long, val ageMs: Double, val estimated: Boolean)
    private var lanePaintMetric: LanePaintMetric? = null
    internal val roadPathSession = RoadPathSession()
    private val roadPreview = java.util.concurrent.atomic.AtomicReference<IntelRoadPreviewFrame?>()

    internal fun publishRoadPreview(frame: IntelRoadPreviewFrame) {
        if (frame.scope != lanePreviewSourceScope()) return
        while (true) {
            if (frame.scope != lanePreviewSourceScope()) return
            val previous = roadPreview.get()
            if (previous != null && (previous.scope > frame.scope ||
                    previous.scope == frame.scope && previous.capturedAtNanos > frame.capturedAtNanos)) return
            if (roadPreview.compareAndSet(previous, frame)) break
        }
        mainHandler.post {
            // A newer completion may reach the main thread before this callback.
            if (frame.scope == lanePreviewSourceScope() && roadPreview.get() === frame) recordRoadAssistance(frame)
        }
    }
    internal fun roadPreview(): IntelRoadPreviewFrame? = roadPreview.get()?.takeIf {
        it.scope == lanePreviewSourceScope()
    }

    internal fun roadsideSignGeometry(): RoadsideSignGeometry? {
        val frame = roadPreview() ?: return null
        val outline = frame.outline ?: return null
        val profile = visualRoadCalibration
        val rotated = frame.geometry.rotationDegrees % 180 != 0
        val width = if (rotated) frame.geometry.height else frame.geometry.width
        val height = if (rotated) frame.geometry.width else frame.geometry.height
        if (frame.outcome != "observed" || profile?.revision != frame.calibrationRevision ||
            (profile != null && !profile.compatible(width, height, "rear:rotation:${frame.geometry.rotationDegrees}")) ||
            SystemClock.elapsedRealtimeNanos() - frame.capturedAtNanos !in 0L..350_000_000L) return null
        return RoadsideSignGeometry(frame.scope.toString(), frame.capturedAtNanos / 1e9,
            width, height, frame.geometry.rotationDegrees, profile?.revision ?: "default",
            outline.rows.map { RoadsideSignRoadRow(it.left.y, it.left.x, it.right.x) }, outline.rows.size >= 6)
    }

    private fun recordRoadAssistance(frame: IntelRoadPreviewFrame) {
        val scope = "${frame.scope}:${frame.geometry}:${frame.calibrationRevision}"
        if (scope != roadAssistanceScope) {
            roadAssistanceScope = scope
            laneDepartureEvaluator.reset(); laneDepartureMotionHistory.reset()
            lastDepartureFixNanos = Long.MIN_VALUE; lastDepartureDiagnostic = null
        }
        val now = SystemClock.elapsedRealtimeNanos() / 1e9
        val captured = frame.capturedAtNanos / 1e9
        val profile = visualRoadCalibration?.takeIf { it.revision == frame.calibrationRevision }
        val rows = frame.outline?.rows.orEmpty()
        val targetY = minOf(0.82, (profile?.roadBottomY ?: 0.92) - 0.06)
        val row = rows.takeIf { frame.outcome == "observed" }?.minByOrNull { abs(it.left.y - targetY) }?.takeIf { abs(it.left.y - targetY) <= 0.035 }
        val reference = if (profile != null && row != null) {
            fun guide(bottom: LanePoint, topX: Double): Double? {
                if (row.left.y !in profile.horizonY..bottom.y) return null
                return topX + (row.left.y - profile.horizonY) / (bottom.y - profile.horizonY) * (bottom.x - topX)
            }
            val left = guide(profile.leftBottom, profile.leftTopX)
            val right = guide(profile.rightBottom, profile.rightTopX)
            if (left != null && right != null) (left + right) / 2 else null
        } else null
        val rotated = frame.geometry.rotationDegrees % 180 != 0
        val width = if (rotated) frame.geometry.height else frame.geometry.width
        val height = if (rotated) frame.geometry.width else frame.geometry.height
        val evaluation = laneDepartureEvaluator.evaluate(LaneDepartureSample(
            LaneDepartureContext(frame.scope.toString(), width, height, frame.geometry.rotationDegrees.toString(),
                profile?.revision ?: "unavailable"), captured, now,
            row?.let { LaneDepartureBoundaries(it.left.x, it.right.x, it.left.y, null,
                LaneDepartureBoundaryKind.ROAD_ENVELOPE, false) },
            null, reference, laneDepartureMotionHistory.motion(captured)))
        val fields = mutableMapOf<String, Any?>("schemaVersion" to 1,
            "model" to "road-segmentation-adas-0001", "pipelineRevision" to "v1.6-road-context-v1",
            "inputWidth" to 896, "inputHeight" to 512, "captureSessionID" to frame.scope.toString(),
            "captureHostSeconds" to captured, "completedHostSeconds" to frame.completedAtNanos / 1e9,
            "captureToRoadOutputMs" to (frame.completedAtNanos - frame.capturedAtNanos) / 1e6,
            "outcome" to frame.outcome, "imageWidth" to width, "imageHeight" to height,
            "rotationDegrees" to frame.geometry.rotationDegrees, "calibrationRevision" to frame.calibrationRevision,
            "roadRowCount" to rows.size, "centerSegmentCount" to frame.centerMarkings.size,
            "visibleResponseMeasured" to false)
        if (captured - lastRoadGeometryLogTime >= 1) {
            lastRoadGeometryLogTime = captured
            fields["roadRows"] = rows.map { listOf(it.left.y, it.left.x, it.right.x) }
            fields["centerMarkings"] = frame.centerMarkings.map { it.map { p -> listOf(p.x, p.y) } }
        }
        appendRuntimeDiagnosticEvent("intel_road_frame_v1", fields)
        val diagnostic = mapOf<String, Any?>("mode" to evaluation.mode, "status" to evaluation.status.rawValue,
            "side" to evaluation.side?.rawValue, "basis" to evaluation.basis.rawValue, "reason" to evaluation.reason,
            "shouldLogEvent" to evaluation.shouldLogEvent, "persistenceSeconds" to evaluation.persistenceSeconds,
            "supportingFrames" to evaluation.supportingFrames)
        val signature = "${evaluation.status}:${evaluation.side}:${evaluation.basis}:${evaluation.reason}"
        if (evaluation.shouldLogEvent || signature != lastDepartureDiagnostic || now - lastDepartureLogTime >= 5) {
            lastDepartureDiagnostic = signature; lastDepartureLogTime = now
            appendRuntimeDiagnosticEvent("lane_departure_silent_v1", diagnostic + mapOf(
                "captureSessionID" to frame.scope.toString(), "captureHostSeconds" to captured))
        }
    }
    internal val lanePreviewSession = RoadPathSession(previewMode = true)
    @Volatile internal var visualRoadCalibration: VisualRoadCalibration? =
        VisualRoadCalibration.decode(preferences.getString(VisualRoadCalibration.PREFERENCE_KEY, null))
        private set
    @Volatile private var calibrationCameraRequested = false
    internal var calibrationVisible by mutableStateOf(false)
        private set
    internal var calibrationPreview by mutableStateOf<VisualRoadCalibrationPreview?>(null)
        private set

    internal fun isVisualCalibrationActive(): Boolean = calibrationCameraRequested && applicationActive && uiState.drivingControlsAllowed

    fun beginVisualCalibration() {
        if (!uiState.drivingControlsAllowed) return
        calibrationPreview = null
        calibrationVisible = true
        calibrationCameraRequested = true
        clearLanePreview()
        reconcileTrafficSignCamera("visual_calibration_opened")
    }

    fun endVisualCalibration() {
        calibrationCameraRequested = false
        calibrationVisible = false
        calibrationPreview = null
        reconcileTrafficSignCamera("visual_calibration_closed")
    }

    internal fun onVisualCalibrationPreview(frame: VisualRoadCalibrationPreview) {
        mainHandler.post {
            if (isVisualCalibrationActive()) calibrationPreview = frame
        }
    }

    internal fun saveVisualCalibration(draft: VisualRoadCalibration): Boolean {
        val preview = calibrationPreview ?: return false
        if (!isVisualCalibrationActive() || !draft.isValid ||
            !draft.compatible(preview.sourceWidth, preview.sourceHeight, preview.orientationKey) ||
            SystemClock.elapsedRealtime() - preview.receivedAtMs > 1_500) return false
        val saved = draft.copy(revision = UUID.randomUUID().toString())
        preferences.edit().putString(VisualRoadCalibration.PREFERENCE_KEY, saved.encode()).apply()
        visualRoadCalibration = saved
        clearLanePreview()
        invalidateTrafficSignGeneration(clearAssertion = false, reason = "visual_calibration_saved",
            permitWrites = isTrafficSignRecognitionRuntimeEnabled(), preserveDisplay = true)
        appendRuntimeDiagnosticEvent("visual_road_calibration_saved", mapOf("calibration" to saved.encode(),
            "tsrCropLeft" to saved.leftTopX, "tsrCropTop" to 0, "tsrCropRight" to 1, "tsrCropBottom" to 1))
        endVisualCalibration()
        return true
    }
    private val captureLock = Any()
    private val cameraOrientationLock = Any()

    internal fun <T> withCameraOrientation(block: () -> T): T = synchronized(cameraOrientationLock, block)
    private val feedbackGate = TrafficSignFeedbackGate()
    private var confirmationToneUntilMs = 0L
    private var activeDashcamPath: String? = null
    private val dashcamButtonActionGate = DashcamButtonActionGate()
    private val dashcamButtonActionTimeout = Runnable {
        if (dashcamButtonActionGate.isWaiting) {
            dashcamButtonActionGate.cancel()
            updateState { copy(dashcamButtonActionPending = false,
                dashcamButtonActionError = appContext.getString(R.string.ui_video_save_timeout)) }
        }
    }
    @Volatile private var latestDashcamEventPath: String? = null
    private data class PendingPhoto(val requestId: String, val sessionId: String, val orientationEpoch: Long,
        val sample: PanoramaxLocationSample, val drafts: List<PanoramaxTrafficSignAnnotationDraft>,
        val signEvidence: List<SignCaptureEvidence> = emptyList(), val manual: Boolean = false,
        val inventorySignIds: List<String> = emptyList(), val inventoryEncounterIds: List<String> = emptyList())
    private var annotationOrientationEpoch = 0L
    private var annotationOrientationStartedAt = Instant.MIN
    private var annotationEligibleCaptureIds = emptySet<String>()
    private var activeTrafficSignModelPackForCollection: TrafficSignModelPack? = null
    private val panoramaxSignFilter = SignCaptureFilter()
    private val inventorySignJournal = InventorySignJournal(File(appContext.filesDir, "inventory-signs/encounters.ndjson"))
    private val inventorySignRuntime = InventorySignRuntime(inventorySignJournal::append)
    private var inventorySignDatabase: InventorySignDatabase? = null
    private var inventorySignDatabaseIdentity: String? = null
    @Volatile private var inventoryCaptureSignIds: List<String> = emptyList()

    private var pendingPhoto: PendingPhoto? = null
    private var latestAnnotationDrafts: List<PanoramaxTrafficSignAnnotationDraft> = emptyList()
    private var panoramaxCaptureSessionId: String? = null
    private var panoramaxLastCaptureSample: PanoramaxLocationSample? = null
    private var panoramaxCaptureInFlight = false
    private var lastManualPhotoRequestAt: Instant? = null
    private var reconciledManualPhotoCameraDemand = false
    private var startupLogRetryClears = false
    private var startupLogTaskRunning = false
    private var pendingStartupData: PendingStartupData? = null
    private var isStartupWaitingForSpeechModel = false
    private var isGermanSpeechModelCheckInFlight = false
    private var shouldResumeSpeedCaptureAfterSpeechModelReady = false
    private var confirmationToneGenerator: ToneGenerator? = null
    private val speedCapturePromptFallbackRunnable = Runnable {
        if (isAwaitingSpeedCapturePromptCompletion) {
            isAwaitingSpeedCapturePromptCompletion = false
            scheduleSpeedCaptureListeningStart()
        }
    }
    private val speedCaptureListeningStartRunnable = Runnable {
        if (uiState.speedCaptureMode == SpeedCaptureModeState.SPEAKING_PROMPT) {
            startSpeedCaptureListening()
        }
    }

    private var journalVideoSession:String?=null
    private val journalVideoSessions=mutableMapOf<String,String>()
    private var journalDrivingUseRequested=false
    private val journalLocationListener=object : LocationListener {
        override fun onLocationChanged(location: Location) {
            tripJournal.location(location)
        }
    }
    /** GPS-only journal use has no dependency on bundle/model bootstrap. OS grants are never requested here. */
    internal fun startJournalDrivingUse() {
        if(uiState.appScreenshotState!=null || shouldPresentOnboarding() || isDisposed.get()) return
        journalDrivingUseRequested=true
        tripJournal.start()
        if(!isDriving && applicationActive && hasFineLocationPermission()) {
            runCatching { locationManager.removeUpdates(journalLocationListener) }
            locationManager.getProviders(true).filter { it == LocationManager.GPS_PROVIDER || it == "fused" }.forEach { provider ->
                try {
                    locationManager.requestLocationUpdates(provider, 1_000L, 0f, journalLocationListener, Looper.getMainLooper())
                } catch (_: SecurityException) {
                    // Location permission can be revoked while the journal is starting.
                } catch (_: IllegalArgumentException) {
                    // The provider can disappear before registration.
                }
            }
        }
    }

    private val locationListener = object : LocationListener {
        override fun onLocationChanged(location: Location) {
            if (!isDriving || !hasFineLocationPermission() || location.provider == LocationManager.NETWORK_PROVIDER) {
                return
            }
            consumeLocation(location)
        }

        override fun onProviderEnabled(provider: String) = Unit

        override fun onProviderDisabled(provider: String) = Unit

        @Deprecated("Deprecated in Java")
        override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) = Unit
    }

    /** Network provider uses Wi-Fi/cell positioning on Android. It is useful
     * for administrative context only; it must never drive speed matching or
     * Panoramax capture. */
    private val coarseLocationListener = object : LocationListener {
        override fun onLocationChanged(location: Location) {
            if (isDriving) {
                consumeCoarseLocation(location)
            }
        }

        override fun onProviderEnabled(provider: String) = Unit

        override fun onProviderDisabled(provider: String) = Unit

        @Deprecated("Deprecated in Java")
        override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) = Unit
    }

    // Match iPhone: moving this experimental preview into Diagnostics resets it
    // once, then preserves any later explicit opt-in across launches.
    private val initialShowDetectedLanes = run {
        if (!preferences.getBoolean("youspeed.drive_recorder.lane_diagnostics_opt_in_v1", false)) {
            preferences.edit().putBoolean("youspeed.drive_recorder.show_detected_lanes", false)
                .putBoolean("youspeed.drive_recorder.lane_diagnostics_opt_in_v1", true).apply()
        }
        preferences.getBoolean("youspeed.drive_recorder.show_detected_lanes", false)
    }

    var uiState by mutableStateOf(
        ConsumerUiState(
            debugLoggingEnabled = preferences.getBoolean(DebugLogPersistence.PREFERENCE_KEY, true),
            legalText = assetReader.readTextOrEmpty("legal.txt"),
            audioAlertsEnabled = preferences.getBoolean(KEY_AUDIO_ALERTS_ENABLED, true),
            audioAlertThresholdKmh = preferences.getInt(KEY_AUDIO_ALERT_THRESHOLD, 8).coerceIn(0, 80),
            hideWelcomeScreen = preferences.getBoolean(KEY_HIDE_WELCOME, false),
            manualOrientation = ManualOrientation.fromStorageValue(preferences.getString(KEY_MANUAL_ORIENTATION, null)),
            onboardingCompleted = preferences.getBoolean(OnboardingPolicy.COMPLETED_KEY, false),
            onboardingStep = preferences.getInt(OnboardingPolicy.STEP_KEY, 0).coerceIn(0, OnboardingPolicy.LAST_STEP),
            onboardingSelectedMapId = preferences.getString("youspeed.onboarding.selected_map", null),
            onboardingLocationRequested = preferences.getBoolean("youspeed.onboarding.location_requested", false),
            preciseLocationGranted = hasFineLocationPermission(),
            gpsLogPath = gpsLogFile().absolutePath,
            matchLogPath = matchLogFile().absolutePath,
            runtimeDiagnosticsLogPath = runtimeDiagnosticsLogFile().absolutePath,
            bundleDownloadSections = buildBundleDownloadSections(),
            dataManagerSelectedRegionId = preferences.getString("youspeed.data_manager.selected_region", null),
            configuredManifestEndpointCount = manifestEndpoints.size,
            configuredManifestCountryCodes = manifestCountryCodes(),
            activePenaltyRules = ActivePenaltyRules.unavailable(),
            appScreenshotState = launchScreenshotState,
            matcherDebugProfile = initialMatcherDebugProfile,
            trafficSignRecognitionEnabled = preferences.getBoolean(KEY_TRAFFIC_SIGN_RECOGNITION_ENABLED, false),
            otherTrafficSignDisplayEnabled = preferences.getBoolean(KEY_OTHER_TRAFFIC_SIGN_DISPLAY_ENABLED, false),
            showDetectedLanes = initialShowDetectedLanes,
            trafficSignRecognitionIndependentEnabled = preferences.getBoolean("youspeed.drive_recorder.tsr_independent_enabled", false),
            trafficSignFeedbackMode = TrafficSignFeedbackMode.fromStorageValue(preferences.getString("youspeed.drive_recorder.tsr_feedback_mode", null)),
            panoramaxRecognizedSignsOnly = preferences.getBoolean("youspeed.panoramax.recognized_signs_only", false) && !preferences.getBoolean("youspeed.panoramax.inventory_signs_only", false),
            panoramaxInventorySignsOnly = preferences.getBoolean("youspeed.panoramax.inventory_signs_only", false),
            inventorySignLogPath = File(appContext.filesDir, "inventory-signs/encounters.ndjson").absolutePath,
            panoramaxTriggerMode = runCatching { PanoramaxCaptureTriggerMode.valueOf(preferences.getString("youspeed.panoramax.trigger_mode", "DISTANCE")!!) }.getOrDefault(PanoramaxCaptureTriggerMode.DISTANCE),
            panoramaxMinimumDistanceMeters = preferences.getFloat("youspeed.panoramax.minimum_distance", 25f).toDouble().coerceIn(10.0, 90.0),
            panoramaxMinimumIntervalSeconds = preferences.getFloat("youspeed.panoramax.minimum_interval", 5f).toDouble().coerceIn(5.0, 240.0),
            panoramaxUnlimitedStorage = preferences.getBoolean("youspeed.panoramax.unlimited_storage", false),
            panoramaxStorageLimitMB = preferences.getFloat("youspeed.panoramax.storage_limit_mb", 1000f).toDouble().coerceIn(100.0, 10000.0),
            panoramaxDeleteUploadedImages = preferences.getBoolean("youspeed.panoramax.delete_uploaded", false),
            panoramaxCaptureEnabled = panoramaxCaptureEnabled,
            dashcamRecordings = listDashcamRecordings(),
            trafficSignGeneration = trafficSignGeneration.get(),
        ),
    )
        private set

    init {
        rootDir.mkdirs()
        ensureRuntimeDiagnosticsLogExists()
        runCatching {
            ensureDrivingLogsExist()
        }.onFailure { error ->
            appendRuntimeDiagnosticEvent(
                event = "driving_logs_startup_prepare_failed",
                details = mapOf(
                    "pid" to Process.myPid(),
                    "error" to (error.message ?: error.javaClass.simpleName),
                ),
            )
        }
        installCrashObserverIfNeeded()
        appendRuntimeDiagnosticEvent(
            event = "session_init",
            details = mapOf(
                "pid" to Process.myPid(),
                "screenshotState" to launchScreenshotState?.rawValue,
            ),
        )
        preparePanoramaxStorage()
        if (launchScreenshotState != null) {
            updateState { copy(startupLogReviewState = StartupLogReviewState.COMPLETE) }
            configureForScreenshotMode(launchScreenshotState)
        } else {
            checkStartupLogs()
            drivingControlPostureMotion.start()
        }
    }

    fun bindHost(host: ConsumerHost) {
        this.host = host
        host.applyManualOrientation(uiState.manualOrientation)
        reconcileTrafficSignCamera()
    }

    fun dispose() {
        cancelVisionDismissalListening()
        supplementaryExpiry?.let(mainHandler::removeCallbacks)
        cameraSecondaryExpiry?.let(mainHandler::removeCallbacks)
        inventorySecondaryExpiry?.let(mainHandler::removeCallbacks)
        dashcamButtonActionGate.cancel()
        mainHandler.removeCallbacks(dashcamButtonActionTimeout)
        mainHandler.removeCallbacks(penaltyCountryExpiry)
        if (!isDisposed.compareAndSet(false, true)) {
            return
        }
        drivingControlPostureMotion.stop()
        panoramaxUploader.close()
        stopDriving()
        signCollection.close()
        runCatching { inventorySignRuntime.finish(clock.instant()) }
        runCatching { inventorySignDatabase?.close() }
        inventorySignDatabase = null
        runCatching { locationManager.removeUpdates(firstLocationListener) }
        mainHandler.removeCallbacks(speedCapturePromptFallbackRunnable)
        mainHandler.removeCallbacks(speedCaptureListeningStartRunnable)
        appendRuntimeDiagnosticEvent(
            event = "session_dispose",
            details = mapOf(
                "pid" to Process.myPid(),
                "driveStatus" to uiState.driveStatus,
            ),
        )
        closeLookupService(reason = "controller_dispose")
        lookupWorker.close()
        stopActiveSpeedCaptureRecognition(clearStatus = false)
        closeBundledVoskModel()
        stopSpeech()
        textToSpeech?.shutdown()
        textToSpeech = null
        confirmationToneGenerator?.release()
        confirmationToneGenerator = null
        // Wrapped work is skipped after disposal. Scoped capture finalizers
        // still run after an in-flight JPEG, without making the UI wait.
        executor.shutdown()
        panoramaxStorageWorker.close()
        dataManagerMetadataExecutor.shutdownNow()
        trafficSignDeliveryExecutor.shutdownNow()
        diagnosticsExecutor.shutdown()
    }

    fun checkStartupLogs(clear: Boolean = false) {
        if (isDisposed.get() || startupLogTaskRunning ||
            uiState.startupLogReviewState == StartupLogReviewState.COMPLETE) return
        startupLogTaskRunning = true
        startupLogRetryClears = clear
        updateState { copy(startupLogReviewState = if (clear) StartupLogReviewState.CLEARING
            else StartupLogReviewState.CHECKING, startupLogError = "") }
        submitBackgroundTask {
            val result = runCatching {
                debugLogPersistence.withLock {
                    val directory = File(rootDir, "logs")
                    if (clear) {
                        StartupLogStore.clear(directory)
                        ensureDrivingLogsExist()
                    }
                    StartupLogStore.totalBytes(directory)
                }
            }
            mainHandler.post {
                if (isDisposed.get()) return@post
                startupLogTaskRunning = false
                result.fold(onSuccess = { bytes ->
                    if (!clear && StartupLogStore.requiresReview(bytes)) {
                        updateState { copy(startupLogReviewState = StartupLogReviewState.CHOICE) }
                    } else {
                        finishStartupLogReview()
                    }
                }, onFailure = { error ->
                    updateState { copy(startupLogReviewState = StartupLogReviewState.FAILED,
                        startupLogError = error.message ?: error.javaClass.simpleName) }
                })
            }
        }
    }

    fun retryStartupLogReview() = checkStartupLogs(clear = startupLogRetryClears)

    fun keepStartupLogs() {
        if (uiState.startupLogReviewState !in setOf(StartupLogReviewState.CHOICE,
                StartupLogReviewState.FAILED)) return
        finishStartupLogReview()
    }

    private fun finishStartupLogReview() {
        updateState { copy(startupLogReviewState = StartupLogReviewState.COMPLETE) }
        beginStartupDataLoadIfNeeded()
    }

    fun beginStartupDataLoadIfNeeded(force: Boolean = false) {
        if (uiState.startupLogReviewState != StartupLogReviewState.COMPLETE) return
        if (isDisposed.get()) {
            return
        }
        if (!force && uiState.startupDataState == StartupDataState.READY) {
            return
        }
        pendingStartupData = null
        isStartupWaitingForSpeechModel = false
        updateState {
            copy(
                startupDataState = StartupDataState.LOADING,
                startupProgress = 0.08,
                startupDetail = ConsumerRuntimeText.STARTUP_PREPARING.text(),
                lastError = "",
                speedCaptureMode = SpeedCaptureModeState.IDLE,
                speedCaptureTranscript = "",
                localObservationStatus = "",
            )
        }
        submitBackgroundTask {
            try {
                bootstrapBundledSeedIfNeeded()
                refreshDownloadedBundleInventory()
                val observations = localObservationStore.fetchObservations(limit = 500)
                localSpeedOverridesByWayId = resolveLocalSpeedOverrides(observations)
                localSpeedOverrideValuesByWayId = resolveLocalSpeedOverrideValues(observations)
                val active = bootstrapper.activeState()
                // Resolve migration before READY makes a user-initiated download possible.
                // Persist false as well: the first new download must not skip the later steps.
                if (!preferences.contains(OnboardingPolicy.COMPLETED_KEY)) {
                    preferences.edit().putBoolean(OnboardingPolicy.COMPLETED_KEY,
                        OnboardingPolicy.migrateCompletion(null, OnboardingPolicy.hasUsableMap(
                            active?.bundleVersion ?: "none", active?.dbPath?.let { File(it).isFile } == true,
                        ))).apply()
                }
                replaceLookupService(
                    active?.dbPath,
                    preferredCountryCode = active?.countryCode,
                    reason = "startup_prepare",
                )
                pendingStartupData = PendingStartupData(
                    startupDetail = when {
                        active?.bundleVersion == "seed" -> ConsumerRuntimeText.STARTUP_SEED_READY.text()
                        active?.dbPath?.isNotBlank() == true -> ConsumerRuntimeText.STARTUP_READY.text()
                        else -> ConsumerRuntimeText.STARTUP_NO_MAP.text()
                    },
                    activeBundleVersion = active?.bundleVersion ?: "none",
                    activeDBPath = active?.dbPath ?: "",

                    syncStatus = when {
                        active?.bundleVersion == "seed" -> "seed_only"
                        active?.dbPath?.isNotBlank() == true -> "ready_fullDownload"
                        else -> "not_synced"
                    },
                    localObservations = observations,
                )
                isStartupWaitingForSpeechModel = true
                postState {
                    copy(
                        startupDataState = StartupDataState.LOADING,
                        startupProgress = 0.62,
                        startupDetail = ConsumerRuntimeText.SPEECH_MODEL_PREPARING_SHORT.text(),
                        activeBundleVersion = active?.bundleVersion ?: "none",
                        activeDBPath = active?.dbPath ?: "",

                        syncStatus = when {
                            active?.bundleVersion == "seed" -> "seed_only"
                            active?.dbPath?.isNotBlank() == true -> "ready_fullDownload"
                            else -> "not_synced"
                        },
                        localObservations = observations,
                        driveStatus = "stopped",
                    )
                }
                mainHandler.post {
                    ensureGermanSpeechModelPrepared(force = true, userInitiated = false)
                }
            } catch (error: Exception) {
                pendingStartupData = null
                isStartupWaitingForSpeechModel = false
                postState {
                    copy(
                        startupDataState = StartupDataState.FAILED,
                        startupProgress = 1.0,
                        startupDetail = ConsumerRuntimeText.STARTUP_FAILED.text(),
                        lastError = error.message ?: error.javaClass.simpleName,
                    )
                }
            }
        }
    }

    fun retryStartupDataPreparation() {
        beginStartupDataLoadIfNeeded(force = true)
    }

    fun hasUsableOnboardingMap(): Boolean = hasUsableOnboardingMap(uiState)

    private fun hasUsableOnboardingMap(state: ConsumerUiState): Boolean = OnboardingPolicy.hasUsableMap(
        state.activeBundleVersion,
        state.activeDBPath.takeIf { it.isNotBlank() }?.let { File(it).let { db -> db.isFile && db.length() > 0 } } == true,
    ) || (state.startupDataState == StartupDataState.READY &&
        state.downloadedBundleLatestVersionByRegion.values.any { OnboardingPolicy.hasUsableMap(it, true) })

    fun shouldPresentOnboarding(): Boolean = uiState.appScreenshotState == null &&
        uiState.startupDataState == StartupDataState.READY &&
        OnboardingPolicy.requiresSetup(uiState.onboardingCompleted, hasUsableOnboardingMap())

    fun advanceOnboarding() {
        refreshOnboardingPermissions()
        if (!OnboardingPolicy.canAdvance(uiState.onboardingStep, hasUsableOnboardingMap(), uiState.preciseLocationGranted)) return
        if (uiState.onboardingStep == OnboardingPolicy.LAST_STEP) {
            preferences.edit().putBoolean(OnboardingPolicy.COMPLETED_KEY, true).apply()
            updateState { copy(onboardingCompleted = true, onboardingLocating = false) }
            firstLocationRequested = false
            runCatching { locationManager.removeUpdates(firstLocationListener) }
        } else {
            setOnboardingStep(uiState.onboardingStep + 1)
        }
    }

    fun goBackInOnboarding() = setOnboardingStep(uiState.onboardingStep - 1)

    private fun setOnboardingStep(step: Int) {
        val next = OnboardingPolicy.resumedStep(step, hasUsableOnboardingMap())
        preferences.edit().putInt(OnboardingPolicy.STEP_KEY, next).apply()
        updateState { copy(onboardingStep = next) }
    }

    fun canReplayOnboarding(): Boolean = !driveRecorderEnabled && !DriveRecorderPolicy.isActive(uiState.driveRecorderState)

    fun replayOnboarding(): Boolean {
        if (!canReplayOnboarding()) return false
        stopDriving()
        preferences.edit().putBoolean(OnboardingPolicy.COMPLETED_KEY, false).putInt(OnboardingPolicy.STEP_KEY, 0).apply()
        updateState { copy(onboardingCompleted = false, onboardingStep = 0) }
        return true
    }

    fun pauseDrivingForOnboarding() {
        if (shouldPresentOnboarding() && isDriving) stopDriving()
    }

    fun refreshOnboardingPermissions() {
        val precise = hasFineLocationPermission()
        updateState { copy(preciseLocationGranted = precise,
            driveStatus = if (!isDriving && shouldPresentOnboarding()) "stopped" else driveStatus,
            lastError = if (precise && lastError == ConsumerRuntimeText.LOCATION_DENIED.text()) "" else lastError) }
    }

    fun requestOnboardingLocationPermission() {
        preferences.edit().putBoolean("youspeed.onboarding.location_requested", true).apply()
        updateState { copy(onboardingLocationRequested = true, preciseLocationGranted = hasFineLocationPermission()) }
        if (!hasFineLocationPermission()) host?.requestLocationPermission()
    }

    fun openOnboardingLocationSettings() { host?.openApplicationSettings() }

    fun selectOnboardingMap(id: String) {
        if (isSyncingNow() || uiState.bundleDownloadSections.flatMap { it.options }.none { it.id == id }) return
        firstLocationRequested = false
        locationSuggestionGeneration++
        runCatching { locationManager.removeUpdates(firstLocationListener) }
        preferences.edit().putString("youspeed.onboarding.selected_map", id).apply()
        updateState { copy(onboardingSelectedMapId = id, onboardingLocating = false, lastError = "") }
    }

    fun downloadOnboardingMap() {
        val selected = uiState.bundleDownloadSections.flatMap { it.options }
            .firstOrNull { it.id == uiState.onboardingSelectedMapId } ?: return
        downloadSelectedBundle(selected, firstLocationSetup = true)
    }

    fun useLocationForOnboarding() {
        if (isSyncingNow()) return
        firstLocationRegion = null
        firstLocationRequested = true
        preferences.edit().putBoolean("youspeed.onboarding.location_requested", true).apply()
        updateState { copy(onboardingLocationRequested = true, onboardingLocating = true,
            onboardingSuggestedMapId = null, firstLocationPackStatus = appContext.getString(R.string.onboarding_locating)) }
        if (hasLocationPermission()) requestFirstLocation() else host?.requestLocationPermission()
    }

    @SuppressLint("MissingPermission")
    private fun requestFirstLocation() {
        if (!firstLocationRequested || !hasLocationPermission() || isDisposed.get() || uiState.appScreenshotState != null) return
        val generation = ++locationSuggestionGeneration
        runCatching { locationManager.removeUpdates(firstLocationListener) }
        for (provider in locationManager.getProviders(true).filter { it != LocationManager.PASSIVE_PROVIDER }) {
            if (!firstLocationRequested) break
            runCatching { locationManager.getLastKnownLocation(provider) }.getOrNull()?.let(::discoverPacks)
            if (!firstLocationRequested) break
            runCatching { locationManager.requestLocationUpdates(provider, 1000L, 0f, firstLocationListener, Looper.getMainLooper()) }
        }
        mainHandler.postDelayed({
            if (generation == locationSuggestionGeneration && firstLocationRequested && uiState.onboardingLocating) {
                firstLocationRequested = false
                runCatching { locationManager.removeUpdates(firstLocationListener) }
                updateState { copy(onboardingLocating = false,
                    firstLocationPackStatus = appContext.getString(R.string.onboarding_location_unavailable)) }
            }
        }, 30_000)
    }

    fun retryFirstLocationSetup() = useLocationForOnboarding()

    private fun discoverPacks(location: Location) {
        if (!isDriving && !firstLocationRequested) return
        val countryCode = penaltyCountrySelection.update(regionalPackCatalog, location.latitude, location.longitude,
            if (location.hasAccuracy()) location.accuracy.toDouble() else Double.NaN,
            location.time / 1000.0, clock.millis() / 1000.0)
        applyPenaltyCountry(countryCode, "location_fix", location)
        val expirySeconds = penaltyCountrySelection.expiryTimestampSeconds
        if (penaltyCountrySelection.lastUpdateAcceptedNewFix || expirySeconds == null) mainHandler.removeCallbacks(penaltyCountryExpiry)
        if (penaltyCountrySelection.lastUpdateAcceptedNewFix && expirySeconds != null) {
            val remainingValidityMs = (expirySeconds * 1000.0 - clock.millis()).toLong().coerceAtLeast(1L)
            mainHandler.postDelayed(penaltyCountryExpiry, remainingValidityMs)
        }
        if (!location.hasAccuracy() || !FirstLocationPackPolicy.acceptsFix(location.latitude, location.longitude,
                location.accuracy.toDouble(), location.time / 1000.0, clock.millis() / 1000.0)) return
        val catalog = regionalPackCatalog ?: run {
            updateState { copy(firstLocationPackStatus = ConsumerRuntimeText.REGION_CATALOG_MISSING.text()) }
            return
        }
        val matches = catalog.matches(location.longitude, location.latitude)
        val country = countryPackSelection.update(matches.map { it.country }.toSet(), location.time / 1000.0)
        AndroidTrafficSignModelPackSelection.availableCountryCode(country)?.let {
            host?.selectTrafficSignModel(it, "location_country")
        }
        val state = countryPackRegistry?.decision(country, "android", BuildConfig.VERSION_NAME.removeSuffix("-debug"),
            android.os.Build.VERSION.SDK_INT.toString(), now = clock.millis() / 1000)?.state
        val prefix = country?.let { ConsumerRuntimeText.MODEL_COUNTRY_PREFIX.text(it) } ?: ConsumerRuntimeText.MODEL_PREFIX.text()
        updateState { copy(countryModelPackStatus = prefix + if (state == "country_unresolved")
            ConsumerRuntimeText.MODEL_COUNTRY_UNCLEAR.text() else ConsumerRuntimeText.MODEL_DOWNLOAD_UNAVAILABLE.text()) }
        if (!firstLocationRequested) return
        firstLocationRegion = matches.firstOrNull()
        val option = firstLocationRegion?.let { region ->
            uiState.bundleDownloadSections.flatMap { it.options }.firstOrNull { it.id == region.id }
        }
        firstLocationRequested = false
        runCatching { locationManager.removeUpdates(firstLocationListener) }
        if (option == null) {
            updateState { copy(onboardingLocating = false,
                firstLocationPackStatus = appContext.getString(R.string.onboarding_location_unavailable)) }
        } else {
            preferences.edit().putString("youspeed.onboarding.selected_map", option.id).apply()
            updateState { copy(onboardingLocating = false, onboardingSuggestedMapId = option.id,
                onboardingSelectedMapId = option.id,
                firstLocationPackStatus = appContext.getString(R.string.onboarding_suggested_map, option.displayName)) }
        }
    }

    private fun updateBundledSpeedReference(id:String,value:SpeedReferenceValue?) = updateBundledSpeedReference(id,value,null,null)
    private fun updateBundledSpeedReference(id: String, value: SpeedReferenceValue?,rule:ConditionalSpeedRules.Reevaluation?,evaluation:ConditionalSpeedRules.Result?) {
        latestBundleReference = id to value
        val envelope=if(rule!=null) conditionalBundleApplicability(rule,evaluation ?: rule.evaluate(clock.millis()),clock.millis())
            else mapOf("status" to "applicable","context_revision" to 0,"conditions" to emptyList<Any>())
        speedReference.bundle(id, value,envelope)
    }

    private fun reevaluateConditionalClock() {
        val minute = Math.floorDiv(clock.millis(), 60_000L)
        if (conditionalClockMinute == minute) return
        conditionalClockMinute = minute
        synchronized(trafficSignStateLock) {
            val context = conditionalClockContext ?: return
            if (!isDriving || context.path != uiState.activeDBPath || context.way != uiState.limitWayId || context.generation != trafficSignGeneration.get()) {
                conditionalClockContext = null
                return
            }
            val result = context.rule.evaluate(clock.millis())
            conditionalClockContext = context.copy(evaluation = result)
            val value = if (result.unlimited) SpeedReferenceValue("unlimited") else result.kmh?.let { SpeedReferenceValue("numeric", it) }
            updateBundledSpeedReference("${uiState.activeBundleVersion}:${context.way}", value,context.rule,result)
            appendRuntimeDiagnosticEvent("conditional_speed_clock", mapOf("way" to context.way, "unresolved" to result.unresolved, "reason" to result.reason))
        }
    }

    private fun refreshCameraDaylight() {
        if (uiState.appScreenshotState != null) return
        val allowed = SolarDaylight.permitsCameraTSR(uiState.currentLatitude, uiState.currentLongitude, clock.instant())
        val daylightReason = if (allowed) "daylight" else if (uiState.currentLatitude == null || uiState.currentLongitude == null) "unknown_location" else "night"
        if (daylightReason != cameraDaylightDiagnosticReason) {
            cameraDaylightDiagnosticReason = daylightReason
            appendRuntimeDiagnosticEvent("camera_daylight", mapOf("allowed" to allowed,
                "reason" to daylightReason,
                "recognitionSelected" to uiState.trafficSignRecognitionEnabled))
        }
        if (allowed == cameraTSRDaylightAllowed) return
        cameraTSRDaylightAllowed = allowed
        daylightTransitionGeneration++
        if (!allowed) {
            speedReference.pipelineAuthorityWithdrawn("night-$daylightTransitionGeneration")
            val (id, value) = latestBundleReference
            speedReference.bundle(id, value)
        }
        invalidateTrafficSignGeneration(clearAssertion = true, reason = if (allowed) "daylight_resumed" else "night_paused",
            permitWrites = isTrafficSignRecognitionRuntimeEnabled())
        reconcileTrafficSignCamera("daylight_changed")
        updateState { this }
    }

    internal fun isTrafficSignRecognitionRuntimeEnabled(): Boolean = cameraTSRDaylightAllowed && !shouldPresentOnboarding() && DriveRecorderPolicy.shouldRunRecognition(
        uiState.trafficSignRecognitionEnabled, uiState.trafficSignRecognitionIndependentEnabled,
        driveRecorderEnabled, isDriving, applicationActive,
    )

    internal fun isDriveRecorderSessionActive(): Boolean = driveRecorderEnabled && isDriving && applicationActive
    internal fun isDashcamRecordingEnabled(): Boolean = isDriveRecorderSessionActive() && uiState.dashcamRecordingEnabled
    internal fun isPanoramaxCaptureEnabled(): Boolean = !shouldPresentOnboarding() &&
        DriveRecorderPolicy.shouldRunAutomaticPhotos(panoramaxCaptureEnabled, isDriving, applicationActive,
            !uiState.panoramaxMaintenanceInProgress)

    /** Reserve a still output up front, before a movie can start, even with automatic photos off. */
    internal fun isPhotoOutputRequested(): Boolean = !isDisposed.get() && !shouldPresentOnboarding() &&
        uiState.appScreenshotState == null && uiState.startupDataState == StartupDataState.READY &&
        isDriving && applicationActive && hasCameraPermission()

    private fun isManualPhotoCameraRequested(): Boolean = isPhotoOutputRequested() &&
        (DrivingPhotoCapturePolicy.isVisible(uiState.currentSpeedKmh) ||
            synchronized(captureLock) { panoramaxCaptureInFlight })

    private fun isPhotoCaptureSessionEnabled(): Boolean = isPhotoOutputRequested() &&
        !uiState.panoramaxMaintenanceInProgress &&
        (panoramaxCaptureEnabled || isManualPhotoCameraRequested())

    private fun reconcilePhotoCaptureSession() {
        if (isManualPhotoCameraRequested() != reconciledManualPhotoCameraDemand)
            reconcileTrafficSignCamera("manual_photo_motion")
        else if (isPhotoCaptureSessionEnabled()) ensurePanoramaxCaptureSessionIfCameraActive()
        else endPanoramaxCaptureSession()
    }

    internal fun onPanoramaxPhotoOutputReadyChanged(ready: Boolean) {
        updateState { copy(panoramaxPhotoOutputReady = ready) }
        if (ready) ensurePanoramaxCaptureSessionIfCameraActive()
    }

    internal fun canCaptureDrivingPhoto(now: Instant = clock.instant()): Boolean = synchronized(captureLock) {
        DrivingPhotoCapturePolicy.isReady(
            speedKmh = uiState.currentSpeedKmh, sessionActive = isPhotoCaptureSessionEnabled() && host != null,
            cameraReady = uiState.trafficSignCameraRuntimeState == TrafficSignCameraRuntimeState.ACTIVE,
            photoOutputReady = uiState.panoramaxPhotoOutputReady,
            batchReady = panoramaxCaptureSessionId != null && uiState.panoramaxCaptureBatchReady,
            storageReady = appContext.filesDir.usableSpace >= DrivingPhotoCapturePolicy.MINIMUM_FREE_BYTES,
            captureInFlight = panoramaxCaptureInFlight, sample = currentPanoramaxLocationSample(),
            now = now, lastManualRequestAt = lastManualPhotoRequestAt,
        )
    }

    /** Intentionally bypasses performButtonAction: a still must never stop an ongoing movie. */
    fun captureDrivingPhoto(): Boolean = capturePanoramaxPhoto(emptyList(), manual = true)

    internal fun laneAdmission(thermallyPaused: Boolean): LaneAdmission = LaneAdmission(
        enabled = uiState.showDetectedLanes && lanePreviewVisible && lanePreviewGeometry != null &&
            isDashcamRecordingEnabled() && uiState.driveRecorderDashcamActive &&
            uiState.driveRecorderState == DriveRecorderState.RECORDING,
        scope = lanePreviewScope,
        thermallyPaused = thermallyPaused,
    )

    fun setShowDetectedLanes(enabled: Boolean) {
        if (uiState.showDetectedLanes == enabled) return
        preferences.edit().putBoolean("youspeed.drive_recorder.show_detected_lanes", enabled).apply()
        updateState { copy(showDetectedLanes = enabled) }
        clearLanePreview()
        reconcileTrafficSignCamera(reason = "lane_overlay_toggle")
    }

    internal fun setLanePreviewVisible(visible: Boolean) {
        if (lanePreviewVisible == visible) return
        lanePreviewVisible = visible
        clearLanePreview()
        appendCaptureConfigurationDiagnostic("lane_preview_visibility")
    }

    internal fun setLanePreviewGeometry(geometry: LanePreviewGeometry?) {
        if (lanePreviewGeometry == geometry) return
        lanePreviewGeometry = geometry
        clearLanePreview()
    }

    private fun clearLanePreview() {
        lanePreviewScope++
        roadPreview.set(null)
        lanePreviewSource = null
        legacyLanePresentation.reset()
        roadPathSession.invalidateOverlay()
        lanePreviewSession.invalidateOverlay()
        laneRuntimeSnapshot = LaneRuntimeSnapshot()
        lanePaintMetric = null
    }

    internal fun lanePreviewSourceScope(): Long? = lanePreviewScope.takeIf {
        applicationActive && ((lanePreviewVisible && uiState.showDetectedLanes && isDriveRecorderSessionActive()) ||
            isTrafficSignRecognitionRuntimeEnabled())
    }

    internal fun onLanePreviewSource(source: LanePreviewSourceGeometry) {
        if (source.scope == lanePreviewSourceScope()) lanePreviewSource = source
    }

    internal fun lanePresentationDecision(source: LanePreviewSourceGeometry?, matureCount: Int,
        staleObserved: Boolean, nowNanos: Long): LanePreviewPresentationDecision = LanePreviewPresentationPolicy.decide(
        uiState.showDetectedLanes, lanePreviewVisible && lanePreviewGeometry != null,
        applicationActive && isDriveRecorderSessionActive(), lanePreviewScope, source, null,
        matureCount, staleObserved, nowNanos)

    internal fun onLanePresentationPainted(decision: LanePreviewPresentationDecision,
        source: LanePreviewSourceGeometry?, observedCount: Int) {
        val now = SystemClock.elapsedRealtimeNanos()
        val key = "${decision.mode}:${decision.reason}:$lanePreviewScope:${visualRoadCalibration?.revision}"
        if (now - lanePresentationDiagnosticAt < 500_000_000L ||
            (key == lanePresentationDiagnosticKey && now - lanePresentationDiagnosticAt < 5_000_000_000L)) return
        lanePresentationDiagnosticKey = key
        lanePresentationDiagnosticAt = now
        appendRuntimeDiagnosticEvent("lane_overlay_presentation", mapOf(
            "mode" to decision.mode.name.lowercase(), "reason" to decision.reason,
            "preview_scope" to lanePreviewScope, "calibration_revision" to visualRoadCalibration?.revision,
            "observed_boundary_count" to observedCount, "reference_line_count" to decision.referenceLines.size,
            "reference_alpha" to decision.referenceOpacity, "source_width" to source?.geometry?.width,
            "source_height" to source?.geometry?.height, "source_rotation" to source?.geometry?.rotationDegrees,
            "source_age_ms" to source?.let { (now - it.observedAtNanos) / 1e6 }))
    }

    internal fun onLanePreviewPrepared(frame: RoadPathPreparedFrame) {
        val invalidIndices = frame.presentation.visibleBoundaryIndices.count { it !in frame.geometry.boundaries.indices }
        val selected = frame.presentation.selectedBoundaries(frame.geometry.boundaries)
        appendRuntimeDiagnosticEvent("lane_preview_frame", mapOf(
            "frameId" to frame.frameId, "sourceTimestampSeconds" to frame.frame.sourceTimestampSeconds,
            "capturedAtSeconds" to frame.frame.capturedAtSeconds, "preparationMs" to frame.preparationAddedMs,
            "preparationTargetMs" to 50, "preparationTargetExceeded" to frame.performanceTargetExceeded,
            "invalidVisibleBoundaryIndexCount" to invalidIndices,
            "geometryBudgetExceeded" to frame.geometry.budgetExceeded,
            "sourceWidth" to frame.frame.rawWidth, "sourceHeight" to frame.frame.rawHeight,
            "rotationDegrees" to frame.frame.rotationDegrees, "visualCalibrationRevision" to frame.frame.visualCalibration?.revision,
            "motionProjectionEligible" to frame.diagnostics.motionProjectionEligible,
            "motionSourceAgeSeconds" to frame.motionHint.sourceAgeSeconds, "speedMetersPerSecond" to frame.motionHint.speedMetersPerSecond,
            "headingRateDegreesPerSecond" to frame.motionHint.headingRateDegreesPerSecond,
            "overlaySuppressionReason" to frame.publicationSuppressionReason,
            "temporalResetReason" to frame.geometry.temporalResetReason,
            "visibleIds" to if (selected.isEmpty()) emptyList<Long>() else frame.presentation.visibleBoundaryIndices.map { index -> frame.presentation.items.firstOrNull { it.boundaryIndex == index }?.trackId },
            "lanePreparationDiagnostics" to JSONObject(frame.diagnostics.diagnosticJson.toString()),
            "selectionDecisions" to JSONArray(frame.presentation.selectionDecisions.map { JSONObject(it.diagnosticFields) }),
            "paintedSegments" to selected.map { boundary ->
                boundary.observedSegments.ifEmpty { listOf(boundary.points) }.map { it.map { p -> listOf(p.x,p.y) } }
            },
            "boundaryProvenance" to selected.map { it.provenance.name.lowercase() },
            "boundaryEvidenceAgeSeconds" to selected.map { it.evidenceAgeSeconds },
            "boundaries" to selected.map { it.points.map { p -> listOf(p.x,p.y) } }))
    }

    internal fun onLaneDetectionResult(snapshot: LaneRuntimeSnapshot) {
        if (snapshot.scope != lanePreviewScope) return
        val estimate = snapshot.estimate
        if (estimate == null) {
            if (snapshot.state == LanePresentationState.PAUSED) legacyLanePresentation.reset()
            laneRuntimeSnapshot = snapshot
            return
        }
        val sides = listOfNotNull(estimate.left, estimate.right)
        val selection = legacyLanePresentation.update(sides.map {
            RoadBoundaryEvidence(it.points, it.confidence, RoadBoundaryCue.PAINT, it.points.size)
        }, estimate.timestampSeconds, "${snapshot.scope}:${snapshot.geometry}:${visualRoadCalibration?.revision}")
        if (!selection.accepted) return
        val visible = selection.visibleBoundaryIndices.toSet()
        val left = estimate.left?.takeIf { 0 in visible }
        val right = estimate.right?.takeIf { (if (estimate.left == null) 0 else 1) in visible }
        laneRuntimeSnapshot = snapshot.copy(estimate = estimate.copy(left = left, right = right))
    }

    /** Called on the first Canvas draw of each result; does not mutate Compose state. */
    internal fun onLaneOverlayPainted(snapshot: LaneRuntimeSnapshot) {
        if (snapshot.scope != lanePreviewScope || (lanePaintMetric?.scope == snapshot.scope &&
                lanePaintMetric?.frameId == snapshot.frameId)) return
        lanePaintMetric = LanePaintMetric(snapshot.scope, snapshot.frameId,
            (SystemClock.elapsedRealtimeNanos() - snapshot.capturedAtNanos) / 1e6, snapshot.captureAgeEstimated)
    }

    internal fun onLaneDetectionDiagnostics(snapshot: LaneRuntimeSnapshot) {
        appendRuntimeDiagnosticEvent("lane_preview_performance", mapOf(
            "frame_id" to snapshot.frameId, "state" to snapshot.state.name,
            "preprocessing_ms" to snapshot.preprocessingMs, "detection_ms" to snapshot.detectionMs,
            "capture_to_result_ms" to snapshot.captureToResultMs,
            "capture_age_estimated" to snapshot.captureAgeEstimated,
            "result_callback_age_ms" to ((SystemClock.elapsedRealtimeNanos() - snapshot.capturedAtNanos) / 1e6),
            "first_painted_frame_id" to lanePaintMetric?.frameId,
            "first_overlay_paint_age_ms" to lanePaintMetric?.ageMs,
            "first_overlay_paint_age_estimated" to lanePaintMetric?.estimated,
            "preview_scope" to snapshot.scope,
            "image_width" to snapshot.geometry?.width, "image_height" to snapshot.geometry?.height,
            "image_rotation_degrees" to snapshot.geometry?.rotationDegrees,
            "laneCadence" to JSONObject(snapshot.cadence),
            "processed_frames" to snapshot.processedFrames, "replaced_frames" to snapshot.replacedFrames,
            "throttled_frames" to snapshot.throttledFrames,
            "timestamp_rejected_frames" to snapshot.timestampRejectedFrames,
            "window_samples" to snapshot.performance?.sampleCount,
            "completed_frames_per_second" to snapshot.performance?.completedFramesPerSecond,
            "preprocessing_p50_ms" to snapshot.performance?.preprocessing?.p50,
            "preprocessing_p95_ms" to snapshot.performance?.preprocessing?.p95,
            "preprocessing_max_ms" to snapshot.performance?.preprocessing?.maximum,
            "detection_p50_ms" to snapshot.performance?.detection?.p50,
            "detection_p95_ms" to snapshot.performance?.detection?.p95,
            "detection_max_ms" to snapshot.performance?.detection?.maximum,
            "capture_to_result_p50_ms" to snapshot.performance?.captureToResult?.p50,
            "capture_to_result_p95_ms" to snapshot.performance?.captureToResult?.p95,
            "capture_to_result_max_ms" to snapshot.performance?.captureToResult?.maximum,
        ))
    }

    fun canProcessPanoramaxUploads(): Boolean = !driveRecorderEnabled && DriveRecorderPolicy.canProcessPanoramaxUploads(uiState.driveRecorderState) &&
        !uiState.panoramaxMaintenanceInProgress

    fun setDriveRecorderPreviewSurfaceProvider(provider: Preview.SurfaceProvider?) {
        host?.setDriveRecorderPreviewSurfaceProvider(provider)
    }

    fun setApplicationActive(active: Boolean) {
        val wasActive = applicationActive
        if (wasActive != active) clearUpcomingSpeedLimit()
        tripJournal.lifecycle(active)
        applicationActive = active
        if(!active) runCatching { locationManager.removeUpdates(journalLocationListener) }
        else if(journalDrivingUseRequested) startJournalDrivingUse()
        if (uiState.appScreenshotState == null && !isDisposed.get()) {
            if (active) drivingControlPostureMotion.start() else drivingControlPostureMotion.stop()
        }
        if (active) {
            refreshOnboardingPermissions()
            if (uiState.onboardingLocating) requestFirstLocation()
        }
        if (active) refreshCameraDaylight()
        if (wasActive == active) return
        // Deterministic screenshot signs survive foreground transitions, as on iPhone.
        if (uiState.appScreenshotState != null) return
        clearLanePreview()
        invalidateTrafficSignGeneration(clearAssertion = true, reason = "application_lifecycle", permitWrites = active && isTrafficSignRecognitionRuntimeEnabled())
        if (!active) {
            calibrationCameraRequested = false
            calibrationVisible = false
            calibrationPreview = null
            dashcamButtonActionGate.cancel()
            mainHandler.removeCallbacks(dashcamButtonActionTimeout)
            updateState { copy(dashcamButtonActionPending = false) }
            if (driveRecorderEnabled) stopDriveRecorder()
            if (uiState.onboardingLocating) {
                locationSuggestionGeneration++
                runCatching { locationManager.removeUpdates(firstLocationListener) }
            }
        }
        reconcileTrafficSignCamera()
    }

    private fun updateDrivingControlPosture(angleDegrees: Double?) {
        if (isDisposed.get() || uiState.appScreenshotState != null) return
        phoneScreenAngleDegrees = angleDegrees
        val hasSignal = DrivingControlPosturePolicy.hasSignal(drivingControlObservedAt, drivingControlAccuracy, clock.instant())
        val allowed = DrivingControlPosturePolicy.controlsAllowed(speedControlsAllowed, angleDegrees,
            uiState.currentSpeedKmh, hasSignal)
        val flat = DrivingControlPosturePolicy.isFlat(angleDegrees)
        if (uiState.drivingControlsAllowed == allowed && uiState.drivingControlHasSignal == hasSignal && uiState.phoneIsFlat == flat) return
        updateState { copy(drivingControlsAllowed = allowed, drivingControlHasSignal = hasSignal, phoneIsFlat = flat) }
        if (!allowed && uiState.speedCaptureMode != SpeedCaptureModeState.IDLE) {
            cancelSpeedCapture(reason = null)
        }
    }

    /** General dashboard actions use this gate; the dedicated still shutter deliberately bypasses it. */
    fun performButtonAction(action: () -> Unit) {
        if (isDisposed.get() || dashcamButtonActionGate.isWaiting || !uiState.drivingControlsAllowed) return
        val finalizingPath = activeDashcamPath
        val stopVideo = {
            // Only stop the movie consumer. Photo capture and sign recognition
            // keep their session, camera graph and preferences.
            updateState { copy(dashcamRecordingEnabled = false,
                driveRecorderDashcamTransitioning = finalizingPath != null,
                dashcamButtonActionPending = finalizingPath != null,
                dashcamButtonActionError = null) }
            if (finalizingPath != null) {
                mainHandler.removeCallbacks(dashcamButtonActionTimeout)
                mainHandler.postDelayed(dashcamButtonActionTimeout, 30_000)
            }
            reconcileTrafficSignCamera()
        }
        if (finalizingPath == null && uiState.dashcamRecordingEnabled) stopVideo()
        dashcamButtonActionGate.submit(finalizingPath, stopVideo) {
            if (uiState.drivingControlsAllowed) action()
        }
    }

    fun setManualOrientation(orientation: ManualOrientation) {
        if (orientation == uiState.manualOrientation) return
        performButtonAction {
            withCameraOrientation {
                val confirmedPictogram = uiState.lastTrafficSignPictogram
                synchronized(captureLock) {
                    annotationOrientationEpoch++
                    annotationOrientationStartedAt = clock.instant()
                    latestAnnotationDrafts = emptyList()
                    annotationEligibleCaptureIds = emptySet()
                }
                invalidateTrafficSignGeneration(clearAssertion = false, reason = "manual_orientation",
                    permitWrites = isTrafficSignRecognitionRuntimeEnabled(), preserveDisplay = true)
                preferences.edit().putString(KEY_MANUAL_ORIENTATION, orientation.storageValue).apply()
                // The generic generation guard clears old pictograms on road
                // changes. Restore this semantic display only for a mount change.
                updateState { copy(manualOrientation = orientation, lastTrafficSignPictogram = confirmedPictogram) }
                host?.applyManualOrientation(orientation)
            }
        }
    }

    fun dismissDashcamButtonActionError() {
        updateState { copy(dashcamButtonActionError = null) }
    }

    internal fun setTestDashcamOutputDirectory(directory: File?) {
        check(BuildConfig.DEBUG) { "Test movie destination requires a debug build" }
        if (directory == null) { testDashcamOutputDirectory = null; return }
        check(!driveRecorderEnabled && activeDashcamPath == null && !uiState.driveRecorderDashcamTransitioning)
        val target = directory.canonicalFile
        val root = File(appContext.filesDir, "lane-evaluation").canonicalFile
        check(target.name == "movies" && target.parentFile?.parentFile == root &&
            target.parentFile?.name?.matches(Regex("lane-full-workload-[0-9]+")) == true && target.isDirectory) {
            "Test movie destination must be an existing isolated lane-evaluation run directory"
        }
        testDashcamOutputDirectory = target
    }

    internal fun nextDashcamRecordingFile(): File {
        val directory = if (BuildConfig.DEBUG) testDashcamOutputDirectory ?: dashcamDirectory else dashcamDirectory
        directory.mkdirs()
        return File(directory, "dashcam-${clock.millis()}-${UUID.randomUUID()}.mp4").also {
            if (BuildConfig.DEBUG && directory != dashcamDirectory) isolatedTestDashcamPaths.add(it.absolutePath)
            activeDashcamPath = it.absolutePath
            latestDashcamEventPath = it.absolutePath
        }
    }

    private fun listDashcamRecordings(): List<DashcamRecording> =
        dashcamDirectory.listFiles { file -> file.isFile && file.extension.equals("mp4", ignoreCase = true) }
            .orEmpty()
            .sortedByDescending { it.lastModified() }
            .map { file -> DashcamRecording(file.absolutePath, Instant.ofEpochMilli(file.lastModified()), file.length()) }

    fun toggleDriveRecorder() {
        val stopRequested = driveRecorderEnabled
        performButtonAction { setDriveRecorderEnabledFromButton(!stopRequested) }
    }

    private fun setDriveRecorderEnabledFromButton(enabled: Boolean) {
        if (shouldPresentOnboarding()) return
        if (uiState.appScreenshotState != null || uiState.startupDataState != StartupDataState.READY ||
            uiState.driveRecorderState == DriveRecorderState.STOPPING) return
        if (!enabled) { if (driveRecorderEnabled) stopDriveRecorder(); return }
        if (driveRecorderEnabled) return
        if (panoramaxCaptureEnabled && uiState.panoramaxMaintenanceInProgress) return
        stopPanoramaxUploads()
        latestDashcamEventPath = null
        journalVideoSession=UUID.randomUUID().toString()
        driveRecorderEnabled = true
        clearLanePreview()
        feedbackGate.reset()
        updateState { copy(driveRecorderState = DriveRecorderState.PREPARING, dashcamRecordingEnabled = true,
            driveRecorderStartedAt = clock.instant(), trafficSignRecognitionUnavailable = false) }
        if (!isDriving) startDriving() else reconcileTrafficSignCamera()
        ensurePanoramaxCaptureSessionIfCameraActive()
    }

    private fun stopDriveRecorder() {
        driveRecorderEnabled = false
        clearLanePreview()
        updateState { copy(driveRecorderState = DriveRecorderState.STOPPING, dashcamRecordingEnabled = false,
            driveRecorderPanoramaxActive = false) }
        reconcileTrafficSignCamera()
        if (!uiState.driveRecorderDashcamActive && !uiState.driveRecorderDashcamTransitioning) {
            updateState { copy(driveRecorderState = DriveRecorderState.DISABLED, driveRecorderStartedAt = null) }
        }
    }

    fun toggleDriveRecorderDashcam() {
        if (uiState.driveRecorderState != DriveRecorderState.RECORDING || uiState.driveRecorderDashcamTransitioning) return
        // Capture the intent before the gate stops the current movie. Reading
        // the toggled state afterward would accidentally start a new movie.
        val enabled = !uiState.dashcamRecordingEnabled && activeDashcamPath == null
        performButtonAction {
            if (uiState.driveRecorderState == DriveRecorderState.RECORDING) {
                updateState { copy(dashcamRecordingEnabled = enabled,
                    driveRecorderDashcamTransitioning = enabled) }
                clearLanePreview()
                reconcileTrafficSignCamera()
            }
        }
    }

    fun toggleDriveRecorderTrafficSignRecognition() {
        if (uiState.driveRecorderState != DriveRecorderState.RECORDING) return
        val enabled = !uiState.trafficSignRecognitionEnabled
        performButtonAction { setTrafficSignRecognitionEnabled(enabled) }
    }

    fun setPanoramaxCaptureEnabled(enabled: Boolean) {
        if (panoramaxCaptureEnabled == enabled) return
        panoramaxCaptureEnabled = enabled
        preferences.edit().putBoolean(KEY_PANORAMAX_CAPTURE_ENABLED, enabled).apply()
        updateState { copy(panoramaxCaptureEnabled = enabled) }
        reconcileTrafficSignCamera()
    }

    internal fun currentPanoramaxLocationSample(): PanoramaxLocationSample? {
        val location = latestCaptureLocation?.let(::Location) ?: return null
        if (!location.hasAccuracy() || location.provider == LocationManager.NETWORK_PROVIDER) return null
        return PanoramaxLocationSample(
            latitude = location.latitude, longitude = location.longitude,
            capturedAt = Instant.ofEpochMilli(location.time), accuracyMeters = location.accuracy.toDouble(),
            altitudeMeters = location.altitude.takeIf { location.hasAltitude() && it.isFinite() },
            headingDegrees = location.bearing.toDouble().takeIf { location.hasBearing() && it.isFinite() && it >= 0.0 },
        )
    }

    fun togglePanoramaxCapture() {
        setPanoramaxCaptureEnabled(!panoramaxCaptureEnabled)
    }

    private fun beginPanoramaxCaptureSession() {
        if (!isPhotoCaptureSessionEnabled() || !uiState.panoramaxPhotoOutputReady) return
        val sessionId = synchronized(captureLock) {
            if (panoramaxCaptureSessionId != null) return
            UUID.randomUUID().toString().lowercase(Locale.US).also {
                // Reserve the session before scheduling disk work. Duplicate
                // camera callbacks reuse it; photo persistence runs on the
                // same serial executor after its batch has been created.
                panoramaxCaptureSessionId = it
                panoramaxLastCaptureSample = null
                panoramaxCaptureInFlight = false
            }
        }
        updateState { copy(panoramaxCaptureBatchReady = false, panoramaxPhotoCaptureInFlight = false) }
        if (!submitPanoramaxStorageTask {
            if (synchronized(captureLock) { panoramaxCaptureSessionId != sessionId }) return@submitPanoramaxStorageTask
            tripJournal.bind(sessionId)
            runCatching { panoramaxQueueStore.createBatch(sessionId) }
                .onSuccess {
                    postState { if (synchronized(captureLock) { panoramaxCaptureSessionId == sessionId })
                        copy(panoramaxCaptureBatchReady = true) else this }
                }
                .onFailure { error ->
                    val current = synchronized(captureLock) {
                        if (panoramaxCaptureSessionId != sessionId) false else {
                            panoramaxCaptureSessionId = null
                            panoramaxCaptureInFlight = false
                            pendingPhoto = null
                            true
                        }
                    }
                    if (current) postState { copy(lastError = error.message ?: error.javaClass.simpleName,
                        driveRecorderPanoramaxActive = false, panoramaxCaptureBatchReady = false,
                        panoramaxPhotoCaptureInFlight = false) }
                }
        }) synchronized(captureLock) {
            if (panoramaxCaptureSessionId == sessionId) panoramaxCaptureSessionId = null
        }
    }

    private fun endPanoramaxCaptureSession() {
        val endedSessionId = synchronized(captureLock) {
            val sessionId = panoramaxCaptureSessionId
            panoramaxCaptureSessionId = null
            panoramaxLastCaptureSample = null
            panoramaxCaptureInFlight = false
            pendingPhoto = null
            annotationEligibleCaptureIds = emptySet()
            sessionId
        }
        updateState { copy(panoramaxCaptureBatchReady = false, panoramaxPhotoCaptureInFlight = false) }
        if (endedSessionId == null) return
        try {
            // This scoped finalizer must survive disposal, unlike ordinary
            // background work. It cannot seal a later controller's session.
            panoramaxStorageWorker.execute {
                runCatching {
                    finalizePanoramaxCaptureBatches(endedSessionId)
                    if (!isDisposed.get()) enforcePanoramaxStorageLimit()
                }.onFailure { error ->
                    postState { copy(panoramaxMaintenanceIssue = error.message) }
                }
                if (!isDisposed.get()) refreshPanoramaxBatches()
            }
        } catch (error: RejectedExecutionException) {
            postState { copy(panoramaxMaintenanceIssue = error.message) }
        }
    }

    private fun finalizePanoramaxCaptureBatches(sessionId: String) {
        panoramaxQueueStore.listBatches().filter {
            it.state == PanoramaxBatchState.CAPTURING && it.captureSessionId == sessionId
        }.forEach { batch ->
            panoramaxQueueStore.transitionBatch(batch.batchId, PanoramaxBatchState.AWAITING_REVIEW)
        }
    }

    fun refreshPanoramaxBatches() {
        // updateState/postState lambdas run on main, even when their caller is
        // a worker. Only publish the completed snapshot from that lambda.
        panoramaxGalleryLoader.refresh()
    }

    /**
     * The camera runtime is shared with independent TSR. If it was already active when the
     * recorder was enabled, there is no new ACTIVE callback to create the Panoramax batch.
     */
    private fun ensurePanoramaxCaptureSessionIfCameraActive() {
        if (DriveRecorderPolicy.shouldEnsurePanoramaxCaptureSession(
                panoramaxEnabled = isPhotoCaptureSessionEnabled(), driving = isDriving,
                applicationActive = applicationActive, cameraState = uiState.trafficSignCameraRuntimeState)) {
            beginPanoramaxCaptureSession()
        }
    }

    /** Re-applies the movie consumer after the shared camera reports ACTIVE. */
    private fun ensureDashcamRecordingIfCameraActive(cameraState: TrafficSignCameraRuntimeState = uiState.trafficSignCameraRuntimeState) {
        if (driveRecorderEnabled && uiState.dashcamRecordingEnabled && isDriving && applicationActive &&
            cameraState == TrafficSignCameraRuntimeState.ACTIVE
        ) {
            host?.startTrafficSignCamera()
        }
    }

    fun deletePanoramaxItem(batchId: String, itemId: String) = deletePanoramaxItems(mapOf(batchId to setOf(itemId)))

    fun setPanoramaxItemIncluded(batchId: String, itemId: String, included: Boolean) {
        if (!canProcessPanoramaxUploads()) return
        submitPanoramaxStorageTask {
            runCatching {
                val batch = panoramaxQueueStore.getBatch(batchId) ?: return@submitPanoramaxStorageTask
                if (!PanoramaxQueuePolicy.canEditSelection(batch.state)) return@submitPanoramaxStorageTask
                panoramaxQueueStore.updateItem(
                    batchId,
                    itemId,
                    if (included) PanoramaxItemState.INCLUDED else PanoramaxItemState.EXCLUDED,
                )
            }.onSuccess {
                refreshPanoramaxBatches()
            }.onFailure { error ->
                postState { copy(lastError = error.message ?: error.javaClass.simpleName) }
            }
        }
    }

    internal fun onPanoramaxPhotoCaptured(path: String, @Suppress("UNUSED_PARAMETER") sample: PanoramaxLocationSample, requestId: String) {
        if (!submitPanoramaxStorageTask {
            val request = synchronized(captureLock) { pendingPhoto?.takeIf { it.requestId == requestId && it.sessionId == panoramaxCaptureSessionId } }
            if (request == null) { File(path).delete(); return@submitPanoramaxStorageTask }
            var thumbnailFile: File? = null
            try {
                val original = File(path)
                val dimensions = PanoramaxJpegMetadata.pixelDimensions(original) ?: error("Could not decode Panoramax photo")
                val drafts = synchronized(captureLock) {
                    if (request.orientationEpoch != annotationOrientationEpoch) emptyList() else
                        (request.drafts + latestAnnotationDrafts).filter { it.frameTimestampUtc >= annotationOrientationStartedAt }
                            .distinctBy { it.sourceEventId }
                }
                val annotations = drafts.mapNotNull { it.projected(dimensions.first, dimensions.second, request.sample.capturedAt) }
                PanoramaxJpegMetadata.write(original, request.sample, annotations)
                thumbnailFile = File.createTempFile("panoramax-thumb-", ".jpg", appContext.cacheDir)
                PanoramaxJpegMetadata.createThumbnail(original, requireNotNull(thumbnailFile))
                val metadata = PanoramaxCaptureMetadata(
                    captureId = request.requestId, captureSessionId = request.sessionId,
                    capturedAt = request.sample.capturedAt, location = request.sample,
                    sha256 = PanoramaxQueueStore.sha256(original), byteSize = original.length(),
                    software = "YouSpeed Android ${BuildConfig.VERSION_NAME}",
                    imageWidthPixels = dimensions.first, imageHeightPixels = dimensions.second,
                    trafficSignAnnotations = annotations.takeIf { it.isNotEmpty() },
                    inventoryEncounterIds = request.inventoryEncounterIds.takeIf { it.isNotEmpty() },
                    captureReason = if (request.manual) "manual" else if (request.inventorySignIds.isNotEmpty()) "inventory_sign" else if (request.signEvidence.isEmpty()) "cadence" else "recognized_sign", signEvidence = request.signEvidence.takeIf { it.isNotEmpty() },
                )
                val mayPersist = synchronized(captureLock) {
                    pendingPhoto?.requestId == requestId && panoramaxCaptureSessionId == request.sessionId
                }
                if (mayPersist) {
                    val batch = panoramaxQueueStore.listBatches().firstOrNull {
                        it.state == PanoramaxBatchState.CAPTURING && it.captureSessionId == request.sessionId
                    } ?: error("Panoramax capture batch is unavailable")
                    // Capture finalization is queued on this same executor.
                    // Never hold the UI/capture lock while waiting for the
                    // queue lock, hashing/copying a JPEG, or rewriting JSON.
                    val journalItem = panoramaxQueueStore.addJpeg(batch.batchId, original, requireNotNull(thumbnailFile), metadata)
                    tripJournal.media(request.sessionId, request.requestId, panoramaxQueueStore.originalFile(journalItem).absolutePath, "photo", request.sample.capturedAt.toEpochMilli()/1000.0, binding = request.requestId, metadata = mapOf("latitude" to request.sample.latitude,"longitude" to request.sample.longitude,"accuracy" to request.sample.accuracyMeters))
                    if (request.inventorySignIds.isNotEmpty()) runCatching {
                        inventorySignRuntime.capturedEncounters(request.inventoryEncounterIds, request.requestId, clock.instant())
                        inventoryCaptureSignIds = inventoryCaptureSignIds - request.inventorySignIds.toSet()
                    }.onFailure { appendRuntimeDiagnosticEvent("inventory_sign_log_error", mapOf("reason" to it.message)) }
                    synchronized(captureLock) {
                        if (panoramaxCaptureSessionId == request.sessionId) {
                            if (request.orientationEpoch == annotationOrientationEpoch) {
                                annotationEligibleCaptureIds = annotationEligibleCaptureIds + request.requestId
                            }
                            panoramaxLastCaptureSample = request.sample
                            val attachedIds = annotations.map { it.sourceEventId }.toSet()
                            latestAnnotationDrafts = latestAnnotationDrafts.filterNot { it.sourceEventId in attachedIds }
                        }
                    }
                    updateState { copy(panoramaxLastCaptureAt = clock.instant(), panoramaxLastCaptureDetail = ConsumerUiStrings.text("Photo saved", "Foto gespeichert", "Photo enregistrée", "Foto opgeslagen")) }
                }
                enforcePanoramaxStorageLimit()
            } catch (error: Exception) {
                if (request.inventorySignIds.isNotEmpty()) runCatching {
                    inventorySignRuntime.captureFailedEncounters(request.inventoryEncounterIds, error.message ?: "storage_failure", clock.instant())
                }
                updateState { copy(panoramaxLastCaptureDetail = error.message ?: "Photo could not be saved",
                    drivingPhotoCaptureFailed = drivingPhotoCaptureFailed || request.manual) }
            } finally {
                File(path).delete()
                thumbnailFile?.delete()
                val cleared = synchronized(captureLock) {
                    if (pendingPhoto?.requestId != requestId) false else {
                        pendingPhoto = null; panoramaxCaptureInFlight = false; true
                    }
                }
                if (cleared) {
                    postState { copy(panoramaxPhotoCaptureInFlight = false) }
                    mainHandler.post { if (!isDisposed.get()) reconcilePhotoCaptureSession() }
                }
                refreshPanoramaxBatches()
            }
        }) File(path).delete()
    }

    internal fun onPanoramaxPhotoCaptureFailed(detail: String, requestId: String) {
        val failedRequest = synchronized(captureLock) {
            pendingPhoto?.takeIf { it.requestId == requestId }?.also {
                pendingPhoto = null; panoramaxCaptureInFlight = false
            }
        }
        if (failedRequest != null) {
            if (failedRequest.inventorySignIds.isNotEmpty()) runCatching {
                inventorySignRuntime.captureFailedEncounters(failedRequest.inventoryEncounterIds, detail, clock.instant())
            }
            postState { copy(panoramaxLastCaptureDetail = detail, panoramaxPhotoCaptureInFlight = false,
                drivingPhotoCaptureFailed = drivingPhotoCaptureFailed || failedRequest.manual) }
            mainHandler.post { if (!isDisposed.get()) reconcilePhotoCaptureSession() }
        }
    }

    private fun captureRecognizedSigns(event: TrafficSignRecognitionEvent, detections: List<TrafficSignDetection>) {
        if (!uiState.panoramaxRecognizedSignsOnly || !applicationActive || event.source != TrafficSignInputSource.LIVE_FRAME || kotlin.math.abs(Duration.between(event.frameTimestampUtc,clock.instant()).toMillis()) > 2000) return
        val pack = activeTrafficSignModelPackForCollection ?: return
        val eligible = detections.filter { it.candidate.rawScore.isFinite() && it.candidate.rawScore >= (pack.classFor(it.candidate.rawClassId)?.threshold ?: pack.thresholds.provisional) }.map { d ->
            val box = d.candidate.boundingBox
            SignCaptureFilter.Detection(event.packId + ":" + d.candidate.rawLabel, d.candidate.rawLabel, listOf(box.x,box.y,box.width,box.height), d.candidate.rawScore, event.frameId)
        }
        val evidence = panoramaxSignFilter.observe(event.frameTimestampUtc, eligible)
        if (evidence.isNotEmpty() && capturePanoramaxPhoto(evidence)) panoramaxSignFilter.captured(evidence, event.frameTimestampUtc)
    }
    private fun maybeCapturePanoramaxPhoto() {
        if (uiState.panoramaxInventorySignsOnly) {
            val ids = inventoryCaptureSignIds
            if (ids.isNotEmpty()) capturePanoramaxPhoto(emptyList(), inventorySignIds = ids)
        } else if (!uiState.panoramaxRecognizedSignsOnly) capturePanoramaxPhoto(emptyList())
    }
    private fun capturePanoramaxPhoto(evidence: List<SignCaptureEvidence>, manual: Boolean = false, inventorySignIds: List<String> = emptyList()): Boolean {
        if (manual) {
            if (!canCaptureDrivingPhoto()) return false
        } else {
            if (!isPanoramaxCaptureEnabled() || !uiState.panoramaxPhotoOutputReady ||
                !uiState.panoramaxCaptureBatchReady || uiState.trafficSignCameraRuntimeState != TrafficSignCameraRuntimeState.ACTIVE) return false
            if (!PanoramaxCapturePolicy.isMoving(uiState.currentSpeedKmh / 3.6)) return false
        }
        val now = clock.instant()
        val sample = currentPanoramaxLocationSample() ?: return false
        if (manual) {
            if (!DrivingPhotoCapturePolicy.isLocationUsable(sample, now) ||
                appContext.filesDir.usableSpace < DrivingPhotoCapturePolicy.MINIMUM_FREE_BYTES) return false
        } else if (sample.accuracyMeters > 50 || sample.capturedAt.isAfter(now.plusSeconds(60)) ||
            Duration.between(sample.capturedAt, now).seconds > 10) return false
        if (inventorySignIds.isNotEmpty() && (!sample.accuracyMeters.isFinite() || sample.accuracyMeters !in 0.0..25.0 ||
                Duration.between(sample.capturedAt,now).toMillis() !in -1000..3000)) return false
        if ((evidence.isNotEmpty() || inventorySignIds.isNotEmpty()) && uiState.panoramaxLastCaptureAt?.let { Duration.between(it, now).toMillis() < 2000 } == true) return false
        val request = synchronized(captureLock) {
            val sessionId = panoramaxCaptureSessionId ?: return false
            if (panoramaxCaptureInFlight || (manual && !canCaptureDrivingPhoto(now)) ||
                (!manual && evidence.isEmpty() && inventorySignIds.isEmpty() && !PanoramaxCapturePolicy.shouldCapture(panoramaxLastCaptureSample, sample,
                    now = now, config = PanoramaxCadenceConfig(distanceMeters = uiState.panoramaxMinimumDistanceMeters,
                        fallbackInterval = Duration.ofMillis((uiState.panoramaxMinimumIntervalSeconds * 1000).toLong()),
                        triggerMode = uiState.panoramaxTriggerMode)))) return false
            val encounterIds = if (inventorySignIds.isEmpty()) emptyList() else
                inventorySignRuntime.registerCaptureIfEligible(inventorySignIds,sample.latitude,sample.longitude,now) ?: return false
            PendingPhoto(UUID.randomUUID().toString(), sessionId, annotationOrientationEpoch,
                sample.copy(capturedAt = now), latestAnnotationDrafts.toList(), evidence, manual, inventorySignIds, encounterIds).also {
                pendingPhoto = it; panoramaxCaptureInFlight = true
                if (manual) lastManualPhotoRequestAt = now
            }
        }
        tripJournal.bind(request.requestId)
        updateState { copy(panoramaxPhotoCaptureInFlight = true,
            drivingPhotoCaptureFailed = if (manual) false else drivingPhotoCaptureFailed) }
        val currentHost = host
        if (currentHost == null) onPanoramaxPhotoCaptureFailed("Camera unavailable", request.requestId)
        else mainHandler.post {
            val current = synchronized(captureLock) {
                pendingPhoto?.requestId == request.requestId && panoramaxCaptureSessionId == request.sessionId
            }
            if (current && isPhotoCaptureSessionEnabled() && host === currentHost)
                currentHost.capturePanoramaxPhoto(request.requestId)
            else onPanoramaxPhotoCaptureFailed("Camera session has stopped", request.requestId)
        }
        return currentHost != null
    }

    private fun preparePanoramaxStorage() {
        submitPanoramaxStorageTask {
            runCatching {
                val failures = panoramaxQueueStore.performStartupMaintenanceNow().failedRelativePaths.toMutableList()
                panoramaxQueueStore.repairMissingThumbnails()
                if (uiState.panoramaxDeleteUploadedImages) failures += panoramaxQueueStore.deleteUploadedItemsInCompletedBatches().failedRelativePaths
                if (!uiState.panoramaxUnlimitedStorage) failures += panoramaxQueueStore.enforceStorageLimit((uiState.panoramaxStorageLimitMB * 1_000_000).toLong()).failedRelativePaths
                cleanupDashcamRecordings()
                postState { copy(panoramaxMaintenanceIssue = failures.takeIf { it.isNotEmpty() }?.joinToString(),
                    panoramaxAccountStatus = panoramaxAccount.state.status,
                    panoramaxAccountConnected = panoramaxAccount.state.isConnected,
                    panoramaxAccountHasToken = panoramaxAccount.state.hasToken,
                    panoramaxAccountBusy = panoramaxAccount.state.isBusy,
                    panoramaxAccountInstanceName = panoramaxAccount.state.instanceName,
                    panoramaxMaintenanceInProgress = false) }
            }.onFailure { error -> postState { copy(panoramaxMaintenanceIssue = error.message, panoramaxMaintenanceInProgress = false) } }
            refreshPanoramaxBatches()
            mainHandler.post { reconcileTrafficSignCamera() }
        }
    }

    private fun enforcePanoramaxStorageLimit() {
        if (uiState.panoramaxUnlimitedStorage) return
        val report = panoramaxQueueStore.enforceStorageLimit((uiState.panoramaxStorageLimitMB * 1_000_000).toLong())
        if (report.hasFailures) postState { copy(panoramaxMaintenanceIssue = report.failedRelativePaths.joinToString()) }
    }

    fun panoramaxOriginalFile(item: PanoramaxItemRecord): File = panoramaxQueueStore.originalFile(item)
    fun panoramaxThumbnailFile(item: PanoramaxItemRecord): File = panoramaxQueueStore.thumbnailFile(item)

    fun setPanoramaxItemFavorite(batchId: String, itemId: String, favorite: Boolean) {
        submitPanoramaxStorageTask {
            runCatching { panoramaxQueueStore.updateItemFavorite(batchId, itemId, favorite) }
                .onFailure { error -> postState { copy(panoramaxMaintenanceIssue = error.message) } }
            refreshPanoramaxBatches()
        }
    }

    fun deletePanoramaxItems(selections: Map<String, Set<String>>) {
        if (!canProcessPanoramaxUploads()) return
        selections.keys.forEach(panoramaxUploader::stopBatch)
        submitPanoramaxStorageTask {
            selections.forEach { (batchId, itemIds) ->
                runCatching { panoramaxQueueStore.deleteItems(batchId, itemIds) }
                    .onSuccess { if (it.hasFailures) postState { copy(panoramaxMaintenanceIssue = it.failedRelativePaths.joinToString()) } }
                    .onFailure { error -> postState { copy(panoramaxMaintenanceIssue = error.message) } }
            }
            refreshPanoramaxBatches()
        }
    }

    fun selectPanoramaxServer(id: String) {
        if (panoramaxUploader.activeBatchIds.isNotEmpty()) return
        panoramaxAccount.selectServer(id)
    }
    fun connectPanoramaxAccount() { submitBackgroundTask { panoramaxAccount.connect()?.let { url -> mainHandler.post { host?.openExternalUrl(url) } } } }
    fun validatePanoramaxAccount() { submitBackgroundTask { panoramaxAccount.validateConnection() } }

    internal fun inspectorFilesToken(): String? = panoramaxAccount.tokenForInspector()

    fun disconnectPanoramaxAccount() { stopPanoramaxUploads(); submitBackgroundTask { panoramaxAccount.disconnect() } }
    fun uploadPanoramaxSelections(selections: Map<String, Set<String>>) {
        if (!canProcessPanoramaxUploads()) return
        val plan = PanoramaxGalleryUploadPlan.create(uiState.panoramaxBatches, selections, panoramaxUploader.activeBatchIds)
        panoramaxUploader.uploadSelections(plan.selections)
        plan.resumableBatchIds.forEach(panoramaxUploader::uploadBatch)
    }
    fun resumePanoramaxUpload(batchId: String) { if (canProcessPanoramaxUploads()) panoramaxUploader.uploadBatch(batchId) }
    fun stopPanoramaxUploads() { panoramaxUploader.stopAll() }

    private fun refreshPanoramaxUploadState() {
        val active = panoramaxUploader.activeBatchIds
        val status = panoramaxUploader.statusByBatch
        val progress = panoramaxUploader.progressByBatch
        postState { copy(panoramaxActiveUploadBatchIds = active, panoramaxUploadStatusByBatch = status,
            panoramaxUploadProgressByBatch = progress, panoramaxAccountConnected = panoramaxAccount.state.isConnected,
            panoramaxAccountHasToken = panoramaxAccount.state.hasToken, panoramaxAccountBusy = panoramaxAccount.state.isBusy,
            panoramaxAccountStatus = panoramaxAccount.state.status,
            panoramaxAccountInstanceName = panoramaxAccount.state.instanceName) }
        refreshPanoramaxBatches()
    }

    fun setPanoramaxRecognizedSignsOnly(value: Boolean) {
        if (synchronized(captureLock) { panoramaxCaptureInFlight }) return
        preferences.edit().putBoolean("youspeed.panoramax.recognized_signs_only", value)
            .apply { if (value) putBoolean("youspeed.panoramax.inventory_signs_only", false) }.apply()
        panoramaxSignFilter.reset()
        updateState { copy(panoramaxRecognizedSignsOnly = value, panoramaxInventorySignsOnly = if (value) false else panoramaxInventorySignsOnly) }
    }
    fun setPanoramaxInventorySignsOnly(value: Boolean) {
        if (synchronized(captureLock) { panoramaxCaptureInFlight }) return
        preferences.edit().putBoolean("youspeed.panoramax.inventory_signs_only", value)
            .apply { if (value) putBoolean("youspeed.panoramax.recognized_signs_only", false) }.apply()
        panoramaxSignFilter.reset()
        updateState { copy(panoramaxInventorySignsOnly = value, panoramaxRecognizedSignsOnly = if (value) false else panoramaxRecognizedSignsOnly) }
    }
    fun setPanoramaxTriggerMode(value: PanoramaxCaptureTriggerMode) {
        preferences.edit().putString("youspeed.panoramax.trigger_mode", value.name).apply()
        updateState { copy(panoramaxTriggerMode = value) }
    }
    fun setPanoramaxMinimumDistanceMeters(value: Double) {
        val clamped = value.coerceIn(10.0, 90.0)
        preferences.edit().putFloat("youspeed.panoramax.minimum_distance", clamped.toFloat()).apply()
        updateState { copy(panoramaxMinimumDistanceMeters = clamped) }
    }
    fun setPanoramaxMinimumIntervalSeconds(value: Double) {
        val clamped = value.coerceIn(5.0, 240.0)
        preferences.edit().putFloat("youspeed.panoramax.minimum_interval", clamped.toFloat()).apply()
        updateState { copy(panoramaxMinimumIntervalSeconds = clamped) }
    }
    fun setPanoramaxUnlimitedStorage(value: Boolean) {
        preferences.edit().putBoolean("youspeed.panoramax.unlimited_storage", value).apply()
        updateState { copy(panoramaxUnlimitedStorage = value) }
        submitPanoramaxStorageTask { enforcePanoramaxStorageLimit(); refreshPanoramaxBatches() }
    }
    fun setPanoramaxStorageLimitMB(value: Double) {
        val clamped = value.coerceIn(100.0, 10000.0)
        preferences.edit().putFloat("youspeed.panoramax.storage_limit_mb", clamped.toFloat()).apply()
        updateState { copy(panoramaxStorageLimitMB = clamped) }
        submitPanoramaxStorageTask { enforcePanoramaxStorageLimit(); refreshPanoramaxBatches() }
    }
    fun setPanoramaxDeleteUploadedImages(value: Boolean) {
        preferences.edit().putBoolean("youspeed.panoramax.delete_uploaded", value).apply()
        updateState { copy(panoramaxDeleteUploadedImages = value) }
        if (value) submitPanoramaxStorageTask {
            runCatching { panoramaxQueueStore.deleteUploadedItemsInCompletedBatches() }
                .onSuccess { if (it.hasFailures) postState { copy(panoramaxMaintenanceIssue = it.failedRelativePaths.joinToString()) } }
                .onFailure { error -> postState { copy(panoramaxMaintenanceIssue = error.message) } }
            refreshPanoramaxBatches()
        }
    }

    fun setTrafficSignRecognitionIndependentEnabled(value: Boolean) {
        preferences.edit().putBoolean("youspeed.drive_recorder.tsr_independent_enabled", value).apply()
        updateState { copy(trafficSignRecognitionIndependentEnabled = value, trafficSignRecognitionUnavailable = false) }
        invalidateTrafficSignGeneration(true, "independent_recognition_changed", isTrafficSignRecognitionRuntimeEnabled())
        reconcileTrafficSignCamera()
    }
    fun setTrafficSignFeedbackMode(value: TrafficSignFeedbackMode) {
        if (uiState.trafficSignFeedbackMode == value) return
        resetSecondaryTrafficSignSpeech()
        preferences.edit().putString("youspeed.drive_recorder.tsr_feedback_mode", value.name).apply()
        updateState { copy(trafficSignFeedbackMode = value) }
        feedbackGate.reset()
    }

    val canDisregardVision: Boolean get() = UserCorrectionAvailability.enabled && synchronized(trafficSignStateLock) {
        trafficSignResolver.activeAssertion() != null || immediateTrafficSignOverride != null ||
            speedReference.output()?.source == "camera"
    }

    fun disregardVision() = disregardVision(recordCollectionCorrection = true)

    private fun disregardVision(recordCollectionCorrection: Boolean) {
        if (!UserCorrectionAvailability.enabled) return
        if (recordCollectionCorrection) {
            val attempt = SignCollectionJson.uuid()
            signCollection.freezeCorrection(attempt, speedReference.output()?.evidenceId?.removeSuffix(":enclosing"))
            signCollection.correct(attempt, "touch")
        }
        cancelVisionDismissalListening()
        resetSecondaryTrafficSignSpeech(resetDedup = false)
        synchronized(trafficSignStateLock) {
            visionDismissalGate.dismiss(clock.instant(), listOfNotNull(
                trafficSignResolver.activeAssertion()?.event?.physicalTrackId,
                immediateTrafficSignOverride?.trackId,
                uiState.trafficSignLastEvent?.candidate?.trackId,
            ))
            trafficSignStateRevision.incrementAndGet()
            trafficSignResolver.clear()
            immediateTrafficSignOverride = null
            speedReference.dismissCamera()
        }
        pendingTrafficSignEndDisplay = null
        updateState { copy(trafficSignLastEvent = null, lastTrafficSignPictogram = null, trafficSignSupplementaryText = null, retainedTrafficSignSupplementaryText = null, trafficSignPendingSpeedKmh = null,
            isTrafficSignEndOverlayVisible = false, trafficSignEndPictogram = null) }
        appendRuntimeDiagnosticEvent("vision_dismissed", mapOf("source" to "user"))
    }

    internal fun onSignCollectionFrame(event: TrafficSignRecognitionEvent, detections: List<TrafficSignDetection>, generation: Long, frame: SignCollectionFrame? = null, ocrAnnotation: TrafficSignSupplementaryTextAnnotation? = null, captureAt: Instant? = null, phoneRoadMatch: SignCollectionPhoneRoadMatch? = null) {
        mainHandler.post {
            if (generation != trafficSignGeneration.get() || event.driveSessionId != trafficSignDriveSessionId || !isTrafficSignRecognitionRuntimeEnabled()) { frame?.close(); return@post }
            captureRecognizedSigns(event, detections)
            if (event.source == TrafficSignInputSource.LIVE_FRAME) {
                val direction = when (event.roadContext?.travelDirection) {
                    TrafficSignTravelDirection.FORWARD -> 1; TrafficSignTravelDirection.REVERSE -> -1; else -> 0
                }
                event.frameId?.let { frameId -> inventorySignRuntime.analyzedFrame(frameId, event.frameTimestampUtc,
                    event.roadContext?.wayId, direction, clock.instant(), event.roadContext?.bundleSha256
                        ?: event.roadContext?.sourceSignature?.bundleRevision?.removePrefix("bundle:")) }
                detections.forEach { detection ->
                    val candidate = detection.candidate
                    val threshold = activeTrafficSignModelPackForCollection?.classFor(candidate.rawClassId)?.threshold ?: 1.0
                    if ((candidate.classifierRawScore ?: candidate.rawScore) < maxOf(0.9, threshold) ||
                        (candidate.proposalRawScore ?: candidate.rawScore) < 0.25) return@forEach
                    runCatching { inventorySignRuntime.observe(InventoryVisionEvidence(
                        candidate.rawClassId, candidate.classifierRawScore ?: candidate.rawScore,
                        event.frameId ?: return@forEach, event.frameTimestampUtc, candidate.boundingBox,
                        candidate.trackId, event.packId, event.modelComponents.firstOrNull { it.role == "semantic_classifier" }?.artifactSha256 ?: event.artifactSha256,
                        event.roadContext?.wayId, direction, event.roadContext?.bundleSha256
                            ?: event.roadContext?.sourceSignature?.bundleRevision?.removePrefix("bundle:")), clock.instant()) }
                        .onFailure { appendRuntimeDiagnosticEvent("inventory_sign_log_error", mapOf("reason" to it.message)) }
                }
            }
            signCollection.observe(event, detections, latestCaptureLocation?.let(::Location), frame, ocrAnnotation = ocrAnnotation, captureAt = captureAt, phoneRoadMatch = phoneRoadMatch)
        }
    }

    private fun conditionalOCRAuthorityScope() = "${trafficSignGeneration.get()}:${trafficSignDriveSessionId.orEmpty()}"

    private fun bundleLinksConditionalCamera(track: ConditionalCameraTrack): Boolean {
        val bundle = conditionalClockContext ?: return false
        if (!conditionalCameraScopeCurrentLocked(track)) return false
        val current = latestTrafficSignContext ?: return false
        if (bundle.path != uiState.activeDBPath || bundle.generation != trafficSignGeneration.get() ||
            bundle.way != current.wayId || bundle.way != track.context?.wayId) return false
        return track.speedKmh?.let { bundle.rule.containsConditionalLimit(it, clock.millis()) } == true
    }

    private fun blocksUnverifiedOCRParent(id: String?): Boolean =
        conditionalOCRAuthorityGate.blocks(id, conditionalOCRAuthorityScope()) ||
            conditionalCameraTracks.values.any { id in it.aliases && bundleLinksConditionalCamera(it) }

    private fun conditionalCameraTrackLocked(id:String,event:TrafficSignRecognitionEvent):ConditionalCameraTrack {
        val scope=conditionalOCRAuthorityScope()
        if(conditionalCameraScope!=scope) {conditionalCameraTracks.clear();conditionalCameraLeader=null;conditionalCameraScope=scope}
        return conditionalCameraTracks.values.firstOrNull {id in it.aliases} ?: ConditionalCameraTrack(id,event.roadContext,
            event.frameTimestampUtc,speedReference.elapsedSeconds,speedReference.traveledMeters,scope,trafficSignGeneration.get()).also {
            conditionalCameraTracks[id]=it
            while(conditionalCameraTracks.size>64) conditionalCameraTracks.remove(conditionalCameraTracks.keys.first())
        }
    }

    private fun conditionalCameraScopeCurrentLocked(track:ConditionalCameraTrack):Boolean {
        if(track.retired || track.scope!=conditionalOCRAuthorityScope()) return false
        val origin=track.context ?: return false;val current=latestTrafficSignContext ?: return false
        if(!current.matchedWayStable || !current.hasVerifiedBundle) return false
        val sameDirection=origin.wayId!=current.wayId || origin.travelDirection==TrafficSignTravelDirection.UNKNOWN ||
            current.travelDirection==TrafficSignTravelDirection.UNKNOWN || origin.travelDirection==current.travelDirection
        val sameRoad=origin.wayId==current.wayId || origin.roadIdentity!=null && origin.roadIdentity==current.roadIdentity ||
            origin.sourceRelationIds.intersect(current.sourceRelationIds).isNotEmpty()
        val valid=sameDirection && sameRoad && origin.traversalEpoch==current.traversalEpoch && origin.bundleSha256==current.bundleSha256 &&
            origin.sourceSignature.bundleRevision==current.sourceSignature.bundleRevision &&
            origin.sourceSignature.localCorrectionRevision==current.sourceSignature.localCorrectionRevision && origin.countryCode==current.countryCode
        if(!valid) track.retired=true
        return valid
    }

    private fun conditionalCameraVerdictLocked(track:ConditionalCameraTrack):ConditionalOCRInterpretation.Verdict {
        if (track.vehiclePlate != null) return ConditionalOCRInterpretation.Verdict.INAPPLICABLE
        if(track.suppressedByVoice || !conditionalCameraScopeCurrentLocked(track)) return ConditionalOCRInterpretation.Verdict.UNRESOLVED
        return track.record?.verdict(clock.instant(),speedReference.traveledMeters,track.scope,track.generation)
            ?: ConditionalOCRInterpretation.Verdict.UNRESOLVED
    }

    /** Positive detector plate evidence masks only its own numeric parent; pending OCR does not. */
    internal fun onTrafficSignUnverifiedAssembly(event:TrafficSignRecognitionEvent,generation:Long) {
        if(generation!=trafficSignGeneration.get() || event.driveSessionId!=trafficSignDriveSessionId || event.source!=TrafficSignInputSource.LIVE_FRAME) return
        val candidate=event.candidate ?: return
        val speed=candidate.numericSupplementarySpeed() ?: return
        val vehiclePlate = if (candidate.rawClassId == "maxspeed:$speed")
            GermanCargoPlate.codeIn(candidate.restrictions) else null
        var knownPlate=vehiclePlate != null || candidate.conditionState!=TrafficSignConditionState.NONE || candidate.restrictions.isNotEmpty()
        val ids=setOfNotNull(candidate.trackId,event.applicabilityDecision?.trackId)
        if(ids.isEmpty()) return
        synchronized(trafficSignStateLock) {
            val track=conditionalCameraTrackLocked(candidate.trackId ?: ids.first(),event)
            track.speedKmh=speed
            if (track.vehiclePlate == null && vehiclePlate != null) {
                track.vehiclePlate = vehiclePlate
                track.tracker.reset()
                track.record = null
                appendRuntimeDiagnosticEvent("vehicle_speed_sign_suppressed", mapOf("track" to track.id, "plate" to vehiclePlate, "speed" to speed))
            }
            knownPlate=knownPlate || bundleLinksConditionalCamera(track)
            track.aliases.addAll(ids);track.knownPlate=track.knownPlate || knownPlate
            if(speedReference.voice()!=null) {track.suppressedByVoice=true;track.voiceBarrierAt=clock.instant()}
            if(conditionalCameraTracks[conditionalCameraLeader]?.originAt?.let {it>track.originAt} != true) conditionalCameraLeader=track.id
            ids.forEach {conditionalOCRAuthorityGate.pending(it,candidate.rawClassId,speed,conditionalOCRAuthorityScope(),
                knownPlate)}
        }
        if(knownPlate) withholdUnverifiedOCRParent(ids,candidate.rawClassId,speed,null,generation,event.driveSessionId,knownPlate=true)
    }

    /** Authority is derived from complete pixel/crop/OCR evidence on two actual source frames. */
    internal fun onTrafficSignSupplementaryAuthority(event:TrafficSignRecognitionEvent,annotation:TrafficSignSupplementaryTextAnnotation) {
        if(annotation.generation!=trafficSignGeneration.get() || annotation.driveSessionId!=trafficSignDriveSessionId ||
            event.driveSessionId!=trafficSignDriveSessionId || event.source!=TrafficSignInputSource.LIVE_FRAME ||
            annotation.physicalSignId!=event.candidate?.trackId && annotation.physicalSignId!=event.applicabilityDecision?.trackId) return
        val speed=annotation.primarySpeedKmh ?: return
        if(event.frameId!=annotation.frameId || event.frameTimestampUtc!=annotation.sourceObservedAt ||
            event.candidate?.rawClassId!=annotation.primaryClassId || event.candidate.numericSupplementarySpeed()!=speed ||
            event.candidate.boundingBox!=annotation.primaryBoundingBox) return
        val ids=setOfNotNull(annotation.physicalSignId,event.candidate.trackId,event.applicabilityDecision?.trackId)
        if(Duration.between(annotation.sourceObservedAt,clock.instant()).let {it.isNegative || it>Duration.ofSeconds(3)}) return
        val evidence=annotation.assemblyEvidence
        val knownPlate=!annotation.rawText.isNullOrBlank() || evidence?.plateRects?.isNotEmpty()==true ||
            event.candidate?.conditionState!=TrafficSignConditionState.NONE || event.candidate?.restrictions?.isNotEmpty()==true
        synchronized(trafficSignStateLock) {
            // Absence, failure and ambiguous lower pixels cannot withhold a bare
            // numeric sign. Once a real plate is known it remains parent-scoped.
            val existing=conditionalCameraTracks.values.firstOrNull {track -> ids.any {it in track.aliases}}
            if(!knownPlate && existing?.knownPlate != true) return
            val track=conditionalCameraTrackLocked(annotation.physicalSignId,event);track.aliases.addAll(ids)
            if (track.vehiclePlate != null) return@synchronized
            track.speedKmh=speed
            track.lastOCRStatus=annotation.status.name.lowercase(java.util.Locale.ROOT)
            track.knownPlate=track.knownPlate || knownPlate
            if(conditionalCameraTracks[conditionalCameraLeader]?.originAt?.let {it>track.originAt} != true) conditionalCameraLeader=track.id
            if(track.lastFrame==annotation.frameId) return@synchronized
            track.lastFrame=annotation.frameId
            val sourceMatches=event.frameId==annotation.frameId && event.frameTimestampUtc==annotation.sourceObservedAt &&
                event.candidate?.rawClassId==annotation.primaryClassId && event.candidate.numericSupplementarySpeed()==speed &&
                conditionalCameraScopeCurrentLocked(track) && isDriving && isTrafficSignRecognitionRuntimeEnabled() &&
                event.state==TrafficSignRecognitionState.CONFIRMED && event.permitsApplicability("immediate")
            val conditionalRoadAssociation=event.applicabilityDecision?.let {decision ->
                decision.scope.sessionId==event.driveSessionId && decision.scope.bundleId==event.roadContext?.bundleSha256 &&
                    decision.scope.traversalEpoch==event.roadContext?.traversalEpoch && decision.scope.contextGeneration==annotation.generation &&
                    TSRApplicabilityAuthority.allows(decision,decision.scope,annotation.frameId,annotation.physicalSignId,"immediate","enforce")
            }==true
            val validation=evidence?.takeIf {sourceMatches && (it.scanStatus=="plain" || annotation.status==TrafficSignSupplementaryOCRStatus.READ)}?.validate(annotation.primaryBoundingBox,annotation.rawText,annotation.frameId,annotation.sourceObservedAt,annotation.physicalSignId)
            val modelKey="${event.packId}:${event.artifactSha256}:${event.preprocessingVersion}:${event.modelComponents}"
            ids.forEach {conditionalOCRAuthorityGate.pending(it,annotation.primaryClassId,speed,conditionalOCRAuthorityScope(),knownPlate)}
            if(speedReference.voice()!=null) {
                track.suppressedByVoice=true;track.voiceBarrierAt=clock.instant();track.tracker.reset();track.record=null;track.plainFirst=null;track.applied=false
                return@synchronized
            }
            if(track.voiceBarrierAt?.let {annotation.sourceObservedAt<=it} == true) return@synchronized
            if(track.suppressedByVoice) {track.suppressedByVoice=false;track.tracker.reset();track.record=null;track.plainFirst=null}
            if(validation?.kind==TrafficSignConditionalAssemblyEvidence.Kind.PLAIN) {
                val prior=track.plainFirst
                val span=prior?.let {Duration.between(it.sourceObservedAt,annotation.sourceObservedAt).toMillis()}
                if(prior!=null && prior.frameId!=annotation.frameId && prior.primaryClassId==annotation.primaryClassId &&
                    prior.primarySpeedKmh==annotation.primarySpeedKmh && prior.generation==annotation.generation && prior.driveSessionId==annotation.driveSessionId &&
                    track.plainModelKey==modelKey && span!=null && span in 100..2000) {
                    val admitted=ids.map {conditionalOCRAuthorityGate.admitPlain(it,conditionalOCRAuthorityScope())}.any {it}
                    if(admitted) conditionalCameraTracks.values.filter {it.id!=track.id && it.originAt<=track.originAt}.forEach {it.retired=true}
                } else if(prior==null || track.plainModelKey!=modelKey || span==null || span<0 || span>2000) {track.plainFirst=annotation;track.plainModelKey=modelKey}
            } else {
                track.plainFirst=null
                if(knownPlate) ids.forEach {conditionalOCRAuthorityGate.observe(it,annotation.primaryClassId,speed,annotation.rawText,conditionalOCRAuthorityScope())}
                track.record=track.tracker.consume(ConditionalOCRInterpretation.Observation(track.id,annotation.physicalSignId,
                    annotation.primaryClassId,speed,List(validation?.plateCount ?: 0) {"${track.id}:plate-${it+1}"},annotation.frameId,
                    annotation.rawText.orEmpty(),annotation.sourceObservedAt,track.originAt,track.originDistance,
                    event.roadContext?.countryCode.orEmpty(),track.scope,track.generation,event.packId,
                    event.modelComponents.firstOrNull {it.role=="semantic_classifier"}?.artifactSha256 ?: event.artifactSha256,
                    assemblyEvidence=evidence.takeIf {validation?.kind==TrafficSignConditionalAssemblyEvidence.Kind.CONDITIONAL && conditionalRoadAssociation}))
                track.freshVerification=track.record?.verification==ConditionalOCRInterpretation.Verification.VERIFIED
                if(track.freshVerification) conditionalCameraTracks.values.filter {it.id!=track.id && it.originAt<=track.originAt}.forEach {it.retired=true}
            }
        }
        withholdUnverifiedOCRParent(ids,annotation.primaryClassId,speed,annotation.rawText,annotation.generation,annotation.driveSessionId,knownPlate=false)
        reevaluateConditionalCamera()
    }

    /** Existing clock and source scopes govern the original evidence; no new sighting is manufactured. */
    private fun reevaluateConditionalCamera() {
        var changed=false
        synchronized(trafficSignStateLock) {
            if (conditionalCameraScope != conditionalOCRAuthorityScope()) {
                conditionalCameraPreview = null
                return@synchronized
            }
            var preview: Pair<String, ConditionalSpeedPreview>? = null
            val voiceActive=speedReference.voice()!=null
            conditionalCameraTracks.values.forEach {track ->
                if(voiceActive) {
                    track.suppressedByVoice=true;track.voiceBarrierAt=clock.instant();track.record=null;track.tracker.reset();track.plainFirst=null;track.applied=false
                    return@forEach
                }
                if(bundleLinksConditionalCamera(track)) {
                    track.knownPlate=true
                    val fields=mapOf("schemaVersion" to 1,"track" to track.id,"way" to conditionalClockContext?.way,
                        "recognizedKmh" to track.speedKmh,"selectedKmh" to conditionalClockContext?.evaluation?.kmh,
                        "selectedUnlimited" to conditionalClockContext?.evaluation?.unlimited,
                        "activeText" to conditionalClockContext?.evaluation?.activeRestrictionText,
                        "ocrStatus" to track.lastOCRStatus,"ocrVerification" to track.record?.verification?.name)
                    val diagnostic=fields.toString()
                    if(track.bundleLinkDiagnostic!=diagnostic) {
                        appendRuntimeDiagnosticEvent("conditional_camera_bundle_link_v1",fields)
                        track.bundleLinkDiagnostic=diagnostic
                    }
                    if(immediateTrafficSignOverride?.trackId in track.aliases) immediateTrafficSignOverride=null
                    if(trafficSignResolver.activeAssertion()?.event?.physicalTrackId in track.aliases) trafficSignResolver.clear()
                    track.aliases.filter {it in speedReference.cameraEvidenceIds()}.forEach { id ->
                        speedReference.reevaluateCamera(id,null,track.originElapsed,track.originDistance)
                        changed=true
                    }
                    track.applied=false;track.lastVerdict=ConditionalOCRInterpretation.Verdict.UNRESOLVED
                    return@forEach
                }
                if(!track.knownPlate) return@forEach
                val ordinary=speedReference.ordinaryCameraEvidenceId()
                val newerCamera=speedReference.ordinaryCameraOrigin()?.first?.let {it>track.originElapsed}==true
                if(ordinary!=null && ordinary !in track.aliases && (track.applied || newerCamera)) track.retired=true
                val verdict=if(isDriving && isTrafficSignRecognitionRuntimeEnabled()) conditionalCameraVerdictLocked(track) else ConditionalOCRInterpretation.Verdict.UNRESOLVED
                if (conditionalCameraLeader == track.id && !track.retired && !track.suppressedByVoice &&
                    isDriving && isTrafficSignRecognitionRuntimeEnabled() &&
                    visionDismissalGate.permits(track.id, track.originAt)) {
                    track.record?.inactivePreview(verdict, clock.instant(), speedReference.traveledMeters, track.scope,
                        track.generation)?.let { preview = track.scope to it }
                }
                val ownsCurrent=speedReference.cameraEvidenceIds().any {it in track.aliases}
                val canOffer=verdict==ConditionalOCRInterpretation.Verdict.APPLICABLE && !track.suppressedByVoice &&
                    conditionalCameraLeader==track.id && (ordinary==null || ownsCurrent || track.freshVerification)
                if(canOffer && (track.lastVerdict!=verdict || !track.applied)) {
                    val speed=track.record?.observation?.primarySpeedKmh ?: return@forEach
                    val record=track.record ?: return@forEach
                    val parsed=record.parsed ?: return@forEach
                    val condition=when(val c=parsed.condition) {
                        ConditionalOCRInterpretation.Condition.Informational -> mapOf("kind" to "true")
                        ConditionalOCRInterpretation.Condition.Wet -> mapOf("kind" to "context","field" to "road_surface_wet")
                        is ConditionalOCRInterpretation.Condition.Schedule -> mapOf("kind" to "schedule","weekdays" to c.weekdays,
                            "windows" to listOf(listOf(c.startMinute,c.endMinute)),"weekday_anchor" to "window_start_date")
                    }
                    speedReference.reevaluateCamera(track.id,SpeedReferenceValue("numeric",speed),track.originElapsed,track.originDistance,
                        mapOf("condition" to condition,"parser_revision" to parsed.parserRevision,"verification" to record.reason,
                            "assembly_revision" to record.observation.assemblyEvidence?.revision,"supporting_frame_ids" to record.supportingFrameIds,
                            "evidence_origin_at" to track.originAt.toString(),"observed_elapsed_s" to track.originElapsed,
                            "observed_distance_m" to track.originDistance,"scope" to track.scope,"pipeline_id" to record.observation.pipelineId,
                            "model_hash" to record.observation.modelHash))
                    track.applied=true;changed=true
                } else if(verdict!=ConditionalOCRInterpretation.Verdict.APPLICABLE && ownsCurrent) {
                    speedReference.reevaluateCamera(track.id,null,track.originElapsed,track.originDistance)
                    val (id,value)=latestBundleReference;speedReference.bundle(id,value)
                    track.applied=false;changed=true
                }
                track.lastVerdict=verdict;track.freshVerification=false
            }
            if(changed) trafficSignStateRevision.incrementAndGet()
            changed = changed || conditionalCameraPreview != preview
            conditionalCameraPreview = preview
        }
        if(changed) mainHandler.post {updateState {this}}
    }

    private fun withholdUnverifiedOCRParent(ids: Set<String>, primaryClassId: String, primarySpeedKmh: Int?, rawText: String?,
                                          expectedGeneration: Long, expectedSession: String?,knownPlate:Boolean=true) {
        val changed = synchronized(trafficSignStateLock) {
            if (expectedGeneration != trafficSignGeneration.get() || expectedSession != trafficSignDriveSessionId) return@synchronized false
            ids.forEach {if(knownPlate) conditionalOCRAuthorityGate.observe(it,primaryClassId,primarySpeedKmh,rawText,conditionalOCRAuthorityScope())
                else conditionalOCRAuthorityGate.pending(it,primaryClassId,primarySpeedKmh,conditionalOCRAuthorityScope())}
            val immediateId = immediateTrafficSignOverride?.trackId
            val passageId = trafficSignResolver.activeAssertion()?.event?.physicalTrackId
            val immediateBlocked = blocksUnverifiedOCRParent(immediateId)
            val passageBlocked = blocksUnverifiedOCRParent(passageId)
            val output = speedReference.output()
            val outputId = output?.evidenceId
            fun liveConditional(id:String?):Boolean = conditionalCameraTracks.values.any {id in it.aliases && !bundleLinksConditionalCamera(it) && conditionalCameraVerdictLocked(it)==ConditionalOCRInterpretation.Verdict.APPLICABLE}
            val outputBlocked = !liveConditional(outputId) && (blocksUnverifiedOCRParent(outputId) ||
                (outputId?.endsWith(":enclosing") == true && blocksUnverifiedOCRParent(outputId.removeSuffix(":enclosing"))))
            val hiddenBlockedId = speedReference.cameraEvidenceIds().firstOrNull {blocksUnverifiedOCRParent(it) && !liveConditional(it)}
            if (immediateBlocked) immediateTrafficSignOverride = null
            if (passageBlocked) trafficSignResolver.clear()
            // Rejecting an unrelated parent must leave the current camera claim intact.
            if (outputBlocked || (output?.effective()?.source != EffectiveSpeedLimitSource.CAMERA && (immediateBlocked || passageBlocked || hiddenBlockedId != null))) {
                val blockedId=if(outputBlocked) outputId!! else hiddenBlockedId ?: immediateId ?: passageId!!
                val track=conditionalCameraTracks.values.firstOrNull {blockedId in it.aliases}
                speedReference.reevaluateCamera(blockedId,null,track?.originElapsed ?: speedReference.elapsedSeconds,track?.originDistance ?: speedReference.traveledMeters)
                val (id, value) = latestBundleReference
                speedReference.bundle(id, value)
                trafficSignStateRevision.incrementAndGet()
                true
            } else false
        }
        if (changed) mainHandler.post { updateState { this } }
    }

    internal fun onTrafficSignSupplementaryTextAttempt(annotation: TrafficSignSupplementaryTextAnnotation) {
        if (annotation.generation == trafficSignGeneration.get() && annotation.driveSessionId == trafficSignDriveSessionId) {
            logSupplementaryOCRAttempt(annotation)
            signCollection.updateSupplementaryOCR(annotation)
        }
    }

    private fun logSupplementaryOCRAttempt(annotation: TrafficSignSupplementaryTextAnnotation) {
        val ticket = debugLogPersistence.ticket() ?: return
        val line = TrafficSignSupplementaryOCRDiagnostics.encode(annotation, clock.instant())
        diagnosticsExecutor.execute {
            runCatching {
                debugLogPersistence.write(ticket) {
                    val file = runtimeDiagnosticsLogFile()
                    file.parentFile?.mkdirs()
                    file.appendText(line + "\n")
                }
            }
        }
    }

    /** Confirmed sign artwork may appear while OCR runs; this path never establishes a speed limit. */
    internal fun onTrafficSignSupplementaryTextPending(event: TrafficSignRecognitionEvent, generation: Long) {
        mainHandler.post {
            if (isDisposed.get() || generation != trafficSignGeneration.get() || event.driveSessionId != trafficSignDriveSessionId ||
                !isTrafficSignRecognitionRuntimeEnabled() || event.state != TrafficSignRecognitionState.CONFIRMED) return@post
            val candidate = event.candidate ?: return@post
            val speed = candidate.numericSupplementarySpeed() ?: return@post
            if (!event.permitsApplicability("display") || TrafficSignDisplayPolicy.accepted(listOf(TrafficSignDetection(candidate))) == null) return@post
            if (TSRApplicabilityConfiguration.defaultMode != "shadow") {
                val decision = event.applicabilityDecision ?: return@post
                val context = latestTrafficSignContext ?: return@post
                if (decision.scope.sessionId != trafficSignDriveSessionId || decision.scope.contextGeneration != generation ||
                    decision.scope.bundleId != context.bundleSha256 || decision.scope.traversalEpoch != context.traversalEpoch) return@post
            }
            if (!synchronized(trafficSignStateLock) { visionDismissalGate.permits(candidate.trackId, event.frameTimestampUtc) }) return@post
            updateState { copy(trafficSignPendingSpeedKmh = speed, trafficSignSupplementaryText = null) }
        }
    }

    fun onTrafficSignRecognitionEvent(event: TrafficSignRecognitionEvent, generation: Long) {
        tripJournal.tsr("recognition", mapOf("frame_id" to event.frameId, "frame_timestamp" to event.frameTimestampUtc.toString(), "state" to event.state.name, "pack_id" to event.packId, "artifact_sha256" to event.artifactSha256, "candidate" to event.candidate?.toString(), "thermal_state" to event.thermalState, "latency_ms" to event.latencyMs))
        mainHandler.post {
            val currentGeneration = trafficSignGeneration.get()
            val generationMismatch = generation != currentGeneration
            val sessionMismatch = event.driveSessionId != trafficSignDriveSessionId
            if (generationMismatch || sessionMismatch) {
                noteTrafficSignDebugMismatch(
                    reason = "recognition_event_rejected",
                    details = mapOf(
                        "eventGeneration" to generation,
                        "currentGeneration" to currentGeneration,
                        "eventSessionId" to event.driveSessionId,
                        "currentSessionId" to trafficSignDriveSessionId,
                    ),
                )
                return@post
            }
            if (!isTrafficSignRecognitionRuntimeEnabled()) return@post
            if (!synchronized(trafficSignStateLock) {
                visionDismissalGate.permits(event.candidate?.trackId, event.frameTimestampUtc)
            }) return@post
            event.candidate?.takeIf { event.source == TrafficSignInputSource.LIVE_FRAME && event.permitsApplicability("display") }?.let { candidate ->
                val position=latestTrafficSignPosition
                tripJournal.signEvent(mapOf("class_code" to candidate.rawClassId, "source" to "camera",
                    "evidence_id" to (candidate.trackId ?: event.frameId), "frame_id" to event.frameId,
                    "confidence" to candidate.calibratedConfidence, "raw_score" to candidate.rawScore,
                    "raw_label" to candidate.rawLabel, "event_kind" to "camera_observation",
                    "latitude" to position?.latitude, "longitude" to position?.longitude), event.frameTimestampUtc.toEpochMilli()/1000.0)
            }
            val immediatePublication = synchronized(trafficSignStateLock) {
                val currentContext = latestTrafficSignContext
                val currentSignature = currentContext?.sourceSignature
                val contextMatches = event.roadContext?.let { eventContext ->
                    currentContext != null &&
                        eventContext.wayId == currentContext.wayId &&
                        eventContext.travelDirection == currentContext.travelDirection &&
                        eventContext.traversalEpoch == currentContext.traversalEpoch &&
                        eventContext.sourceSignature == currentContext.sourceSignature &&
                        eventContext.matchedWayStable &&
                        eventContext.hasVerifiedBundle
                } == true
                val previous = immediateTrafficSignOverride
                immediateTrafficSignOverride = if (latestTrafficSignBase.isUserCorrection) null else if (
                    !blocksUnverifiedOCRParent(event.candidate?.trackId) && !blocksUnverifiedOCRParent(event.applicabilityDecision?.trackId) &&
                    (event.candidate?.numericSupplementarySpeed()==null || conditionalOCRAuthorityGate.permitsPlain(event.candidate.trackId,conditionalOCRAuthorityScope())) &&
                    event.permitsApplicability("immediate") && (TSRApplicabilityConfiguration.defaultMode == "shadow" || event.applicabilityDecision?.scope?.contextGeneration == generation) && event.source == TrafficSignInputSource.LIVE_FRAME && contextMatches && currentSignature != null
                ) {
                    TrafficSignSpeedOverridePolicy.applyRecognition(
                        current = previous,
                        event = event,
                        currentSourceSignature = currentSignature,
                    )
                } else {
                    previous
                }
                if (previous == immediateTrafficSignOverride) {
                    null
                } else {
                    val effective = immediateTrafficSignOverride?.let { override ->
                        EffectiveSpeedLimit(
                            resolution = TrafficSignResolvedLimit(
                                TrafficSignResolvedLimitKind.NUMERIC,
                                override.speedKmh,
                            ),
                            source = EffectiveSpeedLimitSource.CAMERA,
                            presentationReason = "camera_confirmed_frames",
                            cameraEvidence = true,
                        )
                    } ?: trafficSignResolver.effective(latestTrafficSignBase)
                    effective to trafficSignStateRevision.incrementAndGet()
                }
            }
            immediatePublication?.let { (effective, revision) ->
                publishEffectiveTrafficSignLimit(
                    effective = effective,
                    expectedGeneration = generation,
                    expectedRevision = revision,
                    submittedAtNanos = System.nanoTime(),
                )
            }
            updateState { copy(trafficSignLastEvent = event, trafficSignPendingSpeedKmh = null) }
        }
    }

    /** Non-authoritative recognition; never forwards to driving state or correction sinks. */
    fun onTrafficSignAnnotationEvent(event: TrafficSignRecognitionEvent, generation: Long) {
        mainHandler.post {
            if (generation != trafficSignGeneration.get() || event.driveSessionId != trafficSignDriveSessionId ||
                !isTrafficSignRecognitionRuntimeEnabled()) return@post
            PanoramaxTrafficSignAnnotationDraft.from(event)?.let { draft ->
                val captureSession = synchronized(captureLock) {
                    if (draft.frameTimestampUtc < annotationOrientationStartedAt) return@let
                    latestAnnotationDrafts = (latestAnnotationDrafts.filter { Duration.between(it.frameTimestampUtc, event.frameTimestampUtc).abs().toMillis() <= 5_000 &&
                        it.physicalSignTrackId != draft.physicalSignTrackId } + draft)
                    panoramaxCaptureSessionId
                }
                if (captureSession != null) submitPanoramaxStorageTask {
                    runCatching {
                        val eligibleCaptures = synchronized(captureLock) {
                            if (generation != trafficSignGeneration.get() || captureSession != panoramaxCaptureSessionId || panoramaxCaptureInFlight)
                                return@runCatching
                            annotationEligibleCaptureIds to annotationOrientationStartedAt
                        }
                        val batch = panoramaxQueueStore.listBatches().firstOrNull {
                            it.state == PanoramaxBatchState.CAPTURING && it.captureSessionId == captureSession
                        } ?: return@runCatching
                        if (generation != trafficSignGeneration.get()) return@runCatching
                        // The queue store serializes its own files. Do not hold
                        // the UI/capture lock while rewriting a JPEG annotation.
                        if (panoramaxQueueStore.attachTrafficSignAnnotation(batch.batchId, draft,
                                eligibleCaptureIds = eligibleCaptures.first, minimumCapturedAt = eligibleCaptures.second) != null) {
                            synchronized(captureLock) {
                                latestAnnotationDrafts = latestAnnotationDrafts.filterNot { it.sourceEventId == draft.sourceEventId }
                            }
                        }
                    }.onFailure { error -> postState { copy(panoramaxMaintenanceIssue = error.message) } }
                }
            }
        }
    }

    internal fun trafficSignRoadsideCountryCode(): String? =
        penaltyCountrySelection.countryCode ?: countryPackSelection.activeCountry ?: activeMapCountryCode

    /** Confirmed location outranks the installed map, including without a local map. */
    internal fun trafficSignModelCountryCode(): String {
        return AndroidTrafficSignModelPackSelection.availableCountryCode(
            countryPackSelection.activeCountry ?: activeMapCountryCode
                ?: normalizedCountryCode(bootstrapper.activeState()?.countryCode)
                ?: inferCountryCodeFromDBPath(uiState.activeDBPath)
        ) ?: "DE"
    }

    internal fun onTrafficSignModelPackLoaded(pack: AndroidTrafficSignVerifiedPack) {
        signCollection.modelLoaded(pack)
        mainHandler.post {
            if (isDisposed.get()) return@post
            // Screenshot fixtures own their presentation; an asynchronous pack
            // preload must not clear the sign they were configured to display.
            if (uiState.appScreenshotState != null) return@post
            activeTrafficSignModelPackForCollection = pack.modelPack; panoramaxSignFilter.reset()
            val country = AndroidTrafficSignModelPackSelection.availableCountryCode(
                pack.modelPack.countries.firstOrNull()
            ) ?: return@post
            val countryChanged = country != secondarySpeechCountryCode
            resetSecondaryTrafficSignSpeech(resetDedup = countryChanged ||
                pack.displayCatalog.checkpointSha256 != trafficSignDisplayCatalog.checkpointSha256)
            if (countryChanged) { clearUpcomingSpeedLimit(); inventorySignRuntime.finish(clock.instant()); inventoryCaptureSignIds = emptyList() }
            secondarySpeechCountryCode = country
            trafficSignDisplayCatalog = pack.displayCatalog
            updateState {
                copy(
                    lastTrafficSignPictogram = lastTrafficSignPictogram.takeUnless { countryChanged },
                    cameraSecondaryPresentationId = cameraSecondaryPresentationId.takeUnless { countryChanged },
                    inventorySignPictogram = inventorySignPictogram.takeUnless { countryChanged },
                    inventorySignCode = inventorySignCode.takeUnless { countryChanged },
                    inventorySignParameterText = inventorySignParameterText.takeUnless { countryChanged },
                    inventorySignPresentationId = inventorySignPresentationId.takeUnless { countryChanged },
                    retainedTrafficSignSupplementaryText = null,
                    isTrafficSignEndOverlayVisible = false,
                    countryModelPackStatus = ConsumerRuntimeText.MODEL_COUNTRY_PREFIX.text(country) + "ready",
                )
            }
            appendRuntimeDiagnosticEvent(
                event = "traffic_sign_model_loaded",
                details = mapOf("countryCode" to country, "packId" to pack.modelPack.packId),
            )
        }
    }

    internal fun onTrafficSignModelPackSwitchRequested(countryCode: String, reason: String) {
        appendRuntimeDiagnosticEvent(
            event = "traffic_sign_model_switch_requested",
            details = mapOf("countryCode" to countryCode, "reason" to reason),
        )
    }

    /** Couples route-country, legal rules, and model selection on the main lane. */
    internal fun onTrafficSignBundleSelected(rawCountryCode: String?, reason: String) {
        if (isDisposed.get()) return
        val countryCode = normalizedCountryCode(rawCountryCode) ?: return
        synchronized(trafficSignStateLock) { cameraTownLocality.selectCountry(countryCode) }
        val previousCountryCode = activeMapCountryCode
        activeMapCountryCode = countryCode
        if (previousCountryCode != countryCode) resetSecondaryTrafficSignSpeech()
        if (previousCountryCode != null && previousCountryCode != countryCode && reason != "bundle_route_switch") {
            invalidateTrafficSignGeneration(
                clearAssertion = true,
                reason = "bundle_country_switch",
                permitWrites = isDriving && isTrafficSignRecognitionRuntimeEnabled(),
            )
        }
        // Match iPhone: a selected/downloaded map cannot veto fresh location
        // evidence. Extracts overlap national borders and may switch later.
        applyPenaltyCountry(penaltyCountrySelection.expire(clock.millis() / 1000.0), reason)
        host?.selectTrafficSignModel(
            AndroidTrafficSignModelPackSelection.availableCountryCode(countryPackSelection.activeCountry ?: countryCode),
            reason,
        )
    }

    internal fun onRoadPathRecording(event: String, file: String, durationSeconds: Double) {
        val session=journalVideoSessions.getOrPut(file) {journalVideoSession ?: UUID.randomUUID().toString()}
        tripJournal.video(event,file,durationSeconds,session)
        if(event=="stop") journalVideoSessions.remove(file)
        val evidence = JSONObject().apply {
            put("event", event); put("videoFile", java.io.File(file).name)
            put("observedAtSeconds", clock.millis()/1000.0); put("recordedDurationSeconds", durationSeconds)
            put("timingQuality", "callback_anchor_estimated")
        }.toString()
        appendRuntimeDiagnosticEvent("tsr_path_recording_v1", mapOf("evidence" to evidence))
    }

    /** Writes bounded stage-level evidence for the Android camera lane. */
    fun onTrafficSignInferenceDiagnostics(output: TrafficSignOrchestrationOutput) {
        output.ocrAttemptAnnotation?.takeIf { it.frameId == output.event.frameId }?.let(::logSupplementaryOCRAttempt)
        output.roadPathDiagnostic?.let { appendRuntimeDiagnosticEvent("tsr_path_evidence_v1", mapOf("evidence" to it)) }
        output.applicabilityDiagnostic?.let {
            appendRuntimeDiagnosticEvent("tsr_applicability_v1", mapOf("evidence" to TSRApplicabilityJson.encodeDiagnostic(it).toString()))
        }
        val diagnostics = output.inferenceDiagnostics ?: return
        if (output.contextIsCurrent && output.event.driveSessionId == trafficSignDriveSessionId &&
            uiState.trafficSignDebugGenerationSessionContextMismatch
        ) {
            updateState { copy(trafficSignDebugGenerationSessionContextMismatch = false) }
        }
        val now = clock.millis()
        synchronized(trafficSignDiagnosticsLock) {
            if (now - lastTrafficSignInferenceLogAtMs < TRAFFIC_SIGN_INFERENCE_LOG_INTERVAL_MS) return
            lastTrafficSignInferenceLogAtMs = now
        }
        appendRuntimeDiagnosticEvent(
            event = "traffic_sign_inference",
            details = buildMap {
                put("frameId", output.event.frameId)
                put("source", output.event.source.wireValue)
                put("inferenceMs", diagnostics.inferenceMs)
                put("analysisLatencyMs", output.event.latencyMs)
                put("backendQueueWaitMs", diagnostics.backendQueueWaitMs)
                put("frameConversionMs", diagnostics.frameConversionMs)
                put("cameraReceiptToResultMs", diagnostics.cameraReceiptToResultMs)
                put("confirmationWindowMs", output.effectiveConfirmationWindowMs)
                put("executionBackend", diagnostics.executionBackend)
                put("accelerationFallbackReason", diagnostics.accelerationFallbackReason)
                put("detectorPreprocessingMs", diagnostics.detectorPreprocessingMs)
                put("detectorInferenceMs", diagnostics.detectorInferenceMs)
                put("classifierInferenceMs", diagnostics.classifierInferenceMs)
                put("detectorProposalCount", diagnostics.detectorProposalCount)
                put("detectorTopScore", diagnostics.detectorTopScore)
                put("classifierInvocationCount", diagnostics.classifierInvocationCount)
                put("classifiedDetectionCount", diagnostics.classifiedDetectionCount)
                put("classifierTopScore", diagnostics.classifierTopScore)
                put("primaryClassId", diagnostics.primaryClassId)
                put("primaryScore", diagnostics.primaryScore)
                put("detectorRawSignTopScore", diagnostics.detectorRawSignTopScore)
                put("detectorRawGlobalTopScore", diagnostics.detectorRawGlobalTopScore)
                put("detectorRawSignScoresAboveThreshold", diagnostics.detectorRawSignScoresAboveThreshold)
                put("sourceWidthPixels", diagnostics.sourceWidthPixels)
                put("sourceHeightPixels", diagnostics.sourceHeightPixels)
                put("sourceLumaMean", diagnostics.sourceLumaMean)
                put("recognitionState", output.event.state.wireValue)
                put("contextIsCurrent", output.contextIsCurrent)
                put("contextGeneration", output.contextGeneration)
                put("wayId", output.event.roadContext?.wayId)
                put("matchedWayStable", output.event.roadContext?.matchedWayStable)
                put("hasVerifiedBundle", output.event.roadContext?.hasVerifiedBundle)
                put("displayAccepted", output.displayObservation != null)
                put("passageFinalized", output.passageEvent != null)
                put("backendFailureReason", output.backendFailureReason)
                put("terminalBackendFailure", output.terminalBackendFailure)
            },
        )
    }

    fun onTrafficSignRecognitionUnavailable(detail: String, generation: Long) {
        mainHandler.post {
            val currentGeneration = trafficSignGeneration.get()
            if (generation != currentGeneration) {
                noteTrafficSignDebugMismatch(
                    reason = "runtime_unavailable_rejected",
                    details = mapOf(
                        "eventGeneration" to generation,
                        "currentGeneration" to currentGeneration,
                        "detail" to detail,
                    ),
                )
                return@post
            }
            if (!isTrafficSignRecognitionRuntimeEnabled()) return@post
            invalidateTrafficSignGeneration(true, "recognition_unavailable", false)
            updateState {
                copy(
                    trafficSignRecognitionUnavailable = true,
                    trafficSignCameraRuntimeDetail = detail,
                    trafficSignDebugRuntimeUnhealthy = true,
                )
            }
            if (!isDriveRecorderSessionActive() && !isPanoramaxCaptureEnabled() && !isManualPhotoCameraRequested()) host?.stopTrafficSignCamera()
        }
    }

    fun onTrafficSignRecognitionContextMismatch(generation: Long) {
        mainHandler.post {
            noteTrafficSignDebugMismatch(
                reason = "orchestrator_context_rejected",
                details = mapOf(
                    "eventGeneration" to generation,
                    "currentGeneration" to trafficSignGeneration.get(),
                    "currentWayId" to latestTrafficSignContext?.wayId,
                ),
            )
        }
    }

    fun onDashcamRecordingStateChanged(active: Boolean, transitioning: Boolean = false, path: String) {
        postState {
            if (path != latestDashcamEventPath) this else {
                if (driveRecorderDashcamActive != active || driveRecorderDashcamTransitioning != transitioning) clearLanePreview()
                copy(driveRecorderDashcamActive = active, driveRecorderDashcamTransitioning = transitioning,
                    dashcamRecordingEnabled = if (!active && !transitioning) false else dashcamRecordingEnabled,
                    driveRecorderState = if (!driveRecorderEnabled && !active && !transitioning) DriveRecorderState.DISABLED else driveRecorderState,
                    driveRecorderStartedAt = if (!driveRecorderEnabled && !active && !transitioning) null else driveRecorderStartedAt)
            }
        }
    }

    fun onDashcamCameraReleased() {
        mainHandler.post {
            if (isDisposed.get() || !dashcamButtonActionGate.isWaiting) return@post
            dashcamButtonActionGate.cancel()
            mainHandler.removeCallbacks(dashcamButtonActionTimeout)
            updateState { copy(dashcamButtonActionPending = false,
                dashcamButtonActionError = appContext.getString(R.string.ui_video_save_failed)) }
        }
        postState {
            if (driveRecorderEnabled) this else copy(driveRecorderState = DriveRecorderState.DISABLED,
                driveRecorderDashcamActive = false, driveRecorderDashcamTransitioning = false,
                dashcamRecordingEnabled = false, driveRecorderStartedAt = null)
        }
    }

    /** The trip sheet uses the same library ownership boundary as explicit library deletion. */
    internal fun tripMediaCleanup(media: List<JSONObject>, delete: Boolean): String {
        val paths=media.filter { it.optString("availability")=="local_original" }.map { it.optString("path") }.toSet()
        val activeUploads=panoramaxUploader.activeBatchIds
        var eligible=0;var protected=0;var failed=0;var removed=0
        val knownPaths=mutableSetOf<String>()
        panoramaxQueueStore.listBatches().forEach { batch ->
            val selected=batch.items.filter { panoramaxQueueStore.originalFile(it).absolutePath in paths }
            val deletable=selected.filter { item ->
                val owned=batch.batchId in activeUploads || batch.state==PanoramaxBatchState.CAPTURING ||
                    (PanoramaxQueuePolicy.isUploaded(item.state) && batch.state!=PanoramaxBatchState.COMPLETE)
                if(owned) protected++
                !owned
            }
            selected.forEach { knownPaths+=panoramaxQueueStore.originalFile(it).absolutePath }
            eligible+=deletable.size
            if(delete && deletable.isNotEmpty()) runCatching { panoramaxQueueStore.deleteItems(batch.batchId,deletable.map {it.itemId}.toSet()) }
                .onSuccess { removed+=it.deletedItemIds.size;failed+=it.failedRelativePaths.size }.onFailure {failed+=deletable.size}
        }
        val videos=listDashcamRecordings().filter { it.path in paths }
        videos.forEach { video ->
            knownPaths+=video.path
            if(video.path==activeDashcamPath || DriveRecorderPolicy.isActive(uiState.driveRecorderState)) protected++
            else { eligible++;if(delete) {if(!File(video.path).exists() || File(video.path).delete()) removed++ else failed++} }
        }
        protected+=(paths-knownPaths).size
        if(delete) { refreshPanoramaxBatches();postState {copy(dashcamRecordings=listDashcamRecordings())} }
        return ConsumerUiStrings.text("Local media: $eligible eligible, $protected protected/unknown; $removed removed, $failed cleanup failures.",
            "Lokale Medien: $eligible löschbar, $protected geschützt/unbekannt; $removed entfernt, $failed Bereinigungsfehler.",
            "Médias locaux : $eligible supprimables, $protected protégés/inconnus ; $removed supprimés, $failed échecs.",
            "Lokale media: $eligible verwijderbaar, $protected beschermd/onbekend; $removed verwijderd, $failed fouten.")
    }

    fun deleteDashcamRecordings(paths: Set<String>) {
        if (DriveRecorderPolicy.isActive(uiState.driveRecorderState)) return
        submitBackgroundTask {
            val allowed = listDashcamRecordings().map { it.path }.toSet()
            val failures = paths.intersect(allowed).filter { it != activeDashcamPath && !File(it).delete() }
            postState { copy(dashcamRecordings = listDashcamRecordings(), lastError = if (failures.isEmpty()) "" else "Some videos could not be deleted") }
        }
    }

    private fun cleanupDashcamRecordings() {
        var size = listDashcamRecordings().sumOf { it.bytes }
        listDashcamRecordings().asReversed().filter { it.path != activeDashcamPath }.forEach { recording ->
            if (size > DriveRecorderPolicy.MOVIE_LIBRARY_LIMIT_BYTES && File(recording.path).delete()) size -= recording.bytes
        }
        postState { copy(dashcamRecordings = listDashcamRecordings()) }
    }

    fun startDriving() {
        startJournalDrivingUse()
        if (shouldPresentOnboarding()) return
        if (uiState.appScreenshotState != null || uiState.startupDataState != StartupDataState.READY) {
            return
        }
        if (!isDriving) {
            synchronized(trafficSignStateLock) { cameraTownLocality.reset() }
            clearUpcomingSpeedLimit(newDrive = true)
            roadPathSession.resetTrajectory()
            lanePreviewSession.resetTrajectory()
            cancelVisionDismissalListening()
            visionDismissalWindow.resetForNewDrive()
            lastKnownLimitPresentation.reset()
            speedReference.reset()
            synchronized(trafficSignStateLock) {
                visionDismissalGate = VisionDismissalGate()
                lastCameraReferenceOfferDiagnostic = null
            }
            speedReferenceLastLocation = null
        }
        speedReference.onTransition = { reference -> appendRuntimeDiagnosticEvent("speed_reference", mapOf(
            "policy" to speedReference.policyIdentity, "transition" to reference.transition, "state" to reference.state,
            "evidenceId" to reference.evidenceId, "generation" to reference.generation, "expiry" to reference.expiryReasons,
            "reason" to speedReference.lastEventReason, "elapsedSeconds" to speedReference.elapsedSeconds, "distanceMeters" to speedReference.traveledMeters)) }
        appendRuntimeDiagnosticEvent("speed_reference_policy", mapOf("policy" to speedReference.policyIdentity))
        mainHandler.removeCallbacks(speedReferenceTick)
        mainHandler.postDelayed(speedReferenceTick, 1_000)
        isDriving = true
        runCatching { locationManager.removeUpdates(journalLocationListener) }
        trafficSignDriveSessionId = UUID.randomUUID().toString().lowercase(Locale.US)
        invalidateTrafficSignGeneration(
            clearAssertion = true,
            reason = "drive_started",
            permitWrites = uiState.trafficSignRecognitionEnabled,
        )
        reconcileTrafficSignCamera()
        ensureTextToSpeech()
        if (!hasLocationPermission()) {
            updateState {
                copy(
                    driveStatus = "requesting_location",
                    lastError = "",
                )
            }
            host?.requestLocationPermission()
            return
        }
        startLocationUpdates()
    }

    fun stopDriving() {
        synchronized(trafficSignStateLock) { cameraTownLocality.reset() }
        clearUpcomingSpeedLimit(newDrive = true)
        tripJournal.stop()
        journalDrivingUseRequested=false
        runCatching { locationManager.removeUpdates(journalLocationListener) }
        signCollection.endSession()
        if (isDriving) { roadPathSession.resetTrajectory(); lanePreviewSession.resetTrajectory() }
        mainHandler.removeCallbacks(speedReferenceTick)
        speedReference.reset()
        synchronized(trafficSignStateLock) { visionDismissalGate = VisionDismissalGate() }
        speedReferenceLastLocation = null
        lastKnownLimitPresentation.reset()
        latestCaptureLocation = null
        latestTrafficSignPosition = null
        lookupWorker.clearPending()
        driveRecorderEnabled = false
        endPanoramaxCaptureSession()
        isDriving = false
        host?.stopTrafficSignCamera()
        lookupToken.advance()
        invalidateTrafficSignGeneration(clearAssertion = true, reason = "drive_stopped", permitWrites = false)
        trafficSignDriveSessionId = null
        stopLocationUpdates()
        preciseLocationIntake.reset()
        resetDerivedSpeedTracking()
        wayMatchTracker.reset()
        cancelSpeedCapture(reason = null)
        stopSpeech()
        lastAnnouncedSpeechText = null
        wasDrivingBanWarningActive = false
        lastAudioFeedbackAtMs = 0L
        lastDrivingBanWarningAtMs = 0L
        if (uiState.appScreenshotState == null) {
            updateState {
                copy(
                    driveStatus = "stopped",
                    currentSpeedKmh = 0.0,
                    trafficSignCameraRuntimeState = TrafficSignCameraRuntimeState.DISABLED,
                    trafficSignCameraRuntimeDetail = ConsumerRuntimeText.CAMERA_DISABLED.text(),
                    driveRecorderState = DriveRecorderState.DISABLED,
                    panoramaxCaptureEnabled = panoramaxCaptureEnabled,
                )
            }
        }
    }

    fun onLocationPermissionResult(granted: Boolean) {
        refreshOnboardingPermissions()
        if (!granted) {
            updateState {
                copy(
                    onboardingLocating = false,
                    firstLocationPackStatus = appContext.getString(R.string.onboarding_location_unavailable),
                    driveStatus = if (isDriving) "location_denied" else "stopped",
                    lastError = ConsumerRuntimeText.LOCATION_DENIED.text(),
                )
            }
            return
        }
        if(journalDrivingUseRequested) startJournalDrivingUse()
        if (isDriving) {
            startLocationUpdates()
        } else {
            requestFirstLocation()
        }
    }

    fun beginSpeedCapture() {
        if (!UserCorrectionAvailability.enabled) return
        if (!uiState.drivingControlsAllowed) return
        if (shouldPresentOnboarding()) return
        if (uiState.startupDataState != StartupDataState.READY || uiState.speedCaptureMode != SpeedCaptureModeState.IDLE) {
            return
        }
        cancelVisionDismissalListening()
        if (uiState.appScreenshotState != null) {
            host?.showTransientMessage(ConsumerRuntimeText.SCREENSHOT_SPEECH_DISABLED.text())
            return
        }
        if (uiState.germanSpeechModelState != GermanSpeechModelState.READY) {
            host?.showTransientMessage(
                uiState.germanSpeechModelStatus.ifBlank {
                    ConsumerRuntimeText.SPEECH_MODEL_NOT_READY.text()
                },
            )
            return
        }
        stopSpeech()
        if (!hasMicrophonePermission()) {
            updateState {
                copy(
                    speedCaptureMode = SpeedCaptureModeState.REQUESTING_MIC_PERMISSION,
                    speedCaptureTranscript = "",
                    localObservationStatus = ConsumerRuntimeText.MIC_PERMISSION_REQUESTED.text(),
                )
            }
            host?.requestMicrophonePermission()
            return
        }
        prepareSpeedCaptureRecognizerAndMaybeStart()
    }

    fun onMicrophonePermissionResult(granted: Boolean) {
        if (uiState.speedCaptureMode != SpeedCaptureModeState.REQUESTING_MIC_PERMISSION) {
            appendRuntimeDiagnosticEvent("vision_dismissal_microphone_permission", mapOf("granted" to granted))
            return
        }
        if (!granted) {
            shouldResumeSpeedCaptureAfterSpeechModelReady = false
            host?.showTransientMessage(ConsumerRuntimeText.MIC_PERMISSION_DENIED.text())
            cancelSpeedCapture(reason = null)
            return
        }
        if (uiState.speedCaptureMode == SpeedCaptureModeState.REQUESTING_MIC_PERMISSION) {
            prepareSpeedCaptureRecognizerAndMaybeStart()
        }
    }

    /** Prepare permission only at a verified stop; recognition callbacks never open a dialog. */
    fun prepareVisionDismissalPermissionIfNeeded() {
        if (!UserCorrectionAvailability.enabled) return
        val observedAt = uiState.stationarySpeedObservedAt ?: return
        if (!applicationActive || !uiState.drivingControlsAllowed || !uiState.trafficSignRecognitionEnabled ||
            uiState.speedCaptureMode != SpeedCaptureModeState.IDLE || uiState.appScreenshotState != null ||
            Duration.between(observedAt, clock.instant()).toMillis() !in 0..3_000 ||
            hasMicrophonePermission() || visionDismissalPermissionRequested || host == null) return
        visionDismissalPermissionRequested = true
        host?.requestMicrophonePermission()
    }

    private fun currentVisionDismissalEvidence(): VisionDismissalEvidence? {
        val reference = speedReference.output() ?: return null
        if (!reference.current || reference.source != "camera" || reference.value?.kind != "numeric") return null
        val speed = reference.value.kmh ?: return null
        val track = reference.evidenceId?.removeSuffix(":enclosing") ?: return null
        return VisionDismissalEvidence(trafficSignGeneration.get(), track, speed)
            .takeIf { it == offeredVisionDismissalEvidence }
    }

    private fun visionDismissalMayListen(): Boolean = UserCorrectionAvailability.enabled && !isDisposed.get() && applicationActive &&
        isDriving && uiState.trafficSignRecognitionEnabled && uiState.appScreenshotState == null &&
        uiState.speedCaptureMode == SpeedCaptureModeState.IDLE && hasMicrophonePermission() &&
        uiState.germanSpeechModelState == GermanSpeechModelState.READY && bundledVoskModel != null

    /** Called only after a published authoritative reference, never from annotation/classifier output. */
    private fun reconcileVisionDismissalListening() {
        if (!UserCorrectionAvailability.enabled) return
        if (visionDismissalReconciliationActive) return
        visionDismissalReconciliationActive = true
        try {
            val now = SystemClock.elapsedRealtime()
            val newWindow = visionDismissalWindow.observe(currentVisionDismissalEvidence(), now, visionDismissalMayListen())
            if (visionDismissalWindow.expired(now)) visionDismissalWindow.cancel()
            if (newWindow || visionDismissalWindow.evidence == null) stopVisionDismissalSession()
            if (newWindow) {
                // Secondary speech yields immediately; confirmed speed feedback retains its existing lead-in.
                if (speechPlaybackState.hasSecondaryUtterance) stopSpeech()
                // Sign feedback can already be queued. Give it time to begin, then wait at most 3s.
                mainHandler.postDelayed(visionDismissalStartRunnable, 300)
            }
        } finally {
            visionDismissalReconciliationActive = false
        }
    }

    private fun startVisionDismissalListeningIfReady() {
        val evidence = visionDismissalWindow.evidence ?: return
        val now = SystemClock.elapsedRealtime()
        if (!visionDismissalMayListen() || currentVisionDismissalEvidence() != evidence ||
            visionDismissalWindow.expired(now)) {
            cancelVisionDismissalListening()
            return
        }
        if (!isSpeechIdle() || clock.millis() < confirmationToneUntilMs) {
            mainHandler.postDelayed(visionDismissalStartRunnable, 100)
            return
        }
        val model = bundledVoskModel ?: return cancelVisionDismissalListening()
        if (!visionDismissalWindow.begin(evidence, now)) return
        val collectionAttempt = SignCollectionJson.uuid()
        signCollection.freezeCorrection(collectionAttempt, evidence.trackId)
        val session = VoskSpeedCaptureSession(model, VisionDismissalSpeech.grammar(speechLanguage)) { candidates ->
            candidates.firstOrNull()?.let { VisionDismissalSpeech.accepts(it, speechLanguage) } == true
        }
        activeVisionDismissalSession = session
        val started = runCatching {
            session.start(VisionDismissalSpeech.listeningWindowMs, object : VoskSpeedCaptureSession.Listener {
                override fun onPartialTranscript(transcript: String) = Unit

                override fun onCompleted(transcripts: List<String>, source: String) {
                    if (activeVisionDismissalSession !== session) return
                    val accepted = visionDismissalMayListen() &&
                        visionDismissalWindow.owns(evidence, SystemClock.elapsedRealtime()) &&
                        currentVisionDismissalEvidence() == evidence &&
                        transcripts.firstOrNull()?.let { VisionDismissalSpeech.accepts(it, speechLanguage) } == true
                    cancelVisionDismissalListening()
                    if (accepted) {
                        appendRuntimeDiagnosticEvent("vision_dismissal_voice_command", mapOf(
                            "language" to speechLanguage.localeTag, "trackId" to evidence.trackId,
                            "speedKmh" to evidence.speedKmh, "source" to source))
                        synchronized(trafficSignStateLock) {
                            if (currentVisionDismissalEvidence() == evidence) {
                                signCollection.correct(collectionAttempt, "voice")
                                disregardVision(recordCollectionCorrection = false)
                            }
                        }
                    }
                }

                override fun onError(message: String) {
                    if (activeVisionDismissalSession !== session) return
                    appendRuntimeDiagnosticEvent("vision_dismissal_voice_unavailable", mapOf("reason" to message))
                    cancelVisionDismissalListening()
                }
            })
        }.getOrElse {
            appendRuntimeDiagnosticEvent("vision_dismissal_voice_unavailable", mapOf("reason" to (it.message ?: it.javaClass.simpleName)))
            false
        }
        if (!started) return cancelVisionDismissalListening()
        uiState = uiState.copy(visionDismissalListening = true)
        mainHandler.postDelayed(visionDismissalTimeoutRunnable,
            VisionDismissalSpeech.listeningWindowMs + VisionDismissalSpeech.resultDeliveryGraceMs)
    }

    private fun stopVisionDismissalSession() {
        mainHandler.removeCallbacks(visionDismissalStartRunnable)
        mainHandler.removeCallbacks(visionDismissalTimeoutRunnable)
        val session = activeVisionDismissalSession
        activeVisionDismissalSession = null
        runCatching { session?.close() }
        if (uiState.visionDismissalListening) uiState = uiState.copy(visionDismissalListening = false)
    }

    private fun cancelVisionDismissalListening() {
        visionDismissalWindow.cancel()
        stopVisionDismissalSession()
    }

    fun retrySpeedCapture() {
        if (uiState.speedCaptureMode == SpeedCaptureModeState.SAVING) {
            return
        }
        cancelSpeedCapture(reason = null)
        beginSpeedCapture()
    }

    fun prepareGermanSpeechModel() {
        cancelVisionDismissalListening()
        ensureGermanSpeechModelPrepared(force = true, userInitiated = true)
    }

    fun cancelSpeedCapture(reason: String?) {
        stopActiveSpeedCaptureRecognition(clearStatus = false)
        stopSpeech()
        resetSpeedCaptureTransientState()
        updateState {
            copy(
                speedCaptureMode = SpeedCaptureModeState.IDLE,
                speedCaptureTranscript = "",
                localObservationStatus = reason ?: localObservationStatus,
            )
        }
    }

    fun setAudioAlertsEnabled(enabled: Boolean) {
        preferences.edit().putBoolean(KEY_AUDIO_ALERTS_ENABLED, enabled).apply()
        if (!enabled) {
            stopSpeech()
            lastAnnouncedSpeechText = null
        }
        updateState { copy(audioAlertsEnabled = enabled) }
    }

    fun setTrafficSignRecognitionEnabled(enabled: Boolean) {
        if (uiState.trafficSignRecognitionEnabled == enabled) return
        signCollection.visualTSRChanged(enabled)
        feedbackGate.reset()
        preferences.edit().putBoolean(KEY_TRAFFIC_SIGN_RECOGNITION_ENABLED, enabled).apply()
        invalidateTrafficSignGeneration(
            clearAssertion = true,
            reason = if (enabled) "tsr_enabled" else "tsr_disabled",
            permitWrites = enabled && isDriving,
        )
        updateState {
            copy(
                trafficSignRecognitionEnabled = enabled,
                trafficSignRecognitionUnavailable = false,
                trafficSignDebugRoadContextInvalid = false,
                trafficSignDebugGenerationSessionContextMismatch = false,
                trafficSignDebugRuntimeUnhealthy = false,
                trafficSignLastEvent = null,
                // This is the shared camera state, not the TSR consumer state.
                // Reconcile below stops it only when photos/video also stop;
                // a retained CameraX graph emits no replacement ACTIVE event.
                trafficSignGeneration = this@ConsumerSessionController.trafficSignGeneration.get(),
            )
        }
        reconcileTrafficSignCamera()
    }

    fun setOtherTrafficSignDisplayEnabled(enabled: Boolean) {
        if (uiState.otherTrafficSignDisplayEnabled == enabled) return
        resetSecondaryTrafficSignSpeech()
        preferences.edit().putBoolean(KEY_OTHER_TRAFFIC_SIGN_DISPLAY_ENABLED, enabled).apply()
        updateState { copy(otherTrafficSignDisplayEnabled = enabled) }
    }

    /** Presentation-only callback. This path never invokes the speed resolver or passage persistence. */
    fun submitTrafficSignDisplayObservation(observation: TrafficSignDisplayObservation) {
        fun applicable(): Boolean {
            if (TSRLiveSignAdmission.blocks(observation.applicabilityDecision)) return false
            if (TSRApplicabilityConfiguration.defaultMode == "shadow") return true
            val decision = observation.applicabilityDecision ?: return false
            val context = latestTrafficSignContext ?: return false
            return decision.scope.sessionId == trafficSignDriveSessionId && decision.scope.contextGeneration == trafficSignGeneration.get() &&
                decision.scope.bundleId == context.bundleSha256 && decision.scope.traversalEpoch == context.traversalEpoch &&
                TSRApplicabilityAuthority.allows(decision, decision.scope, decision.frameId, decision.trackId, "display")
        }
        if (!applicable()) return
        if (TrafficSignDisplayPolicy.accepted(listOf(TrafficSignDetection(observation.candidate))) == null) return
        val observedAt = observation.capturedAtUtc ?: return
        val expectedRevision = trafficSignStateRevision.get()
        // Keep end evidence available to the concurrent authoritative passage path,
        // as before. Display/speech admission is rechecked on the main lane below.
        if (observation.isSpeedLimitEnd && observation.generation == trafficSignGeneration.get() &&
            observation.driveSessionId == trafficSignDriveSessionId &&
            synchronized(trafficSignStateLock) { visionDismissalGate.permits(observation.candidate.trackId, observedAt) }) {
            pendingTrafficSignEndDisplay = observation.candidate.rawClassId to observedAt.toEpochMilli()
        }
        mainHandler.post {
            if (isDisposed.get()) return@post
            synchronizeTrafficSignSpeechGeneration()
            val currentGeneration = trafficSignGeneration.get()
            if (observation.generation != currentGeneration || observation.driveSessionId != trafficSignDriveSessionId) {
                noteTrafficSignDebugMismatch(
                    reason = "display_observation_rejected",
                    details = mapOf(
                        "eventGeneration" to observation.generation,
                        "currentGeneration" to currentGeneration,
                        "eventSessionId" to observation.driveSessionId,
                        "currentSessionId" to trafficSignDriveSessionId,
                    ),
                )
                return@post
            }
            if (trafficSignStateRevision.get() != expectedRevision || !applicable() ||
                !synchronized(trafficSignStateLock) { visionDismissalGate.permits(observation.candidate.trackId, observedAt) } ||
                !isTrafficSignRecognitionRuntimeEnabled() || uiState.appScreenshotState != null ||
                !trafficSignDisplayDeliveryGate.accept(observation, currentGeneration, trafficSignDriveSessionId)) return@post
            updateState { copy(retainedTrafficSignSupplementaryText = TrafficSignSupplementaryDisplayPolicy.retained(
                retainedTrafficSignSupplementaryText, observation.candidate.rawClassId, now = clock.instant())) }
            if (!uiState.otherTrafficSignDisplayEnabled) return@post
            val next = TrafficSignDisplayPolicy.next(uiState.lastTrafficSignPictogram, observation, trafficSignDisplayCatalog)
            val pictogram = next?.takeIf { it.classId == observation.candidate.rawClassId && it.imagePath != null }
            if (pictogram == null) {
                updateState { copy(lastTrafficSignPictogram = next) }
                return@post
            }
            if (updateCameraSecondaryExpiry(pictogram, observation.driveSessionId)) return@post
            inventorySignRuntime.replaceSecondaryWithCamera()
            updateState {
                copy(lastTrafficSignPictogram = next, cameraSecondaryExpired = false,
                    cameraSecondaryPresentationId = "camera:${pictogram.classId}:${observation.candidate.trackId.orEmpty()}",
                    inventorySignPictogram = null, inventorySignParameterText = null,
                    inventorySignCode = null, inventorySignSourceId = null, inventorySignPresentationId = null)
            }
            val locale = Locale.getDefault()
            val phrase = pictogram.spokenText(locale)
            secondarySignSpeechGate.consume(
                classId = pictogram.classId, observedAt = observedAt, now = clock.instant(),
                canSpeak = phrase != null && SecondaryTrafficSignSpeechPolicy.canSpeak(
                    mode = uiState.trafficSignFeedbackMode,
                    displayEnabled = uiState.otherTrafficSignDisplayEnabled,
                    runtimeEnabled = isTrafficSignRecognitionRuntimeEnabled(),
                    liveFrame = observation.source == TrafficSignInputSource.LIVE_FRAME,
                    speedKmh = uiState.currentSpeedKmh,
                    captureIdle = uiState.speedCaptureMode == SpeedCaptureModeState.IDLE,
                    speechIdle = isSpeechIdle(),
                    primaryFeedbackPending = observation.hasPrimaryFeedback,
                    visionDismissalIdle = visionDismissalWindow.evidence == null && activeVisionDismissalSession == null,
                ),
            ) {
                if (observation.generation != trafficSignGeneration.get() ||
                    observation.driveSessionId != trafficSignDriveSessionId ||
                    trafficSignStateRevision.get() != expectedRevision || !applicable() ||
                    !synchronized(trafficSignStateLock) { visionDismissalGate.permits(observation.candidate.trackId, observedAt) }) false
                else speakSecondaryTrafficSign(requireNotNull(phrase), locale)
            }
            currentSupplementaryText()?.let(::maybeSpeakSupplementaryText)
        }
    }

    private fun updateCameraSecondaryExpiry(sign: TrafficSignPictogram, driveSessionId: String): Boolean {
        if (cameraSecondaryWindowSession != driveSessionId) {
            cameraSecondaryWindowSession = driveSessionId
            cameraSecondaryDisplayWindow = SecondarySignDisplayWindow()
        }
        val now = SystemClock.uptimeMillis()
        val presentation = SecondarySignDisplayPolicy.presentation(sign.classId, sign.signCode, trafficSignDisplayCatalog.country)
        val deadline = if (presentation == SecondarySignDisplayPolicy.Presentation.BRIEF) cameraSecondaryDisplayWindow.observe(sign.classId, now) else null
        if (deadline != null && deadline <= now) return true
        if (deadline != cameraSecondaryDeadline) {
            cameraSecondaryDeadline = deadline
            cameraSecondaryExpiry?.let(mainHandler::removeCallbacks)
            cameraSecondaryExpiry = null
            if (deadline != null) {
                val callback = Runnable { updateState { copy(cameraSecondaryExpired = true) } }
                cameraSecondaryExpiry = callback
                mainHandler.postAtTime(callback, deadline)
            }
        }
        return false
    }

    private fun scheduleInventorySecondaryExpiry(sign: InventorySign?, triggeredAt: Instant?, presentationId: String?) {
        inventorySecondaryExpiry?.let(mainHandler::removeCallbacks)
        inventorySecondaryExpiry = null
        if (sign == null || triggeredAt == null || presentationId == null) return
        val brief = SecondarySignDisplayPolicy.inventoryPresentation(sign) == SecondarySignDisplayPolicy.Presentation.BRIEF
        val expiresIn = if (sign.sourceId == "mapillary-eval") sign.mapillaryDisplayExpiresAt?.let {
            Duration.between(clock.instant(), it.plusMillis(1))
                .toMillis().coerceAtLeast(0)
        } else null
        val delay = if (brief) minOf(SecondarySignDisplayPolicy.lifetimeMs, expiresIn ?: Long.MAX_VALUE)
            else expiresIn ?: return
        val callback = Runnable {
            if (uiState.inventorySignPresentationId == presentationId && !isDisposed.get()) {
                inventorySignRuntime.expireSecondary(sign.id, triggeredAt)
                updateState { copy(inventorySignPictogram = null, inventorySignParameterText = null, inventorySignCode = null,
                    inventorySignSourceId = null, inventorySignPresentationId = null) }
            }
        }
        inventorySecondaryExpiry = callback
        mainHandler.postDelayed(callback, delay)
    }

    private fun currentSupplementaryText(): TrafficSignSupplementaryTextObservation? =
        uiState.trafficSignSupplementaryText?.takeIf {
            it.generation == trafficSignGeneration.get() && it.driveSessionId == trafficSignDriveSessionId && it.isFresh(clock.instant())
        }

    /** OCR is presentation-only and cannot change the speed resolver, corrections or captures. */
    internal fun onTrafficSignSupplementaryTextUpdate(update: TrafficSignSupplementaryTextUpdate) {
        mainHandler.post {
            if (isDisposed.get() || update.scope.generation != trafficSignGeneration.get() ||
                update.scope.driveSessionId != trafficSignDriveSessionId || !isTrafficSignRecognitionRuntimeEnabled() ||
                uiState.appScreenshotState != null) return@post
            val observation = update.observation?.takeIf { it.hasText && it.isFresh(clock.instant()) &&
                synchronized(trafficSignStateLock) { visionDismissalGate.permits(it.physicalSignId, it.firstSeenAt) } }
            // A temporary visual miss keeps only already confirmed, fresh evidence. A present
            // replacement clears the old text immediately, including another sign of the same class.
            if (observation == null && !update.primaryPresent) return@post
            presentTrafficSignSupplementaryText(observation)
        }
    }

    internal fun presentTrafficSignSupplementaryText(observation: TrafficSignSupplementaryTextObservation?) {
        if (observation != null) updateState { copy(retainedTrafficSignSupplementaryText = TrafficSignSupplementaryDisplayPolicy.retained(
            retainedTrafficSignSupplementaryText, observation.primaryClassId, observation, clock.instant())) }
        supplementaryExpiry?.let(mainHandler::removeCallbacks)
        supplementaryExpiry = null
        updateState { copy(trafficSignSupplementaryText = observation) }
        if (observation == null) {
            return
        }
        val expiry = Runnable {
            if (uiState.trafficSignSupplementaryText == observation) {
                updateState { copy(trafficSignSupplementaryText = null, trafficSignPendingSpeedKmh = null) }
                // Freshness gates starting speech. An admitted utterance may
                // finish after the source frame ages out, as on iPhone.
            }
        }
        supplementaryExpiry = expiry
        mainHandler.postDelayed(expiry, (3_000L - Duration.between(observation.observedAt, clock.instant()).toMillis()).coerceAtLeast(1L))
        maybeSpeakSupplementaryText(observation)
    }

    private fun markSupplementaryTextSpoken(observation: TrafficSignSupplementaryTextObservation) {
        supplementarySpeechIncludedKey = observation.presentationKey
        supplementarySignSpeechGate.consume(observation.speechKey, observation.observedAt, clock.instant(), true) { true }
    }

    private fun maybeSpeakSupplementaryText(observation: TrafficSignSupplementaryTextObservation) {
        if (observation.presentationKey == supplementarySpeechIncludedKey) return
        val numeric = observation.matchesNumeric(uiState.speedLimitKmh, uiState.cameraSpeedLimitEvidence)
        val pictogram = uiState.otherTrafficSignDisplayEnabled && observation.matchesPictogram(uiState.lastTrafficSignPictogram?.classId)
        if (!numeric && !pictogram) return
        // Numeric speed feedback owns the first announcement. OCR arriving later may add a
        // low-priority follow-up, but cannot jump ahead of a new primary sign's speed feedback.
        val primaryFeedbackPending = numeric && lastNumericSignFeedback?.let {
            it.first == observation.generation && it.second == observation.primarySpeedKmh && it.third >= observation.firstSeenAt
        } != true
        val locale = TrafficSignOCRLanguageContext.speechLocale(observation.rawText ?: observation.text) ?: return
        val emitted = supplementarySignSpeechGate.consume(observation.speechKey, observation.observedAt, clock.instant(),
            SecondaryTrafficSignSpeechPolicy.canSpeak(uiState.trafficSignFeedbackMode,
                displayEnabled = numeric || uiState.otherTrafficSignDisplayEnabled,
                runtimeEnabled = isTrafficSignRecognitionRuntimeEnabled(), liveFrame = true,
                speedKmh = uiState.currentSpeedKmh, captureIdle = uiState.speedCaptureMode == SpeedCaptureModeState.IDLE,
                speechIdle = isSpeechIdle(), primaryFeedbackPending = primaryFeedbackPending,
                visionDismissalIdle = visionDismissalWindow.evidence == null && activeVisionDismissalSession == null)) {
            if (currentSupplementaryText() != observation) false
            else speakSecondaryTrafficSign(observation.spokenText(locale), locale, observation.presentationKey).also {
                if (it) supplementarySpeechIncludedKey = observation.presentationKey
            }
        }
        val reason = when {
            emitted -> "submitted"
            primaryFeedbackPending -> "primary_feedback_pending"
            !isSpeechIdle() -> "speech_busy"
            else -> "mode_motion_capture_or_dedup_gate"
        }
        val signature = "${observation.presentationKey}:$reason"
        if (signature != lastSupplementarySpeechDiagnostic) {
            lastSupplementarySpeechDiagnostic = signature
            appendRuntimeDiagnosticEvent("supplementary_speech", mapOf("decision" to reason,
                "primaryClassId" to observation.primaryClassId, "physicalSignId" to observation.physicalSignId,
                "frameId" to observation.frameId, "mode" to uiState.trafficSignFeedbackMode.name,
                "sourceAgeMs" to Duration.between(observation.observedAt, clock.instant()).toMillis()))
        }
    }

    private fun resetSecondaryTrafficSignSpeech(resetDedup: Boolean = true) {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            val expectedGeneration = trafficSignGeneration.get()
            mainHandler.post {
                if (expectedGeneration == trafficSignGeneration.get()) resetSecondaryTrafficSignSpeech(resetDedup)
            }
            return
        }
        if (resetDedup) { secondarySignSpeechGate.reset(); supplementarySignSpeechGate.reset(); supplementarySpeechIncludedKey = null }
        trafficSignDisplayDeliveryGate.reset()
        secondarySpeechGeneration = trafficSignGeneration.get()
        // Cancel only our own low-priority utterance, never a capture prompt or speed warning.
        if (speechPlaybackState.hasSecondaryUtterance) stopSpeech()
    }

    private fun synchronizeTrafficSignSpeechGeneration() {
        // Road/city/context generations cancel delivery and playback, but a sign
        // continuously in view must not be announced once per road segment.
        if (secondarySpeechGeneration != trafficSignGeneration.get()) resetSecondaryTrafficSignSpeech(resetDedup = false)
    }

    private fun showTrafficSignEndOverlay(expectedGeneration: Long, expectedSession: String?, sign: TrafficSignPictogram?,
                                         evidence: TrafficSignPassageEvent? = null) {
        mainHandler.post {
            if (expectedGeneration != trafficSignGeneration.get() || expectedSession != trafficSignDriveSessionId || !isDriving) return@post
            if (isDisposed.get()) return@post
            if (evidence != null && !synchronized(trafficSignStateLock) {
                    visionDismissalGate.permits(evidence.physicalTrackId, evidence.firstSeenAtUtc)
                }) return@post
            trafficSignEndOverlayGeneration += 1L
            val generation = trafficSignEndOverlayGeneration
            trafficSignEndOverlayHideRunnable?.let(mainHandler::removeCallbacks)
            updateState { copy(isTrafficSignEndOverlayVisible = true, trafficSignEndPictogram = sign) }
            val hide = Runnable {
                if (generation == trafficSignEndOverlayGeneration) {
                    updateState { copy(isTrafficSignEndOverlayVisible = false, trafficSignEndPictogram = null) }
                }
            }
            trafficSignEndOverlayHideRunnable = hide
            mainHandler.postDelayed(hide, trafficSignEndOverlayDurationMs)
        }
    }

    fun onCameraPermissionResult(granted: Boolean) {
        if (!granted) {
            if (driveRecorderEnabled) {
                driveRecorderEnabled = false
                updateState { copy(driveRecorderState = DriveRecorderState.DENIED) }
            }
            onTrafficSignCameraRuntimeStateChanged(
                TrafficSignCameraRuntimeState.DENIED,
                ConsumerRuntimeText.CAMERA_PERMISSION_DENIED.text(),
            )
            return
        }
        reconcileTrafficSignCamera()
    }

    internal fun onTrafficSignCameraAnalysisDiagnostic(stage: String, details: Map<String, Any?>) {
        // JSONObject.put treats an arbitrary Map as a string on Android; its Map
        // constructor recursively preserves nested counters/timings as JSON objects.
        val structured = details.mapValues { (_, value) -> if (value is Map<*, *>) JSONObject(value) else value }
        appendRuntimeDiagnosticEvent("traffic_sign_camera_analysis", structured + ("stage" to stage))
    }

    fun onTrafficSignCameraRuntimeStateChanged(
        state: TrafficSignCameraRuntimeState,
        detail: String,
    ) {
        if (state in setOf(
                TrafficSignCameraRuntimeState.FAILED,
                TrafficSignCameraRuntimeState.UNAVAILABLE,
                TrafficSignCameraRuntimeState.DENIED,
            ) && isTrafficSignRecognitionRuntimeEnabled()
        ) {
            noteTrafficSignDebugIssue(
                issue = TrafficSignDebugIndicator.RUNTIME_UNHEALTHY,
                reason = "camera_runtime_state",
                details = mapOf("state" to state.name.lowercase(Locale.US), "detail" to detail),
            )
        }
        signCollection.cameraChanged(state == TrafficSignCameraRuntimeState.ACTIVE && isTrafficSignRecognitionRuntimeEnabled())
        if (state == TrafficSignCameraRuntimeState.ACTIVE && isPhotoCaptureSessionEnabled()) beginPanoramaxCaptureSession()
        if (state in setOf(TrafficSignCameraRuntimeState.DISABLED, TrafficSignCameraRuntimeState.FAILED,
                TrafficSignCameraRuntimeState.UNAVAILABLE, TrafficSignCameraRuntimeState.DENIED)) endPanoramaxCaptureSession()
        if (driveRecorderEnabled) {
            val recorderState = when (state) {
                TrafficSignCameraRuntimeState.ACTIVE -> DriveRecorderState.RECORDING
                TrafficSignCameraRuntimeState.REQUESTING_PERMISSION -> DriveRecorderState.REQUESTING_PERMISSION
                TrafficSignCameraRuntimeState.STARTING -> DriveRecorderState.PREPARING
                TrafficSignCameraRuntimeState.DENIED -> DriveRecorderState.DENIED
                TrafficSignCameraRuntimeState.UNAVAILABLE -> DriveRecorderState.UNAVAILABLE
                TrafficSignCameraRuntimeState.FAILED -> DriveRecorderState.FAILED
                TrafficSignCameraRuntimeState.DISABLED -> DriveRecorderState.DISABLED
            }
            updateState { copy(driveRecorderState = recorderState) }
            if (state == TrafficSignCameraRuntimeState.ACTIVE && isPhotoCaptureSessionEnabled()) beginPanoramaxCaptureSession()
            if (state == TrafficSignCameraRuntimeState.ACTIVE) ensureDashcamRecordingIfCameraActive(state)
            if (state in setOf(TrafficSignCameraRuntimeState.FAILED, TrafficSignCameraRuntimeState.UNAVAILABLE, TrafficSignCameraRuntimeState.DENIED)) {
                driveRecorderEnabled = false
                endPanoramaxCaptureSession()
            }
        }
        postState {
            if (trafficSignCameraRuntimeState != state && state in setOf(
                    TrafficSignCameraRuntimeState.DISABLED, TrafficSignCameraRuntimeState.FAILED,
                    TrafficSignCameraRuntimeState.UNAVAILABLE, TrafficSignCameraRuntimeState.DENIED,
                )) resetSecondaryTrafficSignSpeech()
            copy(
                panoramaxPhotoOutputReady = panoramaxPhotoOutputReady && state !in setOf(
                    TrafficSignCameraRuntimeState.DISABLED, TrafficSignCameraRuntimeState.FAILED,
                    TrafficSignCameraRuntimeState.UNAVAILABLE, TrafficSignCameraRuntimeState.DENIED),
                trafficSignCameraRuntimeState = state,
                trafficSignCameraRuntimeDetail = if (trafficSignRecognitionUnavailable && state == TrafficSignCameraRuntimeState.ACTIVE) trafficSignCameraRuntimeDetail else detail,
                driveRecorderPanoramaxActive = isPanoramaxCaptureEnabled() && state == TrafficSignCameraRuntimeState.ACTIVE,
                trafficSignDebugRuntimeUnhealthy = trafficSignDebugRuntimeUnhealthy
                    || state in setOf(
                        TrafficSignCameraRuntimeState.FAILED,
                        TrafficSignCameraRuntimeState.UNAVAILABLE,
                        TrafficSignCameraRuntimeState.DENIED,
                    ),
            )
        }
        appendRuntimeDiagnosticEvent(
            event = "traffic_sign_camera_runtime",
            details = mapOf(
                "state" to state.name.lowercase(Locale.US),
                "detail" to detail,
                "recognitionSelected" to uiState.trafficSignRecognitionEnabled,
                "recognitionEnabled" to isTrafficSignRecognitionRuntimeEnabled(),
                "recognitionStatus" to recognitionStatus(uiState).name.lowercase(Locale.US),
                "photosEnabled" to isPanoramaxCaptureEnabled(),
            ),
        )
    }

    fun onDashcamRecordingFinalized(path: String, success: Boolean, detail: String?) {
        if (activeDashcamPath == path) activeDashcamPath = null
        if (!(BuildConfig.DEBUG && isolatedTestDashcamPaths.contains(path))) {
            submitBackgroundTask { cleanupDashcamRecordings() }
        }
        postState {
            if (path != latestDashcamEventPath) copy(dashcamRecordings = listDashcamRecordings()) else
            copy(driveRecorderState = if (driveRecorderEnabled) driveRecorderState else DriveRecorderState.DISABLED,
                dashcamRecordings = listDashcamRecordings(),
                lastError = if (success) "" else detail.orEmpty())
        }
        // State-change callbacks above are posted in order. Wait until the
        // finalized movie is reflected in UI state before invoking the action.
        mainHandler.post {
            if (isDisposed.get() || path != latestDashcamEventPath) return@post
            val wasWaiting = dashcamButtonActionGate.isWaiting
            mainHandler.removeCallbacks(dashcamButtonActionTimeout)
            if (wasWaiting) updateState { copy(dashcamButtonActionPending = false,
                dashcamButtonActionError = if (success) null else detail?.takeIf(String::isNotBlank)
                    ?: appContext.getString(R.string.ui_video_save_failed)) }
            dashcamButtonActionGate.onFinalized(path, success)
        }
    }

    fun currentSpeedMetersPerSecondForTrafficSignAnalysis(): Double =
        (uiState.currentSpeedKmh / 3.6).takeIf { it.isFinite() && it >= 0.0 } ?: 0.0

    private fun appendCaptureConfigurationDiagnostic(reason: String) {
        val details = mapOf(
            "schemaVersion" to 1, "reason" to reason,
            "photosSelected" to panoramaxCaptureEnabled, "photosEnabled" to isPanoramaxCaptureEnabled(),
            "dashcamEnabled" to isDashcamRecordingEnabled(), "recognitionEnabled" to isTrafficSignRecognitionRuntimeEnabled(),
            "recognitionSelected" to uiState.trafficSignRecognitionEnabled,
            "recognitionStatus" to recognitionStatus(uiState).name.lowercase(Locale.US),
            "automaticPhotoMode" to if (uiState.panoramaxInventorySignsOnly) "inventory_sign" else if (uiState.panoramaxRecognizedSignsOnly) "recognized_sign" else "cadence",
            "applicationActive" to applicationActive, "driving" to isDriving,
            "visualCalibrationActive" to isVisualCalibrationActive(),
            "visualCalibrationRevision" to visualRoadCalibration?.revision,
            "showDetectedLanes" to uiState.showDetectedLanes,
            "laneOverlaySource" to "independent_preview",
            "previewVisibilityAvailable" to true, "previewVisible" to lanePreviewVisible,
            "previewGeometryAvailable" to (lanePreviewGeometry != null))
        debugLogPersistence.withLock {
            if (diagnosticJournalPolicy.shouldLogCaptureConfiguration(details, debugLogPersistence.ticket())) {
                appendRuntimeDiagnosticEvent("capture_configuration", details)
            }
        }
    }

    private fun reconcileTrafficSignCamera(reason: String = "capture_state") {
        reconciledManualPhotoCameraDemand = isManualPhotoCameraRequested()
        val shouldRun = !shouldPresentOnboarding() && (isTrafficSignRecognitionRuntimeEnabled() || isDriveRecorderSessionActive() || isPanoramaxCaptureEnabled() || reconciledManualPhotoCameraDemand || isVisualCalibrationActive()) && uiState.appScreenshotState == null
        appendCaptureConfigurationDiagnostic(reason)
        if (!isPhotoCaptureSessionEnabled()) endPanoramaxCaptureSession()
        if (!shouldRun) {
            clearLanePreview()
            host?.stopTrafficSignCamera()
            updateState {
                copy(
                    trafficSignCameraRuntimeState = TrafficSignCameraRuntimeState.DISABLED,
                    trafficSignCameraRuntimeDetail = ConsumerRuntimeText.CAMERA_DISABLED.text(),
                )
            }
            return
        }
        if (hasCameraPermission()) {
            host?.startTrafficSignCamera()
            ensurePanoramaxCaptureSessionIfCameraActive()
            updateState { copy(driveRecorderPanoramaxActive = isPanoramaxCaptureEnabled() &&
                trafficSignCameraRuntimeState == TrafficSignCameraRuntimeState.ACTIVE && panoramaxCaptureSessionId != null) }
            // Reusing an already-active shared camera does not emit another ACTIVE callback.
            // Bring the recorder state across the same boundary synchronously so the movie
            // consumer and Panoramax capture are not left in PREPARING forever.
            if (driveRecorderEnabled && uiState.trafficSignCameraRuntimeState == TrafficSignCameraRuntimeState.ACTIVE) {
                updateState {
                    copy(
                        driveRecorderState = DriveRecorderState.RECORDING,
                        driveRecorderPanoramaxActive = isPanoramaxCaptureEnabled(),
                    )
                }
            }
        } else if (DrivingPhotoCapturePolicy.canRequestCameraPermission(
                uiState.currentSpeedKmh, uiState.drivingControlsAllowed) &&
            uiState.trafficSignCameraRuntimeState != TrafficSignCameraRuntimeState.REQUESTING_PERMISSION) {
            updateState {
                copy(
                    trafficSignCameraRuntimeState = TrafficSignCameraRuntimeState.REQUESTING_PERMISSION,
                    trafficSignCameraRuntimeDetail = ConsumerRuntimeText.CAMERA_PERMISSION_REQUESTED.text(),
                )
            }
            host?.requestCameraPermission()
        }
    }

    /** Coherent road-context snapshot captured by the live CameraX/LiteRT lane for each accepted frame. */
    fun currentTrafficSignDetectionContext(): TrafficSignDetectionContextSnapshotValue? =
        synchronized(trafficSignStateLock) {
            val (generation, writePermitted) = trafficSignGeneration.snapshot()
            if (!writePermitted || !isTrafficSignRecognitionRuntimeEnabled() || uiState.trafficSignRecognitionUnavailable) {
                null
            } else latestTrafficSignContext?.let { matchedContext ->
                val context = TrafficSignRoadContextFreshness.refreshedContext(
                    matchedContext, latestTrafficSignMatchedPosition, latestTrafficSignPosition, clock.millis(),
                ) ?: return@let null
                if (!context.isValidForTrafficSignDebugging()) {
                    noteTrafficSignDebugRoadContextInvalid(context)
                } else {
                    clearTrafficSignDebugRoadContextInvalid()
                }
                TrafficSignDetectionContextSnapshotValue(
                    context = context,
                    generation = generation,
                    // A recognized sign may establish the active limit even
                    // while the vehicle is stationary. Runtime admission is
                    // the safety gate; vehicle speed is not.
                    runtimeActivationEligible = isTrafficSignRecognitionRuntimeEnabled(),
                    driveSessionId = trafficSignDriveSessionId,
                    applicabilityMapFix = latestTrafficSignMapFix,
                    collectionPhoneRoadMatch = latestCollectionPhoneRoadMatch,
                )
            } ?: run {
                noteTrafficSignDebugRoadContextInvalid(null)
                null
            }
        }

    private fun TrafficSignDetectionContext.isValidForTrafficSignDebugging(): Boolean =
        !wayId.isNullOrBlank() && matchedWayStable && hasVerifiedBundle

    private fun noteTrafficSignDebugRoadContextInvalid(context: TrafficSignDetectionContext?) {
        val reason = when {
            context == null -> "missing"
            context.wayId.isNullOrBlank() -> "way_unmatched"
            !context.matchedWayStable -> "way_unstable"
            !context.hasVerifiedBundle -> "bundle_unverified"
            else -> "invalid"
        }
        noteTrafficSignDebugIssue(
            issue = TrafficSignDebugIndicator.INVALID_ROAD_CONTEXT,
            reason = "road_context_invalid",
            details = mapOf(
                "reason" to reason,
                "wayId" to context?.wayId,
                "matchedWayStable" to context?.matchedWayStable,
                "hasVerifiedBundle" to context?.hasVerifiedBundle,
            ),
        )
    }

    private fun clearTrafficSignDebugRoadContextInvalid() {
        if (uiState.trafficSignDebugRoadContextInvalid) {
            updateState { copy(trafficSignDebugRoadContextInvalid = false) }
        }
    }

    private fun noteTrafficSignDebugMismatch(
        reason: String,
        details: Map<String, Any?> = emptyMap(),
    ) {
        noteTrafficSignDebugIssue(
            issue = TrafficSignDebugIndicator.GENERATION_SESSION_CONTEXT_MISMATCH,
            reason = reason,
            details = details,
        )
    }

    private fun noteTrafficSignDebugIssue(
        issue: TrafficSignDebugIndicator,
        reason: String,
        details: Map<String, Any?> = emptyMap(),
    ) {
        val signature = buildString {
            append(issue.name)
            append('|')
            append(reason)
            details.toSortedMap().forEach { (key, value) ->
                append('|')
                append(key)
                append('=')
                append(value)
            }
        }
        val now = clock.millis()
        if (signature != lastTrafficSignDebugLogSignature || now - lastTrafficSignDebugLogAtMs >= 5_000L) {
            lastTrafficSignDebugLogSignature = signature
            lastTrafficSignDebugLogAtMs = now
            appendRuntimeDiagnosticEvent(
                event = "traffic_sign_debug_issue",
                details = details + mapOf(
                    "issue" to issue.name.lowercase(Locale.US),
                    "reason" to reason,
                    "trafficSignGeneration" to trafficSignGeneration.get(),
                    "driveSessionId" to trafficSignDriveSessionId,
                ),
            )
        }
        updateState {
            when (issue) {
                TrafficSignDebugIndicator.INVALID_ROAD_CONTEXT -> copy(trafficSignDebugRoadContextInvalid = true)
                TrafficSignDebugIndicator.GENERATION_SESSION_CONTEXT_MISMATCH -> copy(
                    trafficSignDebugGenerationSessionContextMismatch = true,
                )
                TrafficSignDebugIndicator.RUNTIME_UNHEALTHY -> copy(trafficSignDebugRuntimeUnhealthy = true)
                TrafficSignDebugIndicator.NORMAL -> this
            }
        }
    }

    /**
     * Accepts only an already-finalized live-frame passage. Visibility events
     * and the v2 shadow lane have no API path into the authoritative resolver.
     */
    fun submitFinalizedTrafficSignPassage(event: TrafficSignPassageEvent): Boolean {
        if (!event.permitsApplicability()) return false
        val submittedAtNanos = System.nanoTime()
        val currentGeneration = trafficSignGeneration.get()
        val generationMismatch = event.generation != currentGeneration
        val sessionMismatch = event.driveSessionId != trafficSignDriveSessionId
        if (generationMismatch || sessionMismatch) {
            noteTrafficSignDebugMismatch(
                reason = "passage_rejected",
                details = mapOf(
                    "eventGeneration" to event.generation,
                    "currentGeneration" to currentGeneration,
                    "eventSessionId" to event.driveSessionId,
                    "currentSessionId" to trafficSignDriveSessionId,
                ),
            )
            return false
        }
        if (!uiState.trafficSignRecognitionEnabled || !isDriving) {
            return false
        }
        return submitTrafficSignDeliveryTask {
            val startedAtNanos = System.nanoTime()
            val backgroundGenerationMismatch = event.generation != trafficSignGeneration.get()
            val backgroundSessionMismatch = event.driveSessionId != trafficSignDriveSessionId
            if (backgroundGenerationMismatch || backgroundSessionMismatch) {
                noteTrafficSignDebugMismatch(
                    reason = "passage_background_rejected",
                    details = mapOf(
                        "eventGeneration" to event.generation,
                        "currentGeneration" to trafficSignGeneration.get(),
                        "eventSessionId" to event.driveSessionId,
                        "currentSessionId" to trafficSignDriveSessionId,
                    ),
                )
                return@submitTrafficSignDeliveryTask
            }
            if (!uiState.trafficSignRecognitionEnabled || !isDriving) {
                return@submitTrafficSignDeliveryTask
            }
            val outcome = synchronized(trafficSignStateLock) {
                if (blocksUnverifiedOCRParent(event.physicalTrackId) || blocksUnverifiedOCRParent(event.applicabilityDecision?.trackId)) return@synchronized null
                if(event.action.kind in setOf(TrafficSignActionKind.POSTED_MAXIMUM,TrafficSignActionKind.ZONE_START,TrafficSignActionKind.TEMPORARY_MAXIMUM) &&
                    !conditionalOCRAuthorityGate.permitsPlain(event.physicalTrackId,conditionalOCRAuthorityScope())) return@synchronized null
                if (!visionDismissalGate.permits(event.physicalTrackId, event.firstSeenAtUtc)) return@synchronized null
                // Invalidation advances the generation before taking this lock. Recheck all
                // admission state here so an old callback cannot mutate the resolver after a
                // disable, stop, or bundle replacement has logically taken effect.
                val freshContext = latestTrafficSignContext?.let {
                    TrafficSignRoadContextFreshness.refreshedContext(
                        it, latestTrafficSignMatchedPosition, latestTrafficSignPosition, clock.millis(),
                    )
                }
                val contextCurrent = freshContext != null && trafficSignPassageContextIsCurrent(event, freshContext)
                if (!uiState.trafficSignRecognitionEnabled || !isDriving ||
                    event.generation != trafficSignGeneration.get() ||
                    event.driveSessionId != trafficSignDriveSessionId ||
                    !contextCurrent
                ) {
                    if (!contextCurrent) {
                        noteTrafficSignDebugMismatch(
                            reason = "passage_context_rejected",
                            details = mapOf(
                                "eventGeneration" to event.generation,
                                "currentGeneration" to trafficSignGeneration.get(),
                                "eventSessionId" to event.driveSessionId,
                                "currentSessionId" to trafficSignDriveSessionId,
                                "currentWayId" to latestTrafficSignContext?.wayId,
                            ),
                        )
                    }
                    return@synchronized null
                }
                val structuralReset = event.overrideEligible && !event.action.isConditional && event.permitsApplicability() && event.action.kind in setOf(TrafficSignActionKind.CITY_ENTRY, TrafficSignActionKind.CITY_EXIT,
                    TrafficSignActionKind.MAXIMUM_SPEED_END, TrafficSignActionKind.ALL_RESTRICTIONS_END)
                if (structuralReset) activeLocalSpeedCorrection = null
                val base = if (structuralReset && latestTrafficSignBase.isUserCorrection) {
                    TrafficSignBaseLimit(null, EffectiveSpeedLimitSource.NONE, "structural_scope_reset")
                } else latestTrafficSignBase
                latestTrafficSignBase = base
                var effective = trafficSignResolver.commit(
                    event,
                    base,
                    fallbackSpeedLimitAfterEnd = speedLimitFallbackAfterEnd(event.action),
                )
                freshContext?.let { current ->
                    effective = trafficSignResolver.reconcile(
                        TrafficSignRoadMatch(
                            context = current,
                            matchedAtUtc = clock.instant(),
                            stabilized = current.matchedWayStable,
                        ),
                        base,
                    )
                }
                if (immediateTrafficSignOverride?.trackId == event.physicalTrackId) {
                    immediateTrafficSignOverride = null
                }
                val activated = trafficSignResolver.takeNewlyActivatedEvent()
                    ?.takeIf { trafficSignResolver.activeAssertion()?.event?.finalizedEventId == it.finalizedEventId }
                val applicableBoundary = structuralReset || event.action.kind in setOf(
                    TrafficSignActionKind.ZONE_END, TrafficSignActionKind.PEDESTRIAN_ZONE_END,
                    TrafficSignActionKind.MOTORWAY_EXIT, TrafficSignActionKind.MOTORROAD_EXIT)
                if (applicableBoundary && activated != null && !event.action.isConditional) {
                    conditionalCameraTracks.values.forEach {it.retired=true}
                    if (event.action.kind in setOf(TrafficSignActionKind.CITY_ENTRY, TrafficSignActionKind.CITY_EXIT)) {
                        val inside = event.action.kind == TrafficSignActionKind.CITY_ENTRY
                        cameraTownLocality.observe(inside, event.passageBoundary.timestampUtc,
                            event.activationContext?.countryCode ?: activeMapCountryCode)
                        latestTrafficSignInsideCity = inside
                        latestTrafficSignCitySource = CameraTownLocalityLatch.SOURCE
                    }
                    speedReference.boundary(when (event.action.kind) {
                        TrafficSignActionKind.CITY_ENTRY -> "city_entry"
                        TrafficSignActionKind.CITY_EXIT -> "city_exit"
                        else -> "applicable_end"
                    })
                }
                Triple(effective, activated, trafficSignResolver.takeNewlyPersistableEvent()) to
                    trafficSignStateRevision.incrementAndGet()
            } ?: return@submitTrafficSignDeliveryTask
            if (event.generation != trafficSignGeneration.get() || !uiState.trafficSignRecognitionEnabled || !isDriving) {
                return@submitTrafficSignDeliveryTask
            }
            val (resolved, revision) = outcome
            publishEffectiveTrafficSignLimit(resolved.first, resolved.second, event.generation,
                expectedRevision = revision, submittedAtNanos = submittedAtNanos)
            if (resolved.second != null && event.action.kind in setOf(
                    TrafficSignActionKind.MAXIMUM_SPEED_END, TrafficSignActionKind.ALL_RESTRICTIONS_END,
                    TrafficSignActionKind.ZONE_END, TrafficSignActionKind.PEDESTRIAN_ZONE_END,
                    TrafficSignActionKind.MOTORWAY_EXIT, TrafficSignActionKind.MOTORROAD_EXIT)) {
                val rawClass = pendingTrafficSignEndDisplay
                    ?.takeIf { kotlin.math.abs(event.lastSeenAtUtc.toEpochMilli() - it.second) <= 250 }?.first
                pendingTrafficSignEndDisplay = null
                showTrafficSignEndOverlay(event.generation, event.driveSessionId,
                    trafficSignDisplayCatalog.endSign(event.action, rawClass), event)
            }
            appendRuntimeDiagnosticEvent("traffic_sign_passage_delivery", mapOf(
                "eventId" to event.finalizedEventId,
                "queueWaitMs" to (startedAtNanos - submittedAtNanos) / 1_000_000.0,
                "resolutionMs" to (System.nanoTime() - startedAtNanos) / 1_000_000.0,
                "effectiveSource" to resolved.first.source.name,
            ))
            resolved.third?.let { persistable ->
                submitBackgroundTask {
                    persistFinalizedTrafficSignPassage(
                        event = persistable,
                        resolvedLimit = resolved.first.resolution
                            ?.takeIf { resolved.second?.finalizedEventId == persistable.finalizedEventId }
                            ?: persistable.resolution,
                    )
                }
            }
        }
    }

    private fun invalidateTrafficSignGeneration(
        clearAssertion: Boolean,
        reason: String,
        permitWrites: Boolean,
        preserveDisplay: Boolean = false,
    ) {
        offeredVisionDismissalEvidence = null
        if (Looper.myLooper() == Looper.getMainLooper()) cancelVisionDismissalListening()
        else mainHandler.post { reconcileVisionDismissalListening() }
        val generation = trafficSignGeneration.incrementAndGet(permitWrites)
        val retainDisplay = DriveEvidencePresentation.retainSecondary(reason,preserveDisplay)
        if (!retainDisplay) {
            inventoryCaptureSignIds = emptyList()
            inventorySignRuntime.finish(clock.instant())
            updateState { copy(inventorySignPictogram = null, inventorySignParameterText = null, inventorySignCode = null,
                inventorySignSourceId = null, inventorySignPresentationId = null, cameraSecondaryPresentationId = null, bundleSpeedProvenance = null) }
        }
        supplementaryExpiry?.let(mainHandler::removeCallbacks)
        supplementaryExpiry = null
        lastNumericSignFeedback = null
        updateState { copy(trafficSignSupplementaryText = null, trafficSignPendingSpeedKmh = null,
            retainedTrafficSignSupplementaryText = retainedTrafficSignSupplementaryText.takeIf { retainDisplay }) }
        resetSecondaryTrafficSignSpeech(resetDedup = reason in setOf(
            "application_lifecycle", "independent_recognition_changed", "bundle_country_switch",
            "recognition_unavailable", "drive_started", "drive_stopped", "tsr_enabled", "tsr_disabled",
        ))
        feedbackGate.reset()
        synchronized(captureLock) { latestAnnotationDrafts = emptyList() }
        val base = synchronized(trafficSignStateLock) {
            trafficSignStateRevision.incrementAndGet()
            conditionalCameraTracks.values.forEach {track ->
                if(speedReference.cameraEvidenceIds().any {it in track.aliases}) speedReference.reevaluateCamera(track.id,null,track.originElapsed,track.originDistance)
            }
            conditionalCameraTracks.clear();conditionalCameraLeader=null;conditionalCameraScope=conditionalOCRAuthorityScope()
            if (clearAssertion) {
                trafficSignResolver.clear()
                immediateTrafficSignOverride = null
            }
            latestTrafficSignContext = null
            latestCollectionPhoneRoadMatch = null
            latestTrafficSignMatchedPosition = null
            latestResolverLocation = null
            latestTrafficSignDirection = TrafficSignTravelDirection.UNKNOWN
            latestTrafficSignInsideCity = null
            latestTrafficSignCitySource = null
            // Mount changes retain the camera assertion and its confirmed city context.
            if (clearAssertion || !preserveDisplay) trafficSignCityEntryTracker.reset()
            resetTrafficSignTraversalLocked()
            latestTrafficSignBase.effective()
        }
        updateState {
            if (preserveDisplay) copy(
                // Mounting changes pixel coordinates, not the meaning/expiry of
                // an already confirmed sign. Normal road and time invalidation
                // continue to govern the retained resolver assertion.
                trafficSignGeneration = generation,
                trafficSignDebugRoadContextInvalid = false,
                trafficSignDebugGenerationSessionContextMismatch = false,
                trafficSignDebugRuntimeUnhealthy = false,
            ) else copy(
                trafficSignGeneration = generation,
                lastTrafficSignPictogram = lastTrafficSignPictogram.takeIf { retainDisplay },
                isTrafficSignEndOverlayVisible = false,
                trafficSignDebugRoadContextInvalid = false,
                trafficSignDebugGenerationSessionContextMismatch = false,
                trafficSignDebugRuntimeUnhealthy = false,
                speedLimitKmh = base.resolution?.speedKmh,
                speedLimitDisplayText = if (base.resolution?.kind == TrafficSignResolvedLimitKind.WALK) "Schritt" else null,
                isUnlimitedSpeedLimitActive = base.resolution?.kind == TrafficSignResolvedLimitKind.UNLIMITED,
                effectiveSpeedLimitSource = base.source,
                effectiveSpeedLimitReason = reason,
                cameraSpeedLimitEvidence = false,
                trafficSignFinalConfidence = null,
                trafficSignAccumulatedSupport = null,
            )
        }
    }

    private fun persistFinalizedTrafficSignPassage(
        event: TrafficSignPassageEvent,
        resolvedLimit: TrafficSignResolvedLimit,
    ) {
        runCatching {
            val state = uiState
            val observation = localObservationStore.recordComputerVisionPassageIfNeeded(
                event = event,
                resolvedLimit = resolvedLimit,
                captureContext = LocalObservationCaptureContext(
                    lat = event.activationContext?.latitude ?: event.lastSeenContext?.latitude,
                    lon = event.activationContext?.longitude ?: event.lastSeenContext?.longitude,
                    headingDeg = event.activationContext?.headingDegrees ?: event.lastSeenContext?.headingDegrees,
                    roadCandidateIds = listOfNotNull(event.activationContext?.wayId, event.lastSeenContext?.wayId).distinct(),
                    cityContext = state.limitCityName,
                    streetContext = state.limitStreetName,
                    confidenceCalibrated = event.finalConfidence,
                    sourceVersion = state.activeBundleVersion,
                ),
                writeGate = trafficSignGeneration,
                generationIsCurrent = { it == trafficSignGeneration.get() },
                writePermitted = {
                    uiState.trafficSignRecognitionEnabled && isDriving && event.driveSessionId == trafficSignDriveSessionId &&
                        synchronized(trafficSignStateLock) { !blocksUnverifiedOCRParent(event.physicalTrackId) && !blocksUnverifiedOCRParent(event.applicabilityDecision?.trackId) }
                },
                writeAdmission = { markSuccessful -> admitFinalizedTrafficSignPassageWrite(event, markSuccessful) },
            )
            // Persisted evidence never becomes a second runtime speed source.
            observation
        }.onSuccess { observation ->
            if (observation != null) {
                val updated = localObservationStore.fetchObservations()
                postState { copy(localObservations = updated) }
            }
        }.onFailure { error ->
            appendRuntimeDiagnosticEvent(
                event = "traffic_sign_observation_failed",
                details = mapOf("eventId" to event.finalizedEventId, "error" to (error.message ?: error.javaClass.simpleName)),
            )
        }
    }

    /** Recheck mutable OCR authority and lifecycle immediately before the store
     * marks its transaction successful. The supplied closure takes only the
     * short generation gate; disk commit happens after both locks are released. */
    private fun admitFinalizedTrafficSignPassageWrite(
        event: TrafficSignPassageEvent,
        markSuccessful: () -> Boolean,
    ): Boolean = synchronized(trafficSignStateLock) {
        if (event.generation != trafficSignGeneration.get() || !uiState.trafficSignRecognitionEnabled || !isDriving ||
            event.driveSessionId != trafficSignDriveSessionId || blocksUnverifiedOCRParent(event.physicalTrackId) ||
            blocksUnverifiedOCRParent(event.applicabilityDecision?.trackId)
        ) false else markSuccessful()
    }

    private fun offerCameraReference(
        effective: EffectiveSpeedLimit,
        passage: TrafficSignPassageEvent? = null,
        immediateOverride: TrafficSignSpeedOverride? = synchronized(trafficSignStateLock) { immediateTrafficSignOverride },
    ) {
        if (effective.cameraEvidence && (effective.resolution == null || effective.resolution.kind == TrafficSignResolvedLimitKind.UNKNOWN)) {
            speedReference.pipelineAuthorityWithdrawn(passage?.physicalTrackId ?: synchronized(trafficSignStateLock) { trafficSignResolver.activeAssertion()?.event?.physicalTrackId } ?: effective.presentationReason)
        }
        if (!cameraTSRDaylightAllowed || effective.source != EffectiveSpeedLimitSource.CAMERA) return
        synchronized(trafficSignStateLock) {
            val active = trafficSignResolver.activeAssertion()?.event
            val offer = TrafficSignCameraReferenceOffer.select(
                presentationReason = effective.presentationReason,
                presentedSpeedKmh = effective.resolution?.takeIf { it.kind == TrafficSignResolvedLimitKind.NUMERIC }?.speedKmh,
                immediateTrackId = immediateOverride?.trackId,
                immediateSpeedKmh = immediateOverride?.speedKmh,
                passageTrackId = passage?.physicalTrackId,
                resolverTrackId = active?.physicalTrackId,
                resolverEnclosing = trafficSignResolver.hasActiveEnclosingSpeedRule(),
            ) ?: return
            if (blocksUnverifiedOCRParent(offer.trackId)) return
            effective.resolution?.referenceValue()?.let {
                val origin=conditionalCameraTracks.values.firstOrNull {offer.trackId in it.aliases}
                speedReference.camera(offer.evidenceId,it,offer.enclosing,
                    originalElapsedSeconds=origin?.originElapsed,originalDistanceMeters=origin?.originDistance)?.let { receipt ->
                    val fields = receipt.diagnosticFields + mapOf(
                        "provenance" to offer.provenance,
                        "presentationReason" to effective.presentationReason,
                    )
                    // Keep only one small snapshot; unchanged reconciles need no duplicate log.
                    if (fields != lastCameraReferenceOfferDiagnostic) {
                        lastCameraReferenceOfferDiagnostic = fields
                        val producerPassage = (passage ?: active)?.takeIf {
                            offer.provenance != "immediate" && it.physicalTrackId == offer.trackId
                        }
                        val producerEvent = uiState.trafficSignLastEvent?.takeIf {
                            offer.provenance == "immediate" && it.candidate?.trackId == offer.trackId &&
                                it.frameTimestampUtc == immediateOverride?.detectedAtUtc
                        }
                        val joined = fields + mapOf(
                            "producerCaptureTimestampUTC" to immediateOverride?.detectedAtUtc?.takeIf { offer.provenance == "immediate" }?.toString(),
                            "producerFrameId" to producerEvent?.frameId,
                            "producerSemanticKind" to producerEvent?.candidate?.semantic?.kind?.wireValue,
                            "producerPassageEventId" to producerPassage?.finalizedEventId,
                            "producerPassageAction" to producerPassage?.action?.kind?.wireValue,
                        )
                        // JSONObject.put does not recursively wrap Map values; preserve structured receipts.
                        appendRuntimeDiagnosticEvent("speed_reference_camera_offer_v1", joined.mapValues { JSONObject.wrap(it.value) })
                    }
                }
                offeredVisionDismissalEvidence = if (it.kind == "numeric" && it.kmh != null)
                    VisionDismissalEvidence(trafficSignGeneration.get(), offer.trackId, it.kmh) else null
            }
        }
    }

    private fun publishEffectiveTrafficSignLimit(
        effective: EffectiveSpeedLimit,
        passage: TrafficSignPassageEvent? = null,
        expectedGeneration: Long = trafficSignGeneration.get(),
        expectedRevision: Long,
        submittedAtNanos: Long,
    ) {
        val (presented, presentedOverride) = synchronized(trafficSignStateLock) {
            if (latestTrafficSignBase.isUserCorrection) return@synchronized latestTrafficSignBase.effective() to null
            val override = TrafficSignSpeedOverridePolicy.currentForPresentation(
                immediateTrafficSignOverride, latestTrafficSignContext, clock.instant(),
            )
            immediateTrafficSignOverride = override
            val selected = if (override != null && effective.source != EffectiveSpeedLimitSource.CAMERA &&
                !effective.isUserCorrection && !effective.cameraEvidence) {
                EffectiveSpeedLimit(
                    resolution = TrafficSignResolvedLimit(
                        TrafficSignResolvedLimitKind.NUMERIC,
                        override.speedKmh,
                    ),
                    source = EffectiveSpeedLimitSource.CAMERA,
                    presentationReason = "camera_confirmed_frames",
                    cameraEvidence = true,
                )
            } else {
                effective
            }
            selected to override
        }
        val resolution = presented.resolution
        if (passage != null && presented.source == EffectiveSpeedLimitSource.CAMERA && resolution?.kind == TrafficSignResolvedLimitKind.NUMERIC) {
            mainHandler.post {
                val context = passage.activationContext
                val speed = resolution.speedKmh
                // A GPS reconcile may advance the presentation revision while
                // retaining this exact camera assertion. It must not consume
                // the sign's one-shot feedback without playing it.
                val passageStillActive = synchronized(trafficSignStateLock) {
                    trafficSignGeneration.get() == expectedGeneration &&
                        trafficSignResolver.activeAssertion()?.event?.finalizedEventId == passage.finalizedEventId
                }
                if (passageStillActive && context != null && speed != null &&
                    uiState.speedCaptureMode == SpeedCaptureModeState.IDLE && isTrafficSignRecognitionRuntimeEnabled() &&
                    uiState.trafficSignFeedbackMode != TrafficSignFeedbackMode.SILENT &&
                    feedbackGate.shouldEmit(passage.physicalTrackId, speed, context, passage.passageBoundary.timestampUtc)) {
                    when (uiState.trafficSignFeedbackMode) {
                        TrafficSignFeedbackMode.SOUND -> playSpeedCaptureConfirmationTone()
                        TrafficSignFeedbackMode.SPOKEN_SPEED, TrafficSignFeedbackMode.SPOKEN_SPEED_AND_SIGNS -> {
                            lastNumericSignFeedback = Triple(expectedGeneration, speed, passage.passageBoundary.timestampUtc)
                            val restriction = currentSupplementaryText()?.takeIf {
                                uiState.trafficSignFeedbackMode == TrafficSignFeedbackMode.SPOKEN_SPEED_AND_SIGNS &&
                                    it.matchesNumeric(speed, cameraEvidence = true) &&
                                    TrafficSignOCRLanguageContext.speechLocale(it.rawText ?: it.text)?.language ==
                                        Locale.forLanguageTag(speechLanguage.localeTag).language
                            }
                            val base = ConsumerUiStrings.text("$speed kilometres per hour", "$speed Kilometer pro Stunde", "$speed kilomètres par heure", "$speed kilometer per uur")
                            speakText(if (restriction != null) "$base, ${restriction.spokenText(requireNotNull(TrafficSignOCRLanguageContext.speechLocale(restriction.rawText ?: restriction.text)))}" else base)
                            if (restriction != null) markSupplementaryTextSpoken(restriction)
                        }
                        TrafficSignFeedbackMode.SILENT -> Unit
                    }
                }
            }
        }
        postState {
            if (this@ConsumerSessionController.trafficSignGeneration.get() != expectedGeneration ||
                trafficSignStateRevision.get() != expectedRevision ||
                !trafficSignRecognitionEnabled || !this@ConsumerSessionController.isDriving
            ) this else {
                offerCameraReference(presented, passage, presentedOverride)
                val invalidateSecondary = passage?.action?.kind in setOf(TrafficSignActionKind.CITY_ENTRY, TrafficSignActionKind.CITY_EXIT,
                        TrafficSignActionKind.MAXIMUM_SPEED_END, TrafficSignActionKind.ALL_RESTRICTIONS_END,
                        TrafficSignActionKind.ZONE_END, TrafficSignActionKind.PEDESTRIAN_ZONE_END,
                        TrafficSignActionKind.MOTORWAY_EXIT, TrafficSignActionKind.MOTORROAD_EXIT)
                if (invalidateSecondary) {
                    inventorySignRuntime.replaceSecondaryWithCamera()
                    trafficSignDisplayDeliveryGate.invalidate(requireNotNull(passage).passageBoundary.timestampUtc)
                }
                appendRuntimeDiagnosticEvent("traffic_sign_speed_state_applied", mapOf(
                    "eventId" to passage?.finalizedEventId,
                    "deliveryToStateMs" to (System.nanoTime() - submittedAtNanos) / 1_000_000.0,
                    "effectiveSource" to presented.source.name,
                ))
                val cameraLocality = synchronized(trafficSignStateLock) { cameraTownLocality.insideCity }
                copy(
                speedLimitKmh = resolution?.speedKmh,
                lastLookupInsideCity = cameraLocality ?: lastLookupInsideCity,
                lastLookupCitySource = if (cameraLocality != null) CameraTownLocalityLatch.SOURCE else lastLookupCitySource,
                speedLimitDisplayText = if (resolution?.kind == TrafficSignResolvedLimitKind.WALK) "Schritt" else null,
                isUnlimitedSpeedLimitActive = resolution?.kind == TrafficSignResolvedLimitKind.UNLIMITED,
                effectiveSpeedLimitSource = presented.source,
                effectiveSpeedLimitReason = presented.presentationReason,
                cameraSpeedLimitEvidence = presented.cameraEvidence,
                lastTrafficSignPictogram = if (invalidateSecondary) null else lastTrafficSignPictogram,
                inventorySignPictogram = if (invalidateSecondary) null else inventorySignPictogram,
                inventorySignCode = if (invalidateSecondary) null else inventorySignCode,
                inventorySignParameterText = if (invalidateSecondary) null else inventorySignParameterText,
                inventorySignSourceId = if (invalidateSecondary) null else inventorySignSourceId,
                inventorySignPresentationId = if (invalidateSecondary) null else inventorySignPresentationId,
                cameraSecondaryPresentationId = if (invalidateSecondary) null else cameraSecondaryPresentationId,
                trafficSignFinalConfidence = passage?.finalConfidence ?: trafficSignFinalConfidence,
                trafficSignAccumulatedSupport = passage?.finalAccumulatedSupport ?: trafficSignAccumulatedSupport,
            )
            }
        }
    }

    fun setAudioAlertThresholdKmh(value: Int) {
        val clamped = value.coerceIn(0, 80)
        preferences.edit().putInt(KEY_AUDIO_ALERT_THRESHOLD, clamped).apply()
        updateState { copy(audioAlertThresholdKmh = clamped) }
    }

    fun setHideWelcomeScreen(hidden: Boolean) {
        preferences.edit().putBoolean(KEY_HIDE_WELCOME, hidden).apply()
        updateState { copy(hideWelcomeScreen = hidden) }
    }

    fun setMatcherDebugProfile(profile: MatcherDebugProfile) {
        val current = uiState.matcherDebugProfile
        if (current == profile) {
            return
        }
        preferences.edit().putString(KEY_MATCHER_DEBUG_PROFILE, profile.storageValue).apply()
        wayMatchTracker.reset()
        replaceLookupService(
            uiState.activeDBPath.takeIf { it.isNotBlank() },
            preferredCountryCode = uiState.activePenaltyRules.countryCode,
            matcherProfile = profile,
            reason = "matcher_profile_changed",
        )
        updateState { copy(matcherDebugProfile = profile) }
    }

    fun fetchFirstGermanyManifest() {
        val endpoint = manifestEndpoints.firstOrNull { it.countryCode.uppercase(Locale.US) == "DEU" }
            ?: return setError(ConsumerRuntimeText.GERMANY_ENDPOINTS_MISSING.text())
        runSyncTask(status = "syncing", detail = ConsumerRuntimeText.LOADING_MANIFEST.text()) {
            val manifest = bootstrapper.fetchManifest(endpoint.manifestUrl)
            copy(
                syncStatus = "ready_manifest",
                syncProgressDetail = ConsumerRuntimeText.MANIFEST_LOADED.text("${manifest.region} ${manifest.bundleVersion}"),
                maintenanceMessage = ConsumerRuntimeText.MANIFEST_LOADED.text(manifest.region),
                lastError = "",
            )
        }
    }

    fun bootstrapAndSync() {
        if (manifestEndpoints.isEmpty()) {
            setError(ConsumerRuntimeText.ENDPOINTS_MISSING.text())
            return
        }
        if (isSyncingNow()) {
            setError(ConsumerRuntimeText.SYNC_ALREADY_RUNNING.text())
            return
        }
        updateState {
            copy(syncStatus = "syncing", syncProgressDetail = ConsumerRuntimeText.SYNC_STARTING.text(),
                syncProgressCompletedBytes = 0L, syncProgressTotalBytes = 0L,
                maintenanceMessage = "", activeDownloadOptionId = null, lastError = "")
        }
        submitBackgroundTask {
            try {
                val preferredCountry = bootstrapper.activeState()?.countryCode
                    ?: activeMapCountryCode ?: "DEU"
                val sync = bootstrapper.syncFromManifestEndpoints(manifestEndpoints, preferredCountry, ::applyBundleSyncProgress)
                refreshDownloadedBundleInventory()
                replaceLookupService(sync.dbPath, preferredCountryCode = bootstrapper.activeState()?.countryCode,
                    reason = "bootstrap_and_sync")
                postState {
                    copy(syncStatus = "ready_${sync.mode.name.lowercase(Locale.US)}",
                        syncProgressDetail = ConsumerRuntimeText.SYNC_COMPLETE.text(),
                        syncProgressCompletedBytes = 0L, syncProgressTotalBytes = 0L,
                        maintenanceMessage = sync.details, activeDownloadOptionId = null,
                        activeBundleVersion = sync.bundleVersion, activeDBPath = sync.dbPath, lastError = "")
                }
            } catch (error: Exception) {
                setError(error.message ?: ConsumerRuntimeText.NO_ENDPOINT_SYNCED.text())
            }
        }
    }

    fun deleteDownloadedBundlesKeepingSeed() {
        if (isBundleMaintenanceBusy() || !uiState.dataManagerInventoryAvailable) return
        updateState { copy(activeBundleDeletionOptionId = "*", lastError = "") }
        val submitted = submitBundleRemovalTask {
            try {
                clearRemovedActiveBundleSource()
                val removed = bootstrapper.removeDownloadedBundlesKeepingSeed()
                refreshDownloadedBundleInventory()
                bootstrapBundledSeedIfNeeded()
                val active = bootstrapper.activeState()
                replaceLookupService(
                    active?.dbPath,
                    preferredCountryCode = active?.countryCode,
                    reason = "delete_downloaded_bundles",
                )
                postState {
                    copy(
                        activeBundleVersion = active?.bundleVersion ?: "none",
                        activeDBPath = active?.dbPath ?: "",
                        syncStatus = when {
                            active?.bundleVersion == "seed" -> "seed_only"
                            active?.dbPath?.isNotBlank() == true -> "ready_fullDownload"
                            else -> "not_synced"
                        },
                        maintenanceMessage = if (removed > 0) {
                            ConsumerRuntimeText.MAPS_DELETED.text(removed)
                        } else {
                            ConsumerRuntimeText.NO_DOWNLOADED_MAPS.text()
                        },
                        lastError = "",
                    )
                }
            } catch (error: Exception) {
                runCatching { lookupResources.invalidateAll() }.onFailure { error.addSuppressed(it) }
                setError(ConsumerRuntimeText.MAPS_DELETE_FAILED.text(error.message ?: error.javaClass.simpleName))
            } finally {
                postState { copy(activeBundleDeletionOptionId = null) }
            }
        }
        if (!submitted) updateState { copy(activeBundleDeletionOptionId = null) }
    }

    fun cancelQueuedBundleDownload(option: BundleDownloadOption) {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            mainHandler.post { cancelQueuedBundleDownload(option) }
            return
        }
        bundleDownloadQueue.remove(option.id)
        updateState { copy(queuedBundleDownloadIds = bundleDownloadQueue.ids) }
    }

    fun downloadRecommendedData() {
        val option = uiState.bundleDownloadSections.flatMap { it.options }
            .firstOrNull { it.id == uiState.missingCoverageDownloadOptionId } ?: return
        downloadSelectedBundle(option)
    }

    private fun startNextBundleDownload() {
        if (isDisposed.get()) return
        val next = bundleDownloadQueue.next(isSyncingNow() || uiState.activeBundleDeletionOptionId != null) ?: return
        updateState { copy(queuedBundleDownloadIds = bundleDownloadQueue.ids) }
        startBundleDownload(next.option, next.initialDownloader, next.firstLocationSetup)
    }

    fun downloadSelectedBundle(
        option: BundleDownloadOption,
        initialDownloader: BundleBootstrapper? = null,
        firstLocationSetup: Boolean = initialDownloader != null,
    ) {
        if (Looper.myLooper() != Looper.getMainLooper()) {
            mainHandler.post { downloadSelectedBundle(option, initialDownloader, firstLocationSetup) }
            return
        }
        if (isDisposed.get() || uiState.activeBundleDeletionOptionId != null) return
        bundleDownloadQueue.enqueue(BundleDownloadRequest(option, initialDownloader, firstLocationSetup), uiState.activeDownloadOptionId)
        updateState { copy(queuedBundleDownloadIds = bundleDownloadQueue.ids, bundleDownloadErrors = bundleDownloadErrors - option.id) }
        startNextBundleDownload()
    }

    private fun startBundleDownload(option: BundleDownloadOption, initialDownloader: BundleBootstrapper?, firstLocationSetup: Boolean) {
        if (isSyncingNow()) {
            updateState { copy(maintenanceMessage = ConsumerRuntimeText.DOWNLOAD_BUSY.text()) }
            return
        }
        bundleDownloadWorkerRunning = true
        updateState {
            copy(
                syncStatus = "syncing",
                syncProgressDetail = ConsumerRuntimeText.DOWNLOADING_NAME.text(option.displayName),
                syncValidationDeadlineMs = null,
                syncProgressCompletedBytes = 0L,
                syncProgressTotalBytes = 0L,
                maintenanceMessage = ConsumerRuntimeText.DOWNLOAD_STARTED.text(option.displayName),
                activeDownloadOptionId = option.id,
                lastError = "",
            )
        }
        submitBackgroundTask {
            try {
                val sync = (initialDownloader ?: bootstrapper).syncFromManifestUrl(
                    manifestUrl = option.endpoint.manifestUrl,
                    onProgress = ::applyBundleSyncProgress,
                )
                refreshDownloadedBundleInventory()
                val active = bootstrapper.activeState()
                replaceLookupService(
                    sync.dbPath,
                    preferredCountryCode = active?.countryCode ?: option.countryCode,
                    reason = "download_selected_bundle",
                )
                mainHandler.post {
                    onTrafficSignBundleSelected(
                        active?.countryCode ?: option.countryCode,
                        reason = "bundle_download_selection",
                    )
                }
                if (firstLocationSetup) preferences.edit().putBoolean("youspeed.first_location_map_complete", true).apply()
                postState {
                    copy(
                        firstLocationPackStatus = if (firstLocationSetup) ConsumerRuntimeText.MATCHING_MAP_READY.text(option.displayName) else firstLocationPackStatus,
                        syncStatus = "ready_${sync.mode.name.lowercase(Locale.US)}",
                        syncProgressDetail = ConsumerRuntimeText.MAP_LOADED.text(option.displayName),
                        syncProgressCompletedBytes = 0L,
                        syncProgressTotalBytes = 0L,
                        maintenanceMessage = ConsumerRuntimeText.MAP_LOADED.text(option.displayName),
                        activeDownloadOptionId = null,
                        missingCoverageDownloadOptionId = missingCoverageDownloadOptionId.takeUnless { it == option.id },
                        activeBundleVersion = sync.bundleVersion,
                        activeDBPath = sync.dbPath,

                        lastError = "",
                    )
                }
            } catch (error: Exception) {
                postState { copy(bundleDownloadErrors = bundleDownloadErrors + (option.id to (error.message ?: error.javaClass.simpleName))) }
                if (firstLocationSetup) postState {
                    copy(firstLocationPackStatus = ConsumerRuntimeText.MAP_DOWNLOAD_FAILED.text())
                }
                setError(error.message ?: error.javaClass.simpleName)
            } finally {
                mainHandler.post {
                    bundleDownloadWorkerRunning = false
                    startNextBundleDownload()
                }
            }
        }
    }

    fun deleteSelectedBundle(option: BundleDownloadOption, confirmedRegionKey: String = tokenize(option.endpoint.manifestRegion)) {
        if (isBundleMaintenanceBusy() || !uiState.dataManagerInventoryAvailable) return
        // The confirmed package is pinned; never widen from a disappeared shard to its country here.
        if (dataManagerInstalledScope(option)?.regionKey != confirmedRegionKey) {
            updateState { copy(maintenanceMessage = appContext.getString(R.string.data_manager_inventory_changed)) }
            return
        }
        val removedPackageName = if (confirmedRegionKey == tokenize(option.endpoint.countryId)) option.countryName else option.displayName
        updateState { copy(activeBundleDeletionOptionId = option.id, lastError = "") }
        val submitted = submitBundleRemovalTask {
            try {
                clearRemovedActiveBundleSource(confirmedRegionKey)
                val removed = bootstrapper.removeDownloadedBundles(confirmedRegionKey)
                refreshDownloadedBundleInventory()
                val active = bootstrapper.activeState()
                // A non-active deletion must not switch away from a surviving
                // route just because the persisted download selection differs.
                val surviving = uiState.takeIf { it.activeDBPath.isNotBlank() && File(it.activeDBPath).exists() }
                val nextPath = surviving?.activeDBPath ?: active?.dbPath
                val nextVersion = surviving?.activeBundleVersion ?: active?.bundleVersion ?: "none"
                val nextCountry = nextPath?.let { path -> lookupCountryForDatabase(path,
                    selectedLookupCountrySource, active?.let { LookupCountrySource(it.dbPath, it.countryCode) },
                    inferCountryCodeFromDBPath(path)) }
                replaceLookupService(
                    nextPath,
                    preferredCountryCode = nextCountry,
                    reason = "delete_selected_bundle",
                )
                mainHandler.post {
                    nextCountry?.let { countryCode ->
                        onTrafficSignBundleSelected(countryCode, reason = "bundle_active_state_selection")
                    }
                }
                postState {
                    copy(
                        activeBundleVersion = nextVersion,
                        activeDBPath = nextPath ?: "",
                        maintenanceMessage = if (removed > 0) ConsumerRuntimeText.MAP_DELETED.text(removedPackageName) else ConsumerRuntimeText.MAP_NOT_DELETED.text(removedPackageName),
                        lastError = "",
                    )
                }
            } catch (error: Exception) {
                runCatching { lookupResources.invalidateAll() }.onFailure { error.addSuppressed(it) }
                setError(ConsumerRuntimeText.MAP_DELETE_FAILED.text(error.message ?: error.javaClass.simpleName))
            } finally {
                postState { copy(activeBundleDeletionOptionId = null) }
            }
        }
        if (!submitted) updateState { copy(activeBundleDeletionOptionId = null) }
    }

    private fun clearRemovedActiveBundleSource(region: String? = null) {
        val removedPath = uiState.activeDBPath
        if (!bootstrapper.removalIncludesDatabase(removedPath, region)) return
        // Settings already pauses lookup work. Remove stale source metadata now,
        // including when later seed bootstrap fails after the old file is deleted.
        resetLookupHistoryOnResume = true
        selectedLookupCountrySource = null
        synchronized(trafficSignStateLock) {
            latestTrafficSignBase = TrafficSignBaseLimit(null, EffectiveSpeedLimitSource.NONE, "bundle_removed")
            latestTrafficSignMapFix = null
            updateBundledSpeedReference("bundle_removed", null)
            speedReference.context(null, null, emptySet(), "unknown", false)
        }
        invalidateTrafficSignGeneration(clearAssertion = true, reason = "bundle_removed",
            permitWrites = isDriving && uiState.trafficSignRecognitionEnabled)
        postState {
            if (activeDBPath != removedPath) this else copy(
                activeDBPath = "", activeBundleVersion = "none", limitWayId = null,
                limitStreetName = null, limitStreetBaseName = null, limitStreetRef = null,
                limitCityName = null, limitCityPlaceName = null, limitCityDistrictName = null,
                lastLookupInsideCity = null, lastLookupHighway = null, lastLookupCitySource = "n/a",
                coarseCityName = null, coarseCityPlaceName = null, coarseCityDistrictName = null,
                coarseCitySource = "n/a",
            )
        }
    }

    fun setSettingsVisible(visible: Boolean) {
        lookupPauseChanged(lookupToken.setSettingsVisible(visible))
    }

    private fun lookupPauseChanged(changed: Boolean) {
        if (!changed) return
        clearUpcomingSpeedLimit()
        lookupWorker.clearPending()
        val paused = lookupToken.isPaused()
        invalidateTrafficSignGeneration(clearAssertion = false,
            reason = if (paused) "settings_lookup_paused" else "settings_lookup_resumed",
            permitWrites = !paused && isDriving && uiState.trafficSignRecognitionEnabled,
            preserveDisplay = true)
        if (paused) updateState { copy(isTrafficSignEndOverlayVisible = false) }
        else resetLookupHistoryOnResume = true
    }

    private fun submitBundleRemovalTask(task: () -> Unit): Boolean {
        // Count requests before enqueueing: dismissing Settings cannot resume map
        // reads while a removal is still waiting behind another maintenance task.
        lookupPauseChanged(lookupToken.beginBundleRemoval())
        fun completed() {
            // Replacement state posts precede this callback on the same main queue.
            mainHandler.post { lookupPauseChanged(lookupToken.endBundleRemoval()) }
        }
        if (isDisposed.get() || executor.isShutdown || executor.isTerminated) {
            completed()
            return false
        }
        try {
            executor.execute {
                try { if (!isDisposed.get()) task() }
                finally { completed() }
            }
        } catch (_: RejectedExecutionException) {
            completed()
            return false
        }
        return true
    }

    private fun persistSpeedCaptureSelection(selection: SpeedCaptureSelection) {
        val selectedValue = selection.value
        submitBackgroundTask {
            try {
                postState { copy(speedCaptureMode = SpeedCaptureModeState.SAVING) }
                val savedObservation = localObservationStore.recordSpeedLimitChange(
                    oldSpeedKmh = uiState.speedLimitKmh,
                    newMaxspeedValue = selectedValue,
                    captureContext = currentObservationCaptureContext(
                        wayId = uiState.limitWayId,
                        streetName = uiState.limitStreetName,
                        cityName = uiState.limitCityName,
                        confidence = currentObservationConfidence(),
                    ),
                    initialState = LocalObservationState.LOCAL_ONLY,
                )
                val updated = localObservationStore.fetchObservations(limit = 500)
                val numericSpeed = savedObservation.newSpeedKmh
                val wayId = savedObservation.wayId
                localSpeedOverridesByWayId = resolveLocalSpeedOverrides(updated)
                localSpeedOverrideValuesByWayId = resolveLocalSpeedOverrideValues(updated)
                activateLocalSpeedCorrectionIfPossible(selection, savedObservation)
                synchronized(trafficSignStateLock) {
                    if (wayId != null && wayId == latestTrafficSignContext?.wayId) {
                        resolvedLimitForCanonicalValue(selection.value)?.referenceValue()?.let { speedReference.voice(savedObservation.id, it) }
                        latestTrafficSignBase = TrafficSignBaseLimit(
                            resolvedLimitForCanonicalValue(selection.value), EffectiveSpeedLimitSource.LOCAL_CORRECTION,
                            "user_correction", isUserCorrection = true,
                        )
                        trafficSignResolver.clear()
                        immediateTrafficSignOverride = null
                        trafficSignStateRevision.incrementAndGet()
                    }
                }
                val displayText = speedLimitDisplayTextForValue(selection.value)
                resetSpeedCaptureTransientState()
                postState {
                    copy(
                        localObservations = updated,
                        localObservationStatus = ConsumerRuntimeText.OBSERVATION_SAVED.text(wayId ?: "–", uiState.speedLimitKmh ?: "–", if (selection.value == "walk") ConsumerRuntimeText.PEDESTRIAN_ZONE.text() else selection.displayLabel),
                        speedCaptureMode = SpeedCaptureModeState.IDLE,
                        speedCaptureTranscript = "",
                        maintenanceMessage = "",
                        lastError = "",
                        effectiveSpeedLimitSource = if (wayId != null && wayId == limitWayId) EffectiveSpeedLimitSource.LOCAL_CORRECTION else effectiveSpeedLimitSource,
                        speedLimitKmh = when {
                            wayId != null && wayId == limitWayId && numericSpeed != null -> numericSpeed
                            wayId != null && wayId == limitWayId && displayText != null -> null
                            else -> speedLimitKmh
                        },
                        speedLimitDisplayText = if (wayId != null && wayId == limitWayId) displayText else speedLimitDisplayText,
                        isUnlimitedSpeedLimitActive = if (wayId != null && wayId == limitWayId && (numericSpeed != null || displayText != null)) false else isUnlimitedSpeedLimitActive,
                    )
                }
                playSpeedCaptureConfirmationTone()
            } catch (error: Exception) {
                showSpeedCaptureFailure(reason = ConsumerRuntimeText.OBSERVATION_SAVE_FAILED.text(error.message ?: error.javaClass.simpleName))
            }
        }
    }

    fun deleteLocalObservation(observationId: String) {
        submitBackgroundTask {
            try {
                localObservationStore.deleteObservation(observationId)
                val updated = localObservationStore.fetchObservations(limit = 500)
                localSpeedOverridesByWayId = resolveLocalSpeedOverrides(updated)
                localSpeedOverrideValuesByWayId = resolveLocalSpeedOverrideValues(updated)
                activeLocalSpeedCorrection = null
                postState {
                    copy(
                        localObservations = updated,
                        localObservationStatus = ConsumerRuntimeText.OBSERVATION_DELETED.text(),
                        lastError = "",
                    )
                }
            } catch (error: Exception) {
                setError(ConsumerRuntimeText.DELETE_FAILED.text(error.message ?: error.javaClass.simpleName))
            }
        }
    }

    fun deleteAllLocalObservations() {
        submitBackgroundTask {
            try {
                val removed = localObservationStore.deleteAllObservations()
                localSpeedOverridesByWayId = emptyMap()
                localSpeedOverrideValuesByWayId = emptyMap()
                activeLocalSpeedCorrection = null
                postState {
                    copy(
                        localObservations = emptyList(),
                        localObservationStatus = if (removed > 0) ConsumerRuntimeText.OBSERVATIONS_DELETED.text(removed) else ConsumerRuntimeText.NO_OBSERVATIONS.text(),
                        lastError = "",
                    )
                }
            } catch (error: Exception) {
                setError(ConsumerRuntimeText.DELETE_ALL_FAILED.text(error.message ?: error.javaClass.simpleName))
            }
        }
    }

    fun exportAllLocalObservations() {
        submitBackgroundTask {
            try {
                val result = localObservationStore.exportAllLocalObservationsAsOsc()
                val updated = localObservationStore.fetchObservations(limit = 500)
                localSpeedOverridesByWayId = resolveLocalSpeedOverrides(updated)
                localSpeedOverrideValuesByWayId = resolveLocalSpeedOverrideValues(updated)
                postState {
                    copy(
                        localObservationStatus = ConsumerRuntimeText.EXPORT_CREATED_COUNT.text(result.includedCount),
                        localObservations = updated,
                        lastExportDirectoryPath = result.packageDirectory.absolutePath,
                        lastError = "",
                    )
                }
            } catch (error: Exception) {
                setError(ConsumerRuntimeText.EXPORT_FAILED.text(error.message ?: error.javaClass.simpleName))
            }
        }
    }

    fun approveLocalObservation(observationId: String) {
        submitBackgroundTask {
            try {
                localObservationStore.reviewAndApproveProposal(observationId)
                val updated = localObservationStore.fetchObservations(limit = 500)
                localSpeedOverridesByWayId = resolveLocalSpeedOverrides(updated)
                localSpeedOverrideValuesByWayId = resolveLocalSpeedOverrideValues(updated)
                postState {
                    copy(
                        localObservations = updated,
                        localObservationStatus = ConsumerRuntimeText.OBSERVATION_APPROVED.text(),
                        lastError = "",
                    )
                }
            } catch (error: Exception) {
                setError(ConsumerRuntimeText.APPROVAL_FAILED.text(error.message ?: error.javaClass.simpleName))
            }
        }
    }

    fun discardLocalObservation(observationId: String) {
        submitBackgroundTask {
            try {
                localObservationStore.discardObservation(observationId)
                val updated = localObservationStore.fetchObservations(limit = 500)
                localSpeedOverridesByWayId = resolveLocalSpeedOverrides(updated)
                localSpeedOverrideValuesByWayId = resolveLocalSpeedOverrideValues(updated)
                postState {
                    copy(
                        localObservations = updated,
                        localObservationStatus = ConsumerRuntimeText.OBSERVATION_DISCARDED.text(),
                        lastError = "",
                    )
                }
            } catch (error: Exception) {
                setError(ConsumerRuntimeText.DISCARD_FAILED.text(error.message ?: error.javaClass.simpleName))
            }
        }
    }

    fun exportLocalObservation(observationId: String) {
        submitBackgroundTask {
            try {
                val result = localObservationStore.exportProposalAsOscPackage(observationId)
                val updated = localObservationStore.fetchObservations(limit = 500)
                localSpeedOverridesByWayId = resolveLocalSpeedOverrides(updated)
                localSpeedOverrideValuesByWayId = resolveLocalSpeedOverrideValues(updated)
                postState {
                    copy(
                        localObservations = updated,
                        localObservationStatus = ConsumerRuntimeText.EXPORT_CREATED.text(result.packageDirectory.name),
                        lastExportDirectoryPath = result.packageDirectory.absolutePath,
                        lastError = "",
                    )
                }
            } catch (error: Exception) {
                setError(ConsumerRuntimeText.SINGLE_EXPORT_FAILED.text(error.message ?: error.javaClass.simpleName))
            }
        }
    }

    fun shareGpsLog() {
        val path = uiState.gpsLogPath.takeIf { it.isNotBlank() } ?: return setError(ConsumerRuntimeText.GPS_LOG_MISSING.text())
        host?.shareFile(path, "text/csv")
    }

    fun shareMatchLog() {
        val path = uiState.matchLogPath.takeIf { it.isNotBlank() } ?: return setError(ConsumerRuntimeText.MATCH_LOG_MISSING.text())
        host?.shareFile(path, "application/x-ndjson")
    }

    fun shareRuntimeDiagnosticsLog() {
        val path = uiState.runtimeDiagnosticsLogPath.takeIf { it.isNotBlank() }
            ?: return setError(ConsumerRuntimeText.DIAGNOSTIC_LOG_MISSING.text())
        host?.shareFile(path, "application/x-ndjson")
    }

    fun shareInventorySignLog() {
        val file = File(uiState.inventorySignLogPath)
        if (!file.isFile) return setError(SignCollectionText.text("No map-sign encounters logged yet", "Noch keine Kartenzeichen-Begegnungen protokolliert"))
        host?.shareFile(file.absolutePath, "application/x-ndjson")
    }

    fun shareDashcamRecording(path: String) {
        host?.shareFile(path, "video/mp4")
    }

    fun setDebugLoggingEnabled(enabled: Boolean) {
        debugLogPersistence.setEnabled(enabled)
        preferences.edit().putBoolean(DebugLogPersistence.PREFERENCE_KEY, enabled).apply()
        updateState { copy(debugLoggingEnabled = enabled) }
        if (enabled) submitBackgroundTask { runCatching { ensureDrivingLogsExist() } }
    }

    fun clearDrivingLogs() {
        submitBackgroundTask {
            try {
                debugLogPersistence.withLock {
                    if (debugLogPersistence.ticket() != null) {
                        resetDrivingLogFiles(gpsLogFile = gpsLogFile(), matchLogFile = matchLogFile())
                    } else {
                        java.nio.file.Files.deleteIfExists(gpsLogFile().toPath())
                        java.nio.file.Files.deleteIfExists(matchLogFile().toPath())
                    }
                }
                postState {
                    copy(
                        gpsLogPath = gpsLogFile().absolutePath,
                        matchLogPath = matchLogFile().absolutePath,
                        maintenanceMessage = ConsumerRuntimeText.DRIVING_LOG_CLEARED.text(),
                        lastError = "",
                    )
                }
            } catch (error: Exception) {
                setError(ConsumerRuntimeText.CLEAR_DRIVING_LOG_FAILED.text(error.message ?: error.javaClass.simpleName))
            }
        }
    }

    fun clearRuntimeDiagnosticsLog() {
        submitBackgroundTask {
            try {
                debugLogPersistence.withLock {
                    if (debugLogPersistence.ticket() != null) {
                        ensureRuntimeDiagnosticsLogExists()
                        runtimeDiagnosticsLogFile().writeText("")
                    } else {
                        java.nio.file.Files.deleteIfExists(runtimeDiagnosticsLogFile().toPath())
                    }
                }
                appendRuntimeDiagnosticEvent(
                    event = "runtime_diagnostics_cleared",
                    details = mapOf("pid" to Process.myPid()),
                )
                postState {
                    copy(
                        runtimeDiagnosticsLogPath = runtimeDiagnosticsLogFile().absolutePath,
                        maintenanceMessage = ConsumerRuntimeText.DIAGNOSTIC_LOG_CLEARED.text(),
                        lastError = "",
                    )
                }
            } catch (error: Exception) {
                setError(ConsumerRuntimeText.CLEAR_DIAGNOSTIC_LOG_FAILED.text(error.message ?: error.javaClass.simpleName))
            }
        }
    }

    fun openCurrentOsmUrl() {
        val url = currentOsmUrl() ?: return setError(ConsumerRuntimeText.OSM_LOCATION_MISSING.text())
        host?.openExternalUrl(url)
    }

    fun debugRows(): List<Pair<String, String>> {
        val state = uiState
        fun text(value: String?): String = value?.trim().takeUnless { it.isNullOrEmpty() } ?: "n/a"
        return listOf(
            ConsumerRuntimeText.COORDINATES.text() to coordinateText(),
            ConsumerRuntimeText.SPEED.text() to String.format(Locale.US, "%.1f km/h", state.currentSpeedKmh),
            ConsumerRuntimeText.SPEED_LIMIT.text() to (state.speedLimitDisplayText?.let {
                if (it == "Schritt") ConsumerRuntimeText.PEDESTRIAN_ZONE.text() else it
            } ?: state.speedLimitKmh?.toString()?.plus(" km/h") ?: if (state.isUnlimitedSpeedLimitActive) ConsumerRuntimeText.UNLIMITED.text() else "n/a"),
            ConsumerRuntimeText.OVERSPEED.text() to "${ConsumerMainScreenLogic.currentOverspeedKmh(state)} km/h",
            ConsumerRuntimeText.DRIVE_STATUS.text() to when (state.driveStatus) {
                "running" -> ConsumerRuntimeText.DRIVING_RUNNING.text()
                "stopped" -> ConsumerRuntimeText.DRIVING_STOPPED.text()
                "requesting_location" -> ConsumerRuntimeText.LOCATION_REQUIRED_FOR_MAP.text()
                "location_denied" -> ConsumerRuntimeText.LOCATION_DENIED.text()
                else -> state.driveStatus
            },
            ConsumerRuntimeText.GPS_FIXES.text() to state.gpsFixCount.toString(),
            ConsumerRuntimeText.ACTIVE_BUNDLE.text() to state.activeBundleVersion,
            ConsumerRuntimeText.ACTIVE_DATABASE.text() to if (state.activeDBPath.isBlank()) "n/a" else File(state.activeDBPath).name,
            ConsumerRuntimeText.DATABASE_PATH.text() to if (state.activeDBPath.isBlank()) "n/a" else state.activeDBPath,
            ConsumerRuntimeText.WAY_ID.text() to text(state.limitWayId),
            ConsumerRuntimeText.STREET.text() to text(state.limitStreetName),
            ConsumerRuntimeText.CITY.text() to text(state.limitCityName),
            ConsumerRuntimeText.LOCALITY.text() to text(state.limitCityPlaceName),
            ConsumerRuntimeText.DISTRICT.text() to text(state.limitCityDistrictName),
            ConsumerRuntimeText.GPS_SIGNAL.text() to "${state.gpsSignalBars}/4",
            ConsumerRuntimeText.GPS_ACCURACY.text() to (state.gpsHorizontalAccuracyM?.run { String.format(Locale.US, "%.1f m", this) } ?: "n/a"),
            ConsumerRuntimeText.MATCHER.text() to state.matcherDebugProfile.debugLabel,
            ConsumerRuntimeText.TUNNEL_MODE.text() to when (state.tunnelModeState) {
                TunnelModeState.INACTIVE -> ConsumerRuntimeText.INACTIVE.text()
                TunnelModeState.ACTIVE -> ConsumerRuntimeText.ACTIVE.text()
            },
            ConsumerRuntimeText.BUILT_UP_AREA.text() to when (state.lastLookupInsideCity) {
                true -> ConsumerRuntimeText.YES.text()
                false -> ConsumerRuntimeText.NO.text()
                null -> "n/a"
            },
            ConsumerRuntimeText.QUERY_TIME.text() to String.format(Locale.US, "%.2f ms", state.lastLookupQueryMs),
            ConsumerRuntimeText.CANDIDATES.text() to state.lastLookupCandidateCount.toString(),
            ConsumerRuntimeText.WITH_LIMIT.text() to state.lastLookupSpeedCandidateCount.toString(),
            ConsumerRuntimeText.NEAREST_ROAD.text() to (state.lastLookupNearestCandidateM?.let { String.format(Locale.US, "%.1f m", it) } ?: "n/a"),
            ConsumerRuntimeText.NEAREST_LIMIT.text() to (state.lastLookupNearestSpeedCandidateM?.let { String.format(Locale.US, "%.1f m", it) } ?: "n/a"),
            ConsumerRuntimeText.CITY_SOURCE.text() to state.lastLookupCitySource,
            ConsumerRuntimeText.GPS_LOG.text() to if (state.gpsLogPath.isBlank()) "n/a" else state.gpsLogPath,
            ConsumerRuntimeText.MATCH_LOG.text() to if (state.matchLogPath.isBlank()) "n/a" else state.matchLogPath,
            ConsumerRuntimeText.DIAGNOSTIC_LOG.text() to if (state.runtimeDiagnosticsLogPath.isBlank()) "n/a" else state.runtimeDiagnosticsLogPath,
            ConsumerRuntimeText.LOOKUP.text() to formattedSyncStatus(),
            ConsumerRuntimeText.MANIFEST_SOURCES.text() to state.configuredManifestEndpointCount.toString(),
            ConsumerRuntimeText.MANIFEST_COUNTRIES.text() to state.configuredManifestCountryCodes,
        )
    }

    fun currentOsmUrl(): String? {
        val wayId = uiState.limitWayId ?: return null
        val latitude = uiState.currentLatitude ?: return null
        val longitude = uiState.currentLongitude ?: return null
        val latText = String.format(Locale.US, "%.6f", latitude)
        val lonText = String.format(Locale.US, "%.6f", longitude)
        return "https://www.openstreetmap.org/way/$wayId#map=18/$latText/$lonText"
    }

    fun formattedSyncStatus(): String = when (uiState.syncStatus) {
        "not_synced" -> ConsumerRuntimeText.SYNC_NOT_STARTED.text()
        "syncing" -> ConsumerRuntimeText.SYNC_RUNNING.text()
        "bootstrapping" -> ConsumerRuntimeText.PREPARING.text()
        "sync_failed" -> ConsumerRuntimeText.SYNC_FAILED.text()
        "seed_only" -> ConsumerRuntimeText.STARTER_ACTIVE.text()
        "ready_upToDate", "ready_up_to_date" -> ConsumerRuntimeText.SYNC_CURRENT.text()
        "ready_fullDownload", "ready_full_download", "ready_deltaPatch" -> ConsumerRuntimeText.SYNC_COMPLETE.text()
        "ready_bootstrap" -> ConsumerRuntimeText.STARTER_ACTIVE.text()
        "ready_manifest" -> ConsumerRuntimeText.MANIFEST_READY.text()
        else -> uiState.syncStatus.replace("_", " ")
    }

    fun isSyncingNow(): Boolean {
        return bundleDownloadWorkerRunning || uiState.syncStatus == "syncing" || uiState.syncStatus == "bootstrapping"
    }

    fun isBundleMaintenanceBusy(): Boolean = isSyncingNow() || hasActiveBundleDownload() ||
        uiState.activeBundleDeletionOptionId != null || uiState.queuedBundleDownloadIds.isNotEmpty()

    fun selectDataManagerRegion(id: String) {
        val option = uiState.bundleDownloadSections.flatMap { it.options }.firstOrNull { it.id == id } ?: return
        preferences.edit().putString("youspeed.data_manager.selected_region", id).apply()
        updateState { copy(dataManagerSelectedRegionId = id) }
        requestDataManagerMetadata(option)
    }

    fun installedDataManagerRegion(option: BundleDownloadOption): DataManagerInstalledRegion? =
        dataManagerInstalledScope(option)?.let { uiState.dataManagerInstalledRegions[it.regionKey] }

    fun dataManagerInstalledScope(option: BundleDownloadOption): DataManagerPackageScope? =
        DataManagerScopeResolver.resolve(option.endpoint.manifestRegion, option.endpoint.countryId,
            uiState.downloadedBundleCountByRegion.filterValues { it > 0 }.keys)

    fun refreshDataManagerInventory() {
        if (!isBundleMaintenanceBusy()) submitBackgroundTask { refreshDownloadedBundleInventory() }
    }

    private fun applyDataManagerMetadataIndex(entries: Map<String, DataManagerMetadataIndexEntry>, fresh: Boolean) {
        val urls = uiState.bundleDownloadSections.flatMap { it.options }.associate { it.id to it.endpoint.manifestUrl }
        val updates = DataManagerMetadataIndex.matching(entries, urls).mapNotNull { (id, entry) ->
            val previous = uiState.dataManagerMetadataByRegion[id] ?: DataManagerMetadataState()
            // The legacy index is a preview until the selected manifest is checked.
            if (previous.status in setOf(DataManagerMetadataStatus.READY, DataManagerMetadataStatus.UNAVAILABLE) ||
                (!fresh && previous.metadata != null)) return@mapNotNull null
            val oldDate = previous.metadata?.createdAtUTC?.let { runCatching { java.time.Instant.parse(it) }.getOrNull() }
            val newDate = entry.metadata.createdAtUTC?.let { java.time.Instant.parse(it) }
            if (oldDate != null && newDate != null && oldDate > newDate) return@mapNotNull null
            id to previous.copy(metadata = entry.metadata)
        }.toMap()
        updateState { copy(dataManagerMetadataByRegion = dataManagerMetadataByRegion + updates) }
    }

    fun prepareDataManagerMetadata() {
        prepareBundleTargets()
        if (isDisposed.get() || dataManagerMetadataExecutor.isShutdown) return
        val config = targetsConfig ?: return
        val owner = config.githubOwner ?: return
        val repo = config.githubRepo ?: return
        val url = DataManagerMetadataIndex.releaseUrl(owner, repo)
        val cache = DataManagerMetadataIndexCache(appContext.cacheDir, url)
        if (!dataManagerMetadataIndexCacheLoaded) {
            dataManagerMetadataIndexCacheLoaded = true
            cache.load()?.let { applyDataManagerMetadataIndex(it, fresh = false) }
        }
        if (dataManagerMetadataIndexInFlight || dataManagerMetadataIndexCheckedAt?.let { clock.millis() - it in 0 until 900_000L } == true) return
        dataManagerMetadataIndexInFlight = true
        try {
            dataManagerMetadataExecutor.execute {
                val result = runCatching {
                    val bytes = dataManagerManifestReader.readIndexBytes(url)
                    val entries = DataManagerMetadataIndex.decode(bytes)
                    runCatching { cache.save(bytes) }
                    entries
                }
                mainHandler.post {
                    dataManagerMetadataIndexInFlight = false
                    if (!isDisposed.get() && result.isSuccess) {
                        applyDataManagerMetadataIndex(result.getOrThrow(), fresh = true)
                        dataManagerMetadataIndexCheckedAt = clock.millis()
                    }
                }
            }
        } catch (_: RejectedExecutionException) {
            dataManagerMetadataIndexInFlight = false
        }
    }

    fun prepareBundleTargets() {
        if (isDisposed.get() || dataManagerMetadataExecutor.isShutdown || uiState.appScreenshotState != null ||
            bundleTargetsInFlight || bundleTargetsCheckedAt?.let { clock.millis() - it in 0 until 300_000L } == true) return
        bundleTargetsInFlight = true
        try {
            dataManagerMetadataExecutor.execute {
                val config = runCatching {
                    bundleTargetsSource.accept(dataManagerManifestReader.readIndexBytes(BundleTargetsSource.WEB_URL))
                }.getOrNull()
                mainHandler.post {
                    bundleTargetsInFlight = false
                    bundleTargetsCheckedAt = clock.millis()
                    if (config != null && !isDisposed.get()) {
                        targetsConfig = config
                        val sections = buildBundleDownloadSections()
                        val ids = sections.flatMap { it.options }.map { it.id }.toSet()
                        updateState {
                            copy(bundleDownloadSections = sections,
                                configuredManifestEndpointCount = manifestEndpoints.size,
                                configuredManifestCountryCodes = manifestCountryCodes(),
                                dataManagerSelectedRegionId = dataManagerSelectedRegionId?.takeIf(ids::contains),
                                onboardingSelectedMapId = onboardingSelectedMapId?.takeIf(ids::contains),
                                onboardingSuggestedMapId = onboardingSuggestedMapId?.takeIf(ids::contains))
                        }
                    }
                }
            }
        } catch (_: RejectedExecutionException) {
            bundleTargetsInFlight = false
        }
    }

    /** One in-flight metadata request and one latest selection, never a queue of every map tap. */
    fun requestDataManagerMetadata(option: BundleDownloadOption, force: Boolean = false) {
        if (isDisposed.get() || dataManagerMetadataExecutor.isShutdown) return
        if (uiState.bundleDownloadSections.flatMap { it.options }.none { it.id == option.id }) return
        val previous = uiState.dataManagerMetadataByRegion[option.id]
        val age = previous?.checkedAtMillis?.takeIf { it != 0L }?.let { clock.millis() - it }
        val lifetime = if (force) 10_000L else if (previous?.status == DataManagerMetadataStatus.ERROR) 60_000L else 900_000L
        if (previous?.status == DataManagerMetadataStatus.LOADING || (age != null && age in 0 until lifetime)) return
        if (dataManagerMetadataInFlight != null) {
            pendingDataManagerMetadata = option
            return
        }
        dataManagerMetadataInFlight = option.id
        updateState { copy(dataManagerMetadataByRegion = dataManagerMetadataByRegion +
            (option.id to DataManagerMetadataState(DataManagerMetadataStatus.LOADING, previous?.metadata))) }
        try {
            dataManagerMetadataExecutor.execute {
                val result = runCatching { dataManagerManifestReader.read(option.endpoint) }
                mainHandler.post {
                    if (!isDisposed.get()) {
                        val next = DataManagerMetadataState(
                            status = when {
                                result.isSuccess -> DataManagerMetadataStatus.READY
                                result.exceptionOrNull() is DataManagerPackageUnavailable -> DataManagerMetadataStatus.UNAVAILABLE
                                else -> DataManagerMetadataStatus.ERROR
                            },
                            metadata = result.getOrNull() ?: uiState.dataManagerMetadataByRegion[option.id]?.metadata.takeUnless {
                                result.exceptionOrNull() is DataManagerPackageUnavailable
                            },
                            checkedAtMillis = clock.millis(),
                        )
                        updateState { copy(dataManagerMetadataByRegion = dataManagerMetadataByRegion + (option.id to next)) }
                        dataManagerMetadataInFlight = null
                        val pending = pendingDataManagerMetadata
                        pendingDataManagerMetadata = null
                        if (pending != null && pending.id == uiState.dataManagerSelectedRegionId) requestDataManagerMetadata(pending)
                    }
                }
            }
        } catch (_: RejectedExecutionException) {
            dataManagerMetadataInFlight = null
            updateState { copy(dataManagerMetadataByRegion = dataManagerMetadataByRegion +
                (option.id to DataManagerMetadataState(DataManagerMetadataStatus.ERROR, previous?.metadata, clock.millis()))) }
        }
    }

    fun hasActiveBundleDownload(): Boolean {
        return !uiState.activeDownloadOptionId.isNullOrBlank()
    }

    fun isActiveBundleDownload(option: BundleDownloadOption): Boolean {
        return hasActiveBundleDownload() && uiState.activeDownloadOptionId == option.id
    }

    fun activeBundleDownloadProgress(option: BundleDownloadOption): Double? {
        if (!isActiveBundleDownload(option)) {
            return null
        }
        val total = uiState.syncProgressTotalBytes.coerceAtLeast(0L)
        if (total <= 0L) {
            return null
        }
        val completed = uiState.syncProgressCompletedBytes.coerceAtLeast(0L).coerceAtMost(total)
        return completed.toDouble() / total.toDouble()
    }

    fun isBundleDownloaded(option: BundleDownloadOption): Boolean {
        return dataManagerInstalledScope(option) != null
    }

    fun downloadedBundleStatusText(option: BundleDownloadOption): String {
        val key = dataManagerInstalledScope(option)?.regionKey ?: return ""
        val count = uiState.downloadedBundleCountByRegion[key] ?: 0
        if (count <= 0) {
            return ""
        }
        val latest = uiState.downloadedBundleLatestVersionByRegion[key]
        return if (latest != null) ConsumerRuntimeText.DOWNLOADED_VERSION.text(latest) else ConsumerRuntimeText.DOWNLOADED.text()
    }

    private fun coordinateText(): String {
        val lat = uiState.currentLatitude?.run { String.format(Locale.US, "%.6f", this) } ?: "n/a"
        val lon = uiState.currentLongitude?.run { String.format(Locale.US, "%.6f", this) } ?: "n/a"
        return "$lat, $lon"
    }

    private fun applyBundleSyncProgress(progress: BundleSyncProgress) {
        postState {
            copy(
                syncProgressDetail = when (progress.stage) {
                    BundleSyncStage.PREPARING -> ConsumerRuntimeText.DOWNLOAD_PREPARING.text()
                    BundleSyncStage.DOWNLOADING -> ConsumerRuntimeText.DOWNLOAD_RUNNING.text()
                    BundleSyncStage.ASSEMBLING -> ConsumerRuntimeText.DOWNLOAD_ASSEMBLING.text()
                    BundleSyncStage.APPLYING_DELTA -> ConsumerRuntimeText.DOWNLOAD_ASSEMBLING.text()
                    BundleSyncStage.VALIDATING -> appContext.getString(R.string.bundle_validating)
                    BundleSyncStage.COMPLETED -> ConsumerRuntimeText.SYNC_COMPLETE.text()
                },
                syncProgressCompletedBytes = progress.completedBytes.coerceAtLeast(0L),
                syncProgressTotalBytes = progress.totalBytes.coerceAtLeast(0L),
                syncValidationDeadlineMs = progress.estimatedValidationSeconds?.let {
                    SystemClock.elapsedRealtime() + it * 1_000
                },
            )
        }
    }

    private fun runSyncTask(
        status: String,
        detail: String,
        work: ConsumerUiState.() -> ConsumerUiState,
    ) {
        updateState {
            copy(
                syncStatus = status,
                syncProgressDetail = detail,
                syncValidationDeadlineMs = null,
                syncProgressCompletedBytes = 0L,
                syncProgressTotalBytes = 0L,
                maintenanceMessage = "",
                activeDownloadOptionId = null,
                lastError = "",
            )
        }
        submitBackgroundTask {
            try {
                val updated = work(uiState)
                postState { updated }
            } catch (error: Exception) {
                setError(error.message ?: error.javaClass.simpleName)
            }
        }
    }

    private fun setError(message: String) {
        postState {
            copy(
                syncStatus = if (syncStatus == "syncing" || syncStatus == "bootstrapping") "sync_failed" else syncStatus,
                syncProgressDetail = "",
                syncValidationDeadlineMs = null,
                syncProgressCompletedBytes = 0L,
                syncProgressTotalBytes = 0L,
                activeDownloadOptionId = null,
                lastError = message,
            )
        }
    }

    private fun refreshDownloadedBundleInventory() {
        val bundles = runCatching { bootstrapper.listDownloadedBundles() }.getOrElse {
            postState { copy(dataManagerInventoryAvailable = false) }
            return
        }
        val countByRegion = linkedMapOf<String, Int>()
        val latestByRegion = linkedMapOf<String, String>()
        bundles.forEach { bundle ->
            val key = tokenize(bundle.region)
            countByRegion[key] = (countByRegion[key] ?: 0) + 1
            val currentLatest = latestByRegion[key]
            if (currentLatest == null || bundle.bundleVersion > currentLatest) {
                latestByRegion[key] = bundle.bundleVersion
            }
        }
        val installed = bundles.groupBy { tokenize(it.region) }.mapValues { (_, versions) ->
            val newest = versions.maxByOrNull { it.bundleVersion }!!
            DataManagerInstalledRegion(
                versionCount = versions.size,
                totalDatabaseBytes = versions.sumOf { it.dbBytes?.coerceAtLeast(0L) ?: 0L },
                newestPackage = DataManagerPackageMetadata(newest.bundleVersion,
                    newest.createdAtUTC?.takeIf { runCatching { Instant.parse(it) }.isSuccess }, newest.dbBytes),
            )
        }
        postState {
            copy(
                downloadedBundleCountByRegion = countByRegion,
                downloadedBundleLatestVersionByRegion = latestByRegion,
                dataManagerInstalledRegions = installed,
                dataManagerInventoryAvailable = true,
            )
        }
    }

    private fun buildBundleDownloadSections(): List<BundleDownloadCountrySection> {
        val config = targetsConfig ?: return emptyList()
        val locale = Locale.getDefault()
        val endpoints = config.manifestEndpoints()
        return config.countries.map { country ->
            val countryName = locale.getDisplayCountryForCode(country.iso2 ?: country.countryCode.take(2)).ifBlank {
                country.countryId.replace('-', ' ').replaceFirstChar { if (it.isLowerCase()) it.titlecase(locale) else it.toString() }
            }
            val options = endpoints
                .filter { it.countryId.lowercase(Locale.US) == country.countryId.lowercase(Locale.US) }
                .map { endpoint ->
                    BundleDownloadOption(
                        id = "${endpoint.countryId}|${endpoint.manifestRegion}",
                        countryCode = country.countryCode,
                        countryName = countryName,
                        displayName = endpoint.regionName ?: endpoint.manifestRegion.replace('-', ' ').replaceFirstChar { if (it.isLowerCase()) it.titlecase(locale) else it.toString() },
                        endpoint = endpoint,
                    )
                }
            BundleDownloadCountrySection(
                id = country.countryId,
                countryCode = country.countryCode,
                countryName = countryName,
                options = options.sortedBy { it.displayName },
            )
        }.sortedBy { it.countryName }
    }

    private fun manifestCountryCodes(): String {
        val codes = manifestEndpoints.map { it.countryCode.trim().uppercase(Locale.US) }
            .filter { it.isNotEmpty() && it != "UNK" }
            .toSortedSet()
        return if (codes.isEmpty()) "n/a" else codes.joinToString(", ")
    }

    private fun configureForScreenshotMode(state: AppScreenshotState) {
        val scenario = countryScreenshotScenario
        val baseFixture = scenario?.let {
            state.fixture.copy(currentSpeedKmh = (it.limitKmh + it.deltaKmh).toDouble(), speedLimitKmh = it.limitKmh,
                streetName = it.street, cityName = it.city, latitude = it.latitude, longitude = it.longitude, insideCity = it.insideCity)
        } ?: state.fixture
        // Match iPhone's optional DEBUG capture input; stationary test defaults stay intact.
        val demonstrationSpeed = launchScreenshotSpeedKmh?.takeIf { BuildConfig.DEBUG && it.isFinite() && it in 0.0..300.0 }
        val fixture = demonstrationSpeed?.let { baseFixture.copy(currentSpeedKmh = it) } ?: baseFixture
        // Deterministic fixtures model a flat phone without live motion sensors.
        phoneScreenAngleDegrees = 0.0
        speedControlsAllowed = fixture.currentSpeedKmh <= DrivingInteractionMotionPolicy.CONTROLS_SPEED_THRESHOLD_KMH
        val selectedCountry = penaltyCountrySelection.update(regionalPackCatalog, fixture.latitude, fixture.longitude,
            fixture.gpsHorizontalAccuracyM, clock.millis() / 1000.0, clock.millis() / 1000.0)
        check(scenario == null || selectedCountry == scenario.countryCode) { "Screenshot GPS country did not resolve" }
        val cameraFixture = state in setOf(AppScreenshotState.CAMERA_LIMIT_ACTIVE, AppScreenshotState.OTHER_SIGN_GIVE_WAY,
            AppScreenshotState.OTHER_SIGN_STOP, AppScreenshotState.OTHER_SIGN_CLEARED)
        val inventoryFixture = state in setOf(AppScreenshotState.MOBIDATA_SIGNS, AppScreenshotState.OSM_INVENTORY_SIGNS)
        val inventorySource = if (state == AppScreenshotState.MOBIDATA_SIGNS) "mobidata-bw-vzk" else "osm-settlement"
        uiState = uiState.copy(
            // Match the iPhone screenshot fixture: show the real recorder controls
            // without opening the camera or creating local media.
            driveRecorderState = if (launchScreenshotDashcam) DriveRecorderState.RECORDING else DriveRecorderState.DISABLED,
            driveRecorderDashcamActive = launchScreenshotDashcam,
            driveRecorderStartedAt = if (launchScreenshotDashcam) clock.instant() else null,
            otherTrafficSignDisplayEnabled = cameraFixture || inventoryFixture,
            inventorySignPictogram = if (inventoryFixture) trafficSignDisplayCatalog.pictogram("give_way") else null,
            inventorySignCode = if (inventoryFixture) "DE:205" else null,
            inventorySignSourceId = if (inventoryFixture) inventorySource else null,
            inventorySignPresentationId = if (inventoryFixture) "screenshot-inventory" else null,
            bundleSpeedProvenance = if (inventoryFixture) BundleSpeedProvenance("inventory_sign", sourceId = inventorySource) else null,
            trafficSignRecognitionEnabled = cameraFixture,
            lastTrafficSignPictogram = when (state) {
                AppScreenshotState.OTHER_SIGN_GIVE_WAY -> trafficSignDisplayCatalog.pictogram("give_way")
                AppScreenshotState.OTHER_SIGN_STOP -> trafficSignDisplayCatalog.pictogram("stop")
                else -> null
            },
            activePenaltyRules = selectedCountry?.let(::loadPenaltyRules) ?: ActivePenaltyRules.unavailable(),
            startupDataState = StartupDataState.READY,
            startupProgress = 1.0,
            startupDetail = ConsumerRuntimeText.SCREENSHOT_READY.text(),
            syncStatus = "ready_fixture",
            activeBundleVersion = "screenshot-fixture",
            activeDBPath = "/tmp/screenshot-fixture.sqlite",
            currentSpeedKmh = fixture.currentSpeedKmh,
            drivingControlsAllowed = speedControlsAllowed,
            stationarySpeedObservedAt = null,
            speedLimitKmh = fixture.speedLimitKmh,
            speedLimitDisplayText = fixture.speedLimitDisplayText,
            isUnlimitedSpeedLimitActive = fixture.isUnlimitedSpeedLimitActive,
            limitWayId = fixture.wayId,
            limitStreetName = fixture.streetName,
            limitStreetBaseName = fixture.streetName,
            limitStreetRef = null,
            limitCityName = fixture.cityName,
            limitCityPlaceName = fixture.cityName,
            limitCityDistrictName = null,
            currentLatitude = fixture.latitude,
            currentLongitude = fixture.longitude,
            gpsHorizontalAccuracyM = fixture.gpsHorizontalAccuracyM,
            gpsSignalBars = fixture.gpsSignalBars,
            gpsFixCount = 1,
            driveStatus = "running",
            hideWelcomeScreen = true,
            appScreenshotState = state,
            lastLookupInsideCity = fixture.insideCity,
            lastLookupHighway = scenario?.highway,
            lastLookupCitySource = "settlement:maxspeed_type:high",
            effectiveSpeedLimitSource = if (cameraFixture) {
                EffectiveSpeedLimitSource.CAMERA
            } else {
                EffectiveSpeedLimitSource.BUNDLE
            },
            effectiveSpeedLimitReason = if (cameraFixture) {
                "screenshot_camera_limit_active"
            } else {
                "screenshot_fixture"
            },
            cameraSpeedLimitEvidence = cameraFixture,
            localObservationStatus = "",
            germanSpeechModelState = GermanSpeechModelState.READY,
            germanSpeechModelStatus = ConsumerRuntimeText.SCREENSHOT_NO_AUDIO.text(),
            gpsLogPath = gpsLogFile().absolutePath,
            matchLogPath = matchLogFile().absolutePath,
        )
    }

    private fun applyPenaltyCountry(countryCode: String?, reason: String, location: Location? = null) {
        TrafficSignOCRLanguageContext.configure(countryCode)
        val rules = countryCode?.let(::loadPenaltyRules) ?: ActivePenaltyRules.unavailable()
        updateState { copy(activePenaltyRules = rules) }
        val signature = Triple(rules.countryCode, rules.fileName, rules.bandCount)
        if (signature != lastPenaltyRulesDiagnostic) {
            lastPenaltyRulesDiagnostic = signature
            appendRuntimeDiagnosticEvent("penalty_rules_selected", mapOf(
                "reason" to reason,
                "locationCountryCode" to countryCode,
                "mapCountryCode" to activeMapCountryCode,
                "rulesCountryCode" to rules.countryCode,
                "rulesFile" to rules.fileName,
                "bandCount" to rules.bandCount,
                "available" to rules.isAvailable,
                "fixTimestampMs" to location?.time,
                "fixAgeMs" to location?.let { clock.millis() - it.time },
                "accuracyM" to location?.takeIf { it.hasAccuracy() }?.accuracy,
                "coverageCountries" to location?.let {
                    regionalPackCatalog?.matches(it.longitude, it.latitude)?.map { region -> region.country }?.distinct()
                },
            ))
        }
    }

    private fun loadPenaltyRules(countryCode: String): ActivePenaltyRules {
        val code = PenaltyCountryCodes.normalize(countryCode) ?: return ActivePenaltyRules.unavailable()
        val assetName = "$code-rules.json"
        val packagedRules = (assetReader.readTextOrNull("Rules/$assetName") ?: assetReader.readTextOrNull(assetName))?.let { raw ->
            runCatching { PenaltyRulesParser.parse(raw) }.getOrNull()
        }?.takeIf { PenaltyCountryCodes.normalize(it.countryCode) == code && it.bands.isNotEmpty() }
        val activeBundle = bootstrapper.activeState()
        val activeBundleCode = PenaltyCountryCodes.normalize(activeBundle?.countryCode)
        if (activeBundleCode == code && activeBundle != null) {
            val bundleDir = File(activeBundle.dbPath).parentFile
            val manifestFile = bundleDir?.resolve("bundle-manifest.v3.json")
            val bundledRules = runCatching {
                val manifest = manifestFile?.takeIf(File::exists)?.let {
                    ContractJson.decodeBundleManifest(it.readText())
                }
                val ruleFile = manifest?.penaltyRules?.file?.takeIf { it.isNotBlank() }
                val rulePath = ruleFile?.let { bundleDir.resolve(it) }?.takeIf(File::isFile)
                rulePath?.readText()
            }.getOrNull()
            val parsedBundleRules = bundledRules?.let { raw ->
                runCatching { PenaltyRulesParser.parse(raw) }.getOrNull()
            }?.takeIf { parsed ->
                PenaltyCountryCodes.normalize(parsed.countryCode) == code && parsed.bands.isNotEmpty()
            }
            if (parsedBundleRules != null && SpeedPenaltyRuleSet.prefersDownloaded(parsedBundleRules, packagedRules)) {
                val ruleFile = manifestFile?.let { manifestPath ->
                    runCatching {
                        ContractJson.decodeBundleManifest(manifestPath.readText()).penaltyRules?.file
                    }.getOrNull()
                }.orEmpty()
                return ActivePenaltyRules(fileName = ruleFile, ruleSet = parsedBundleRules)
            }
        }
        return packagedRules?.let { ActivePenaltyRules(fileName = assetName, ruleSet = it) } ?: ActivePenaltyRules.unavailable(code)
    }

    private fun tokenize(raw: String): String {
        return raw.trim().lowercase(Locale.US).replace(" ", "-").replace("_", "-").replace("/", "-")
    }

    private fun currentObservationCaptureContext(
        wayId: String?,
        streetName: String?,
        cityName: String?,
        confidence: Double?,
    ): LocalObservationCaptureContext {
        return LocalObservationCaptureContext(
            lat = uiState.currentLatitude,
            lon = uiState.currentLongitude,
            headingDeg = null,
            roadCandidateIds = listOfNotNull(wayId?.trim()?.ifBlank { null }),
            cityContext = cityName?.trim()?.ifBlank { null },
            streetContext = streetName?.trim()?.ifBlank { null },
            confidenceCalibrated = confidence,
            sourceVersion = uiState.activeBundleVersion.ifBlank { "none" },
        )
    }

    private fun currentObservationConfidence(): Double? {
        return when {
            uiState.speedLimitKmh != null || uiState.speedLimitDisplayText != null || uiState.isUnlimitedSpeedLimitActive -> 0.85
            uiState.lastLookupNearestCandidateM != null -> 0.55
            else -> null
        }
    }

    @SuppressLint("MissingPermission")
    private fun startLocationUpdates() {
        if (!hasLocationPermission()) {
            updateState {
                copy(
                    driveStatus = "location_denied",
                    lastError = ConsumerRuntimeText.LOCATION_DENIED.text(),
                )
            }
            return
        }
        stopLocationUpdates()
        preciseLocationIntake.reset()
        resetDerivedSpeedTracking()
        updateState { copy(currentSpeedKmh = 0.0) }
        ensureDrivingLogsExist()
        val enabledProviders = locationManager.getProviders(true).filterNotNull()
        val preciseProviders = if (hasFineLocationPermission()) {
            enabledProviders.filter { provider ->
                provider == LocationManager.GPS_PROVIDER || provider == "fused"
            }
        } else {
            emptyList()
        }
        val hasNetworkProvider = LocationManager.NETWORK_PROVIDER in enabledProviders
        if (preciseProviders.isEmpty() && !hasNetworkProvider) {
            updateState {
                copy(
                    driveStatus = "location_error",
                    lastError = ConsumerRuntimeText.LOCATION_PROVIDERS_MISSING.text(),
                )
            }
            return
        }
        preciseProviders.forEach { provider ->
            runCatching {
                // TSR applicability requires road evidence no older than 1.5s.
                // A 3s request made the exit guard stale between ordinary fixes.
                // The lookup worker coalesces pending fixes if matching is slower.
                locationManager.requestLocationUpdates(provider, 1_000L, 0f, locationListener, Looper.getMainLooper())
            }.onFailure {
                updateState {
                    copy(
                        speedLimitKmh = null, speedLimitDisplayText = null, isUnlimitedSpeedLimitActive = false,
                        effectiveSpeedLimitSource = EffectiveSpeedLimitSource.NONE, cameraSpeedLimitEvidence = false,
                        driveStatus = "location_error",
                        lastError = it.message ?: ConsumerRuntimeText.LOCATION_UPDATES_FAILED.text(),
                    )
                }
            }
        }
        if (hasNetworkProvider) {
            runCatching {
                locationManager.requestLocationUpdates(
                    LocationManager.NETWORK_PROVIDER,
                    5_000L,
                    0f,
                    coarseLocationListener,
                    Looper.getMainLooper(),
                )
            }.onFailure {
                appendRuntimeDiagnosticEvent(
                    event = "coarse_location_updates_failed",
                    details = mapOf("error" to (it.message ?: it.javaClass.simpleName)),
                )
            }
        }
        preciseProviders.mapNotNull { provider -> runCatching { locationManager.getLastKnownLocation(provider) }.getOrNull() }
            .maxByOrNull { it.time }
            ?.let(::consumeLocation)
        if (hasNetworkProvider) {
            runCatching { locationManager.getLastKnownLocation(LocationManager.NETWORK_PROVIDER) }
                .getOrNull()
                ?.let(::consumeCoarseLocation)
        }
        updateState {
            copy(
                driveStatus = "running",
                lastError = "",
                gpsLogPath = gpsLogFile().absolutePath,
                matchLogPath = matchLogFile().absolutePath,
            )
        }
    }

    private fun stopLocationUpdates() {
        runCatching { locationManager.removeUpdates(locationListener) }
        runCatching { locationManager.removeUpdates(coarseLocationListener) }
    }

    private fun resetDerivedSpeedTracking() {
        recentSpeedSampleLocations.clear()
    }

    private fun updateCurrentSpeed(location: Location): Double {
        if (recentSpeedSampleLocations.isNotEmpty() && location.time <= recentSpeedSampleLocations.last().time) {
            recentSpeedSampleLocations.clear()
        }

        recentSpeedSampleLocations += Location(location)
        // Keep a short history so low-speed fallback can use recent displacement.
        recentSpeedSampleLocations.removeAll { location.time - it.time > DERIVED_SPEED_COMPUTATION_MAX_WINDOW_MS }

        val gpsSpeedKmh = max(0.0, location.speed.toDouble()) * 3.6
        val speedAccuracyKmh = if (location.hasSpeedAccuracy()) location.speedAccuracyMetersPerSecond.toDouble() * 3.6 else null
        val referenceLocation = recentSpeedSampleLocations.firstOrNull()
        val fallbackDerivedSpeedKmh = if (referenceLocation != null) {
            val elapsedSeconds = (location.time - referenceLocation.time).toDouble() / 1_000.0
            val accuracyAllowanceM = max(
                0.0,
                max(
                    referenceLocation.accuracy.toDouble().takeIf { it.isFinite() && it >= 0.0 } ?: 0.0,
                    location.accuracy.toDouble().takeIf { it.isFinite() && it >= 0.0 } ?: 0.0,
                ),
            )
            if (elapsedSeconds >= DERIVED_SPEED_COMPUTATION_MIN_WINDOW_SECONDS) {
                derivedSpeedKmh(
                    distanceM = location.distanceTo(referenceLocation).toDouble(),
                    elapsedSeconds = elapsedSeconds,
                    accuracyAllowanceM = accuracyAllowanceM,
                )
            } else {
                0.0
            }
        } else {
            0.0
        }
        return filteredDisplaySpeedKmh(
            rawSpeedKmh = gpsSpeedKmh,
            fallbackDerivedSpeedKmh = fallbackDerivedSpeedKmh,
            speedAccuracyKmh = speedAccuracyKmh,
            previousDisplaySpeedKmh = uiState.currentSpeedKmh,
        )
    }

    private fun selectRouteByRoadEvidence(
        candidates: List<LocalBundleRoute>,
        currentDBPath: String?,
        location: Location,
        headingDegrees: Double?,
        speedKmh: Double,
        horizontalAccuracyM: Double?,
        gpsSignalBars: Int,
    ): LocalBundleRoute? {
        if (candidates.isEmpty()) return null
        if (candidates.size == 1) return candidates.first()
        val radiusM = lookupRadiusForHorizontalAccuracy(horizontalAccuracyM ?: 50.0)
        val probes = candidates.mapNotNull { candidate ->
            runCatching {
                withLookupService(
                    dbPath = candidate.dbPath,
                    countryCode = candidate.countryCode,
                ) { lookup ->
                    val result = lookup.lookupRouteEvidence(
                        lat = location.latitude,
                        lon = location.longitude,
                        radiusM = radiusM,
                        maxCandidates = 1200,
                        headingDeg = headingDegrees,
                        speedKmh = speedKmh,
                        horizontalAccuracyM = horizontalAccuracyM,
                        gpsSignalBars = gpsSignalBars,
                        headingAccuracyDeg = location.bearingAccuracyDegrees.toDouble().takeIf { location.hasBearingAccuracy() },
                    )
                    BundleRouteProbe(
                        route = candidate,
                        hasWayMatch = result.hasWayMatch,
                        hasSpeedMatch = result.hasSpeedMatch,
                        nearestCandidateDistanceM = result.nearestCandidateDistanceM,
                        nearestSpeedCandidateDistanceM = result.nearestSpeedCandidateDistanceM,
                        candidateCount = result.candidateCount,
                        speedCandidateCount = result.speedCandidateCount,
                    )
                }
            }.onFailure { error ->
                appendRuntimeDiagnosticEvent("bundle_probe_error", mapOf(
                    "region" to candidate.region, "dbPath" to candidate.dbPath,
                    "errorClass" to error.javaClass.name,
                    "error" to (error.message ?: error.javaClass.simpleName)))
            }.getOrNull()
        }
        return BundleRouteSelection.choose(probes, currentDBPath, coveringRoutes = candidates) ?: candidates.first()
    }

    private fun retainBundleSpeedLimitIfGeometryGap(
        result: SpeedLookupResult,
        location: Location,
        geometryGap: Boolean,
        bundleDBPath: String,
    ): Int? {
        if (result.wayId != null) {
            if (result.speedLimitKmh != null) {
                lastKnownBundleSpeedLimitKmh = result.speedLimitKmh
                lastKnownBundleSpeedLimitAtMs = location.time
                lastKnownBundleSpeedLimitLocation = Location(location)
                lastKnownBundleDBPath = bundleDBPath
            } else {
                lastKnownBundleSpeedLimitKmh = null
                lastKnownBundleSpeedLimitAtMs = null
                lastKnownBundleSpeedLimitLocation = null
                lastKnownBundleDBPath = null
            }
            return null
        }
        if (!geometryGap) {
            return null
        }
        val lastSpeed = lastKnownBundleSpeedLimitKmh
        val lastAt = lastKnownBundleSpeedLimitAtMs
        val lastLocation = lastKnownBundleSpeedLimitLocation
        val ageMs = lastAt?.let { location.time - it }
        val distanceM = lastLocation?.distanceTo(location)?.toDouble()
        val eligible = lastSpeed != null && lastKnownBundleDBPath == bundleDBPath &&
            ageMs != null && ageMs in 0..STALE_BUNDLE_SPEED_LIMIT_MAX_AGE_MS &&
            distanceM != null && distanceM <= STALE_BUNDLE_SPEED_LIMIT_MAX_DISTANCE_M
        return lastSpeed.takeIf { eligible }
    }

    private fun consumeLocation(incomingLocation: Location) {
        tripJournal.location(incomingLocation)
        if (!hasFineLocationPermission() || incomingLocation.provider == LocationManager.NETWORK_PROVIDER) {
            return
        }
        val receivedAtMs = clock.millis()
        val intake = preciseLocationIntake.evaluate(
            PreciseLocationSample(incomingLocation.time, incomingLocation.elapsedRealtimeNanos,
                incomingLocation.latitude, incomingLocation.longitude,
                incomingLocation.accuracy.toDouble().takeIf { incomingLocation.hasAccuracy() }),
            receivedAtMs, SystemClock.elapsedRealtimeNanos(),
        )
        if (intake is PreciseLocationIntakeResult.Rejected) {
            val invalidMotionFix = intake.reason == PreciseLocationRejection.INVALID_COORDINATES ||
                intake.reason == PreciseLocationRejection.INVALID_HORIZONTAL_ACCURACY
            val fixNanos = incomingLocation.elapsedRealtimeNanos
            if (invalidMotionFix && fixNanos > 0L && fixNanos > lastDepartureFixNanos &&
                fixNanos <= SystemClock.elapsedRealtimeNanos()) {
                // A new invalid fix revokes motion evidence; delayed older fixes do not.
                lastDepartureFixNanos = fixNanos
                laneDepartureMotionHistory.reset()
            }
            if (intake.reason != PreciseLocationRejection.DUPLICATE_FIX) { clearUpcomingSpeedLimit(); updateState { this } }
            if (intake.reason != PreciseLocationRejection.DUPLICATE_FIX &&
                receivedAtMs - lastPreciseLocationDiagnosticAtMs >= 5_000) {
                lastPreciseLocationDiagnosticAtMs = receivedAtMs
                appendRuntimeDiagnosticEvent("precise_location_rejected", mapOf(
                    "reason" to intake.reason.diagnosticValue, "provider" to incomingLocation.provider,
                    "fixAgeMs" to receivedAtMs - incomingLocation.time))
            }
            return
        }
        intake as PreciseLocationIntakeResult.Accepted
        val location = if (intake.wallClockAdjusted) {
            if (receivedAtMs - lastPreciseLocationDiagnosticAtMs >= 5_000) {
                lastPreciseLocationDiagnosticAtMs = receivedAtMs
                appendRuntimeDiagnosticEvent("precise_location_normalized", mapOf(
                    "provider" to incomingLocation.provider, "originalTimestampMs" to incomingLocation.time,
                    "timestampMs" to intake.timestampMs, "fixAgeMs" to receivedAtMs - intake.timestampMs))
            }
            Location(incomingLocation).also { it.time = intake.timestampMs }
        } else incomingLocation
        discoverPacks(location)
        val previousLocation = recentSpeedSampleLocations
            .asReversed()
            .firstOrNull { prior ->
                location.time > prior.time && location.distanceTo(prior).toDouble() > 0.1
            }
        val trafficSignHeadingDegrees = trafficSignHeadingDegrees(
            reportedBearingDegrees = location.bearing.toDouble().takeIf { location.hasBearing() },
            previousLatitude = previousLocation?.latitude,
            previousLongitude = previousLocation?.longitude,
            currentLatitude = location.latitude,
            currentLongitude = location.longitude,
        )
        if (!location.hasAccuracy() || location.accuracy !in 0f..25f || !location.hasBearingAccuracy() || location.bearingAccuracyDegrees !in 0f..35f) {
            clearUpcomingSpeedLimit(); updateState { this }
        }
        signCollection.recordLocation(location)
        latestCaptureLocation = Location(location)
        if (location.elapsedRealtimeNanos > lastDepartureFixNanos) {
            val age = SystemClock.elapsedRealtimeNanos() - location.elapsedRealtimeNanos
            if (age in 0L..2_000_000_000L) {
                lastDepartureFixNanos = location.elapsedRealtimeNanos
                val valid = location.hasSpeed() && location.hasBearing() && location.hasBearingAccuracy() &&
                    location.hasAccuracy() && location.accuracy in 0f..30f
                laneDepartureMotionHistory.recordFix(location.elapsedRealtimeNanos / 1e9,
                    if (valid) location.speed.toDouble() else Double.NaN,
                    if (valid) location.bearing.toDouble() else Double.NaN,
                    if (valid) location.bearingAccuracyDegrees.toDouble() else Double.NaN)
            } else laneDepartureMotionHistory.reset()
        }
        if (location.hasBearing() && location.hasBearingAccuracy() && location.hasSpeed() && location.hasAccuracy()) {
            roadPathSession.recordLocation(location.time / 1000.0, location.latitude, location.longitude,
                location.bearing.toDouble(), location.speed.toDouble(), location.accuracy.toDouble(),
                location.bearingAccuracyDegrees.toDouble())
            lanePreviewSession.recordLocation(location.time / 1000.0, location.latitude, location.longitude,
                location.bearing.toDouble(), location.speed.toDouble(), location.accuracy.toDouble(),
                location.bearingAccuracyDegrees.toDouble())
        }
        if (location.hasAccuracy() && location.accuracy in 0f..50f) {
            speedReferenceLastLocation?.let { previous ->
                val elapsed = (location.elapsedRealtimeNanos - previous.elapsedRealtimeNanos) / 1e9
                val traveled = previous.distanceTo(location).toDouble()
                if (elapsed > 0 && traveled <= maxOf(160.0, elapsed * 70)) speedReference.tick(traveled)
            }
            if (speedReferenceLastLocation?.let { location.elapsedRealtimeNanos > it.elapsedRealtimeNanos } != false) speedReferenceLastLocation = Location(location)
        }
        val filteredSpeedKmh = updateCurrentSpeed(location)
        val motion = DrivingInteractionMotionPolicy.observe(
            previouslyAllowed = speedControlsAllowed,
            rawSpeedMetersPerSecond = location.speed.toDouble().takeIf { location.hasSpeed() },
            filteredSpeedKmh = filteredSpeedKmh,
            horizontalAccuracyMeters = location.accuracy.toDouble().takeIf { location.hasAccuracy() },
            observedAt = Instant.ofEpochMilli(location.time),
            now = clock.instant(),
        )
        speedControlsAllowed = motion.controlsAllowed
        drivingControlObservedAt = Instant.ofEpochMilli(location.time)
        drivingControlAccuracy = location.accuracy.toDouble().takeIf { location.hasAccuracy() }
        val controlsAllowed = DrivingControlPosturePolicy.controlsAllowed(speedControlsAllowed, phoneScreenAngleDegrees,
            filteredSpeedKmh, DrivingControlPosturePolicy.hasSignal(
                drivingControlObservedAt, drivingControlAccuracy, clock.instant()))
        val position = TrafficSignPositionSample(
            timestampMs = location.time,
            latitude = location.latitude,
            longitude = location.longitude,
            headingDegrees = trafficSignHeadingDegrees,
            speedMetersPerSecond = filteredSpeedKmh / 3.6,
        )
        latestTrafficSignPosition = position
        val gpsFixCount = uiState.gpsFixCount + 1
        val gpsHorizontalAccuracyM = location.accuracy.toDouble().takeIf { it >= 0.0 }
        val gpsSignalBars = gpsSignalBars(gpsHorizontalAccuracyM)

        updateState {
            copy(
                currentSpeedKmh = filteredSpeedKmh,
                drivingControlsAllowed = controlsAllowed,
                phoneIsFlat = DrivingControlPosturePolicy.isFlat(phoneScreenAngleDegrees),
                drivingControlHasSignal = DrivingControlPosturePolicy.hasSignal(drivingControlObservedAt, drivingControlAccuracy, clock.instant()),
                stationarySpeedObservedAt = motion.stationaryObservedAt,
                currentLatitude = location.latitude,
                currentLongitude = location.longitude,
                gpsHorizontalAccuracyM = gpsHorizontalAccuracyM,
                gpsSignalBars = gpsSignalBars,
                gpsFixCount = gpsFixCount,
                driveStatus = "running",
                lastError = if (driveStatus == "location_error") "" else lastError,
            )
        }
        if (!controlsAllowed && uiState.speedCaptureMode != SpeedCaptureModeState.IDLE) {
            cancelSpeedCapture(reason = null)
        }
        refreshCameraDaylight()
        reconcilePhotoCaptureSession()
        maybeSpeakOverspeedWarning()
        maybeCapturePanoramaxPhoto()

        // Recording, capture metadata and raw speed/position above continue in Settings.
        // Only map routing/SQLite matching is replaceable and paused.
        if (lookupToken.isPaused()) return
        val token = lookupToken.snapshot()
        val sessionId = trafficSignDriveSessionId
        fun enqueueLookupLog(
            status: String,
            result: SpeedLookupResult?,
            matchContext: WayMatchContext?,
            overrideSpeedKmh: Int? = null,
            errorText: String? = null,
            effective: EffectiveSpeedLimit? = null,
        ) {
            val logTicket = debugLogPersistence.ticket() ?: return
            val logLocation = Location(location)
            diagnosticsExecutor.execute log@{
                if (isDisposed.get() || !lookupToken.isCurrent(token) || sessionId != trafficSignDriveSessionId) return@log
                runCatching {
                    debugLogPersistence.write(logTicket) {
                        ensureDrivingLogsExist()
                        appendGpsFixRow(
                            fixId = gpsFixCount,
                            location = logLocation,
                            speedKmh = filteredSpeedKmh,
                            status = status,
                            result = result,
                            overrideSpeedKmh = overrideSpeedKmh,
                            errorText = errorText,
                        )
                        appendMatchLogEntry(
                            fixId = gpsFixCount,
                            location = logLocation,
                            speedKmh = filteredSpeedKmh,
                            status = status,
                            result = result,
                            matchContext = matchContext,
                            gpsSignalBars = gpsSignalBars,
                            overrideSpeedKmh = overrideSpeedKmh,
                            errorText = errorText,
                            effective = effective,
                        )
                    }
                }.onFailure { error ->
                    appendRuntimeDiagnosticEvent("lookup_log_failed", mapOf("error" to (error.message ?: error.javaClass.simpleName)))
                }
            }
        }

        val upcomingEpoch = upcomingSpeedLimitEpoch
        val lookupSubmittedAtNs = SystemClock.elapsedRealtimeNanos()
        lookupWorker.submit lookup@{
            // New GPS arrivals replace pending work without cancelling this lookup.
            // Stop/restart, source changes and stale positions still invalidate it.
            if (isDisposed.get() || !isDriving || sessionId != trafficSignDriveSessionId || !lookupToken.isCurrent(token)) return@lookup
            var expectedGeneration = trafficSignGeneration.get()
            val lookupStartedAtNs = SystemClock.elapsedRealtimeNanos()
            var probeTimeMs = 0.0
            var selectedQueryTimeMs = 0.0
            fun lookupIsFresh(stage: String = "publication"): Boolean {
                val nowMs = clock.millis()
                val latest = latestTrafficSignPosition
                val reason = when {
                    isDisposed.get() || !isDriving || sessionId != trafficSignDriveSessionId -> "session_changed"
                    !lookupToken.isCurrent(token) -> "lookup_invalidated"
                    trafficSignGeneration.get() != expectedGeneration -> "source_generation_changed"
                    else -> TrafficSignRoadContextFreshness.rejectionReason(position, latest, nowMs)
                }
                if (reason == null) return true
                val last = lastLookupDiscardDiagnosticAtMs.get()
                if (nowMs - last >= 5_000 && lastLookupDiscardDiagnosticAtMs.compareAndSet(last, nowMs)) {
                    appendRuntimeDiagnosticEvent("lookup_discarded", mapOf(
                        "reason" to reason, "stage" to stage, "fixId" to gpsFixCount,
                        "fixAgeMs" to nowMs - position.timestampMs,
                        "latestFixAgeMs" to latest?.let { nowMs - it.timestampMs },
                        "queueTimeMs" to (lookupStartedAtNs - lookupSubmittedAtNs) / 1e6,
                        "elapsedMs" to (SystemClock.elapsedRealtimeNanos() - lookupStartedAtNs) / 1e6,
                        "probeTimeMs" to probeTimeMs, "selectedQueryTimeMs" to selectedQueryTimeMs,
                        "lat" to position.latitude, "lon" to position.longitude))
                }
                return false
            }
            if (!lookupIsFresh("admission")) return@lookup
            if (resetLookupHistoryOnResume) {
                // The worker owns continuity; reset after the previous query has returned.
                wayMatchTracker.reset()
                lastKnownBundleSpeedLimitKmh = null
                lastKnownBundleSpeedLimitAtMs = null
                lastKnownBundleSpeedLimitLocation = null
                lastKnownBundleDBPath = null
                resetLookupHistoryOnResume = false
            }
            val fallbackDBPath = uiState.activeDBPath.takeIf { it.isNotBlank() && File(it).exists() }
            val fallbackBundleVersion = uiState.activeBundleVersion
            val coverageResult = runCatching {
                bootstrapper.resolveLocalBundleRoutes(
                    lat = location.latitude,
                    lon = location.longitude,
                    fallbackDBPath = null,
                )
            }.onFailure { error ->
                appendRuntimeDiagnosticEvent(
                    event = "bundle_route_error",
                    details = mapOf(
                        "lat" to location.latitude,
                        "lon" to location.longitude,
                        "fallbackDbPath" to fallbackDBPath,
                        "errorClass" to error.javaClass.name,
                        "error" to (error.message ?: error.javaClass.simpleName),
                    ),
                )
            }
            val coveringRoutes = coverageResult.getOrNull().orEmpty()
            val validDownloadFix = location.hasAccuracy() && FirstLocationPackPolicy.acceptsFix(
                location.latitude, location.longitude, location.accuracy.toDouble(),
                location.time / 1000.0, clock.millis() / 1000.0)
            // Resolve without the active-DB fallback so only installed coverage counts.
            val covered = coveringRoutes.isNotEmpty()
            val recommendation = if (coverageResult.isSuccess && validDownloadFix && !covered) {
                val options = uiState.bundleDownloadSections.flatMap { it.options }
                regionalPackCatalog?.recommendedDownloadId(location.longitude, location.latitude,
                    hasInstalledCoverage = covered, availableDownloadIds = options.map { it.id }.toSet())
            } else null
            mainHandler.post {
                if (lookupIsFresh()) updateState { copy(missingCoverageDownloadOptionId = recommendation) }
            }
            val probesStartedAtNs = SystemClock.elapsedRealtimeNanos()
            val route = selectRouteByRoadEvidence(
                candidates = coveringRoutes,
                currentDBPath = fallbackDBPath,
                location = location,
                headingDegrees = trafficSignHeadingDegrees,
                speedKmh = filteredSpeedKmh,
                horizontalAccuracyM = gpsHorizontalAccuracyM,
                gpsSignalBars = gpsSignalBars,
            )
            probeTimeMs = (SystemClock.elapsedRealtimeNanos() - probesStartedAtNs) / 1e6
            val routedDBPath = route?.dbPath?.takeIf { it.isNotBlank() && File(it).exists() }
            val effectiveDBPath = routedDBPath
            // The persisted active-bundle file can describe an older bundle
            // while route selection has already moved to another installed
            // region. Prefer the committed route country, then the selected
            // route itself when it is the current database path. Otherwise a
            // stale country would make every lookup look like a bundle switch.
            val fallbackCountryCode = activeMapCountryCode
                ?: normalizedCountryCode(route?.countryCode)
                    ?.takeIf { routedDBPath == fallbackDBPath }
                ?: normalizedCountryCode(bootstrapper.activeState()?.countryCode)
                ?: inferCountryCodeFromDBPath(fallbackDBPath)
            val effectiveCountryCode = normalizedCountryCode(route?.countryCode)
                ?: inferCountryCodeFromDBPath(effectiveDBPath)
            val effectiveBundleVersion = route?.bundleVersion ?: "none"
            val effectiveBundleSha256 = route?.dbSha256
                ?.trim()
                ?.lowercase(Locale.US)
                ?.takeIf { VERIFIED_SHA256.matches(it) }
            val previousTrafficSignBundleSha256 = synchronized(trafficSignStateLock) {
                latestTrafficSignContext?.bundleSha256
            }
            val routeChanged = route != null && BundleRouteIdentity(
                dbPath = routedDBPath,
                bundleVersion = effectiveBundleVersion,
                countryCode = effectiveCountryCode,
                dbSha256 = effectiveBundleSha256,
            ).differsFrom(
                BundleRouteIdentity(
                    dbPath = fallbackDBPath,
                    bundleVersion = fallbackBundleVersion,
                    countryCode = fallbackCountryCode,
                    dbSha256 = previousTrafficSignBundleSha256,
                )
            )

            if (!lookupIsFresh("after_bundle_probes")) return@lookup

            // Keep the country-specific legal rules and the bundled TSR model
            // on the same route-selection event. The callback is posted to
            // the main lane because it also controls the CameraX runtime.
            if (effectiveCountryCode != null) {
                val selectionReason = if (routeChanged) "bundle_route_switch" else "first_location_bundle_selection"
                mainHandler.post {
                    if (isDisposed.get() || sessionId != trafficSignDriveSessionId || !lookupToken.isCurrent(token)) return@post
                    if (effectiveDBPath != null) {
                        selectedLookupCountrySource = LookupCountrySource(effectiveDBPath, effectiveCountryCode)
                    }
                    if (BundleRouteSelection.shouldSelectTrafficSignModel(
                            activeCountryCode = activeMapCountryCode,
                            selectedCountryCode = effectiveCountryCode,
                            routeChanged = routeChanged,
                        )
                    ) {
                        onTrafficSignBundleSelected(effectiveCountryCode, selectionReason)
                    }
                }
            }

            if (routeChanged && effectiveDBPath != null) {
                lookupToken.mutateIfCurrent(token) {
                    coarseLocationSequence++
                    val nextTrafficSignGeneration = trafficSignGeneration.incrementAndGet(
                        uiState.trafficSignRecognitionEnabled && isDriving,
                    )
                    expectedGeneration = nextTrafficSignGeneration
                    synchronized(trafficSignStateLock) {
                        trafficSignResolver.clear()
                        immediateTrafficSignOverride = null
                        latestTrafficSignContext = null
                        latestCollectionPhoneRoadMatch = null
                        latestTrafficSignMatchedPosition = null
                        latestResolverLocation = null
                        resetTrafficSignTraversalLocked()
                    }
                    appendRuntimeDiagnosticEvent(
                        event = "bundle_route_switched",
                        details = mapOf(
                            "lat" to location.latitude,
                            "lon" to location.longitude,
                            "region" to route?.region,
                            "bundleVersion" to effectiveBundleVersion,
                            "dbPath" to effectiveDBPath,
                            "previousDbPath" to fallbackDBPath,
                            "countryCode" to effectiveCountryCode,
                            "fallbackBundleVersion" to fallbackBundleVersion,
                            "fallbackCountryCode" to fallbackCountryCode,
                            "bundleSha256" to effectiveBundleSha256,
                            "previousBundleSha256" to previousTrafficSignBundleSha256,
                        ),
                    )
                    postState {
                        if (!lookupToken.isCurrent(token)) this else copy(
                            activeBundleVersion = effectiveBundleVersion,
                            activeDBPath = effectiveDBPath,
                            coarseCityName = null,
                            coarseCityPlaceName = null,
                            coarseCityDistrictName = null,
                            coarseCitySource = "n/a",

                            trafficSignGeneration = nextTrafficSignGeneration,
                            cameraSpeedLimitEvidence = false,
                            trafficSignFinalConfidence = null,
                            trafficSignAccumulatedSupport = null,
                        )
                    }
                } ?: return@lookup
            }

            if (effectiveDBPath == null) {
                inventoryCaptureSignIds = emptyList()
                runCatching { inventorySignRuntime.finish(clock.instant()) }
                val sourceChanged = activeMapCountryCode != null || selectedLookupCountrySource != null ||
                    synchronized(trafficSignStateLock) { latestTrafficSignContext != null || latestTrafficSignMapFix != null }
                coarseLocationSequence++
                wayMatchTracker.reset()
                lastKnownBundleSpeedLimitKmh = null
                lastKnownBundleSpeedLimitAtMs = null
                lastKnownBundleSpeedLimitLocation = null
                lastKnownBundleDBPath = null
                lastKnownLimitPresentation.reset()
                selectedLookupCountrySource = null
                activeMapCountryCode = null
                activeLocalSpeedCorrection = null
                if (sourceChanged) {
                    synchronized(trafficSignStateLock) {
                        latestTrafficSignBase = TrafficSignBaseLimit(null, EffectiveSpeedLimitSource.NONE, "no_coverage")
                        latestTrafficSignMapFix = null
                        updateBundledSpeedReference("none", null)
                        speedReference.context(null, null, emptySet(), "unknown", false)
                    }
                    invalidateTrafficSignGeneration(clearAssertion = true, reason = "no_coverage",
                        permitWrites = isDriving && uiState.trafficSignRecognitionEnabled)
                    expectedGeneration = trafficSignGeneration.get()
                }
                postState {
                    if (!lookupIsFresh()) this else copy(
                        activeDBPath = "",
                        activeBundleVersion = "none",
                        inventorySignPictogram = null,
                        inventorySignParameterText = null,
                        inventorySignCode = null,
                        speedLimitKmh = null,
                        speedLimitDisplayText = null,
                        isUnlimitedSpeedLimitActive = false,
                        limitWayId = null,
                        limitStreetName = null,
                        limitStreetBaseName = null,
                        limitStreetRef = null,
                        limitCityName = null,
                        limitCityPlaceName = null,
                        limitCityDistrictName = null,
                        lastLookupInsideCity = null, lastLookupHighway = null,
                        lastLookupCitySource = "n/a",
                        lastLookupQueryMs = 0.0,
                        lastLookupCandidateCount = 0,
                        lastLookupSpeedCandidateCount = 0,
                        lastLookupNearestCandidateM = null,
                        lastLookupNearestSpeedCandidateM = null,
                        coarseCityName = null,
                        coarseCityPlaceName = null,
                        coarseCityDistrictName = null,
                        coarseCitySource = "n/a",
                        tunnelModeState = TunnelModeState.INACTIVE,
                        isLowSpeedMatchingRuleActive = false,
                        gpsLogPath = gpsLogFile().absolutePath,
                        matchLogPath = matchLogFile().absolutePath,
                    )
                }
                enqueueLookupLog(status = "no_database", result = null, matchContext = null)
                return@lookup
            }

            try {
                // Match iPhone's bundle-switch reset before the first query in
                // the new database; repeated fixes in that bundle keep continuity.
                wayMatchTracker.selectBundle(BundleRouteIdentity(effectiveDBPath, effectiveBundleVersion,
                    effectiveCountryCode, effectiveBundleSha256))
                val matchContext = wayMatchTracker.snapshotOrNull()
                var result = withLookupService(
                    dbPath = effectiveDBPath,
                    countryCode = resolveLookupCountryCode(effectiveDBPath, effectiveCountryCode),
                ) { lookup ->
                    lookup.lookup(
                        lat = location.latitude,
                        lon = location.longitude,
                        radiusM = lookupRadiusForHorizontalAccuracy(location.accuracy.toDouble()),
                        maxCandidates = 1200,
                        headingDeg = trafficSignHeadingDegrees,
                        speedKmh = filteredSpeedKmh,
                        horizontalAccuracyM = gpsHorizontalAccuracyM,
                        gpsSignalBars = gpsSignalBars,
                        matchContext = matchContext,
                        headingAccuracyDeg = location.bearingAccuracyDegrees.toDouble().takeIf { location.hasBearingAccuracy() },
                    )
                }
                selectedQueryTimeMs = result.queryTimeMs
                val baseQueryCompletedAt = clock.instant()
                if (!lookupIsFresh("after_selected_query")) return@lookup
                val overlayStartedAtNanos = System.nanoTime()
                result = applyInventorySigns(result, location, effectiveDBPath, effectiveBundleVersion,
                    effectiveBundleSha256, effectiveCountryCode, trafficSignHeadingDegrees)
                result = applyCameraTownLocality(result, location, effectiveCountryCode)
                val overlayMs = (System.nanoTime() - overlayStartedAtNanos) / 1_000_000.0
                val inventoryQueryCompletedAt = clock.instant()
                if (!lookupIsFresh("after_inventory_query")) return@lookup
                val activeCorrectionOverrideValue = applyActiveLocalSpeedCorrectionIfNeeded(result = result, location = location,
                    onScopeConfirmed = { expectedGeneration = it })
                // Saved observations remain review/export evidence; expired
                // voice/camera assertions must not return through the map index.
                val localOverrideValue = activeCorrectionOverrideValue
                val geometryGap = result.wayId == null && result.candidateCount == 0 && result.speedCandidateCount == 0
                val staleSpeedLimitKmh = retainBundleSpeedLimitIfGeometryGap(
                    result = result,
                    location = location,
                    geometryGap = geometryGap,
                    bundleDBPath = effectiveDBPath,
                )
                val baseLimit = trafficSignBaseLimit(
                    localOverrideValue = localOverrideValue,
                    localCorrectionId = activeLocalSpeedCorrection?.observationId,
                    result = result,
                    countryCode = effectiveCountryCode ?: "ZZZ",
                    staleSpeedLimitKmh = staleSpeedLimitKmh,
                    isUserCorrection = activeCorrectionOverrideValue != null,
                )
                val evaluation = evaluateTrafficSignSources(
                    expectedLookupToken = token,
                    lookupSequence = gpsFixCount.toLong(),
                    expectedGeneration = expectedGeneration,
                    position = position,
                    result = result,
                    location = location,
                    base = baseLimit,
                    bundleVersion = effectiveBundleVersion,
                    bundleSha256 = effectiveBundleSha256,
                    bundleDbPath = effectiveDBPath,
                    countryCode = effectiveCountryCode ?: "ZZZ",
                    localCorrectionRevision = activeLocalSpeedCorrection?.observationId,
                    headingDegrees = trafficSignHeadingDegrees,
                    matchedFixCount = matchContext?.matchedFixCount ?: 0,
                ) ?: return@lookup
                expectedGeneration = evaluation.generation
                val effectiveSpeed = evaluation.effective.resolution?.speedKmh
                val effectiveDisplayText = if (evaluation.effective.resolution?.kind == TrafficSignResolvedLimitKind.WALK) "Schritt" else null
                val unlimitedActive = evaluation.effective.resolution?.kind == TrafficSignResolvedLimitKind.UNLIMITED
                val committedEvaluation = lookupToken.mutateIfCurrent(token) {
                    wayMatchTracker.record(
                        result = result,
                        lat = location.latitude,
                        lon = location.longitude,
                        horizontalAccuracyM = gpsHorizontalAccuracyM,
                        gpsSignalBars = gpsSignalBars,
                        headingDeg = location.bearing.toDouble().takeIf { location.hasBearing() },
                        speedKmh = filteredSpeedKmh,
                        headingAccuracyDeg = location.bearingAccuracyDegrees.toDouble().takeIf { location.hasBearingAccuracy() },
                    )
                    evaluation
                } ?: return@lookup
                // Publish the reconciled speed before any drive-log file work.
                // A camera passage may already have queued its own UI update.
                postState {
                    val publishSpeed = trafficSignStateRevision.get() == committedEvaluation.revision
                    if (!lookupToken.isLatestCommitted(token, gpsFixCount.toLong()) || !lookupIsFresh() ||
                        this@ConsumerSessionController.trafficSignGeneration.get() != committedEvaluation.generation ||
                        (committedEvaluation.tsrWasEnabled && (!trafficSignRecognitionEnabled || !this@ConsumerSessionController.isDriving))
                    ) {
                        this
                    } else {
                        consumeUpcomingSpeedLimit(result, "$effectiveDBPath|$effectiveBundleVersion|${effectiveBundleSha256.orEmpty()}", location, upcomingEpoch)
                        if (!result.wayId.isNullOrBlank() && result.matchedWayStable &&
                            location.hasAccuracy() && location.accuracy in 0f..50f &&
                            clock.millis() - location.time in -1000L..3000L) {
                            tripJournal.matchedPlace(location.time / 1000.0, result.streetName, result.cityName,
                                location.latitude, location.longitude, location.accuracy.toDouble())
                        }
                        appendRuntimeDiagnosticEvent("speed_lookup_publication", mapOf(
                            "fix_id" to gpsFixCount, "fix_at" to Instant.ofEpochMilli(location.time).toString(),
                            "query_finished_at" to baseQueryCompletedAt.toString(), "inventory_finished_at" to inventoryQueryCompletedAt.toString(),
                            "ui_published_at" to clock.instant().toString(), "fix_age_ms" to (clock.millis() - location.time),
                            "base_query_ms" to result.queryTimeMs, "inventory_overlay_ms" to overlayMs,
                            "lookup_stage_ms" to result.lookupStageMs, "candidate_count" to result.candidateCount,
                            "upcoming_horizon_m" to result.upcomingSpeedLimits?.lookaheadDistanceM,
                            "publication_stage" to "state_selection"))
                        val cameraLocality = synchronized(trafficSignStateLock) { cameraTownLocality.insideCity }
                        copy(
                        speedLimitKmh = if (publishSpeed) effectiveSpeed else speedLimitKmh,
                        speedLimitDisplayText = if (publishSpeed) effectiveDisplayText else speedLimitDisplayText,
                        isUnlimitedSpeedLimitActive = if (publishSpeed) unlimitedActive else isUnlimitedSpeedLimitActive,
                        effectiveSpeedLimitSource = if (publishSpeed) committedEvaluation.effective.source else effectiveSpeedLimitSource,
                        effectiveSpeedLimitReason = if (publishSpeed) committedEvaluation.effective.presentationReason else effectiveSpeedLimitReason,
                        cameraSpeedLimitEvidence = if (publishSpeed) committedEvaluation.effective.cameraEvidence else cameraSpeedLimitEvidence,
                        trafficSignFinalConfidence = if (!publishSpeed) trafficSignFinalConfidence else
                            committedEvaluation.activatedPassage?.finalConfidence ?: trafficSignFinalConfidence.takeIf { committedEvaluation.effective.cameraEvidence },
                        trafficSignAccumulatedSupport = if (!publishSpeed) trafficSignAccumulatedSupport else
                            committedEvaluation.activatedPassage?.finalAccumulatedSupport ?: trafficSignAccumulatedSupport.takeIf { committedEvaluation.effective.cameraEvidence },
                        trafficSignGeneration = this@ConsumerSessionController.trafficSignGeneration.get(),
                        limitWayId = result.wayId,
                        limitStreetName = result.streetName,
                        limitStreetBaseName = result.streetBaseName,
                        limitStreetRef = result.streetRef,
                        limitCityName = result.cityName,
                        limitCityPlaceName = result.cityPlaceName,
                        limitCityDistrictName = result.cityDistrictName,
                        lastLookupInsideCity = cameraLocality ?: result.insideCity,
                        lastLookupHighway = result.wayId?.let { result.highway },
                        bundleSpeedProvenance = result.bundleSpeedProvenance ?: DriveEvidencePresentation.mapProvenance(result.speedSource,result.wayId,result.travelDirection),
                        lastLookupCitySource = if (cameraLocality != null) CameraTownLocalityLatch.SOURCE else result.citySource ?: "n/a",
                        lastLookupQueryMs = result.queryTimeMs,
                        lastLookupCandidateCount = result.candidateCount,
                        lastLookupSpeedCandidateCount = result.speedCandidateCount,
                        lastLookupNearestCandidateM = result.nearestCandidateDistanceM,
                        lastLookupNearestSpeedCandidateM = result.nearestSpeedCandidateDistanceM,
                        activeBundleVersion = effectiveBundleVersion,
                        activeDBPath = effectiveDBPath,

                        tunnelModeState = if (result.isTunnelSegment) TunnelModeState.ACTIVE else TunnelModeState.INACTIVE,
                        isLowSpeedMatchingRuleActive = result.usedWalkingTurnSwitch,
                        gpsLogPath = gpsLogFile().absolutePath,
                        matchLogPath = matchLogFile().absolutePath,
                    )
                    }
                }
                mainHandler.post {
                    if (lookupToken.isLatestCommitted(token, gpsFixCount.toLong()) && lookupIsFresh()) {
                        maybeSpeakDrivingBanWarning()
                        maybeSpeakOverspeedWarning()
                    }
                }
                enqueueLookupLog(
                    status = SpeedReferenceRoadInput.lookupStatus(result.wayId, committedEvaluation.effective),
                    result = result,
                    matchContext = matchContext,
                    overrideSpeedKmh = effectiveSpeed,
                    effective = committedEvaluation.effective,
                )
                if (evaluation.invalidatedByCityContextTransition) {
                    appendRuntimeDiagnosticEvent(
                        event = "assertion_invalidated",
                        details = mapOf(
                            "reason" to "bundle_city_context_transition",
                            "baseSource" to baseLimit.source.wireValue,
                            "baseKmh" to baseLimit.resolution?.speedKmh,
                            "wayId" to result.wayId,
                        ),
                    )
                }
            } catch (error: Exception) {
                if (!lookupIsFresh()) return@lookup
                speedReference.context(null, null, emptySet(), "unknown", false)
                appendRuntimeDiagnosticEvent(
                    event = "lookup_error",
                    details = mapOf(
                        "dbPath" to effectiveDBPath,
                        "fixId" to gpsFixCount,
                        "errorClass" to error.javaClass.name,
                        "error" to (error.message ?: error.javaClass.simpleName),
                    ),
                )
                wayMatchTracker.noteGpsSignalLoss(horizontalAccuracyM = gpsHorizontalAccuracyM, gpsSignalBars = gpsSignalBars)
                postState {
                    if (lookupIsFresh() && upcomingEpoch == upcomingSpeedLimitEpoch) upcomingSpeedLimitTracker.hide()
                    if (!lookupIsFresh()) this else copy(
                        activeBundleVersion = effectiveBundleVersion,
                        activeDBPath = effectiveDBPath,

                        speedLimitKmh = null, speedLimitDisplayText = null, isUnlimitedSpeedLimitActive = false,
                        effectiveSpeedLimitSource = EffectiveSpeedLimitSource.NONE, cameraSpeedLimitEvidence = false,
                        driveStatus = "location_error",
                        lastError = error.message ?: error.javaClass.simpleName,
                        gpsLogPath = gpsLogFile().absolutePath,
                        matchLogPath = matchLogFile().absolutePath,
                    )
                }
                enqueueLookupLog(
                    status = "lookup_error",
                    result = null,
                    matchContext = wayMatchTracker.snapshotOrNull(),
                    errorText = error.message ?: error.javaClass.simpleName,
                )
            }
        }
    }

    private fun consumeCoarseLocation(location: Location) {
        tripJournal.location(location)
        if (!location.latitude.isFinite() || !location.longitude.isFinite()) {
            return
        }
        val accuracy = location.accuracy.toDouble().takeIf { it.isFinite() && it >= 0.0 }
        val sequence = ++coarseLocationSequence
        updateState {
            copy(
                coarseLatitude = location.latitude,
                coarseLongitude = location.longitude,
                coarseHorizontalAccuracyM = accuracy,
                coarseLocationSource = "wifi_network",
            )
        }
        if (lookupToken.isPaused()) return
        val token = lookupToken.snapshot()
        submitBackgroundTask {
            if (sequence != coarseLocationSequence || !lookupToken.isCurrent(token)) return@submitBackgroundTask
            var dbPath: String? = null
            val context = runCatching {
                if (!location.hasAccuracy() || !FirstLocationPackPolicy.acceptsFix(
                        location.latitude, location.longitude, location.accuracy.toDouble(),
                        location.time / 1000.0, clock.millis() / 1000.0)) return@runCatching null
                val route = bootstrapper.resolveLocalBundleRoutes(
                    location.latitude, location.longitude, fallbackDBPath = null,
                ).firstOrNull() ?: return@runCatching null
                dbPath = route.dbPath
                withLookupService(
                    dbPath = route.dbPath,
                    countryCode = route.countryCode,
                ) { lookup -> lookup.lookupCityContext(location.latitude, location.longitude) }
            }.onFailure { error ->
                appendRuntimeDiagnosticEvent(
                    event = "coarse_city_lookup_error",
                    details = mapOf(
                        "lat" to location.latitude,
                        "lon" to location.longitude,
                        "dbPath" to dbPath,
                        "error" to (error.message ?: error.javaClass.simpleName),
                    ),
                )
            }.getOrNull()
            postState {
                if (sequence != coarseLocationSequence || !lookupToken.isCurrent(token)) this else copy(
                    coarseCityName = context?.cityName,
                    coarseCityPlaceName = context?.cityPlaceName,
                    coarseCityDistrictName = context?.cityDistrictName,
                    coarseCitySource = context?.citySource ?: "n/a",
                )
            }
        }
    }

    private fun maybeSpeakOverspeedWarning() {
        if (visionDismissalWindow.evidence != null) return
        if (uiState.driveStatus != "running" || !uiState.audioAlertsEnabled || uiState.speedCaptureMode != SpeedCaptureModeState.IDLE || clock.millis() < confirmationToneUntilMs) {
            lastAnnouncedSpeechText = null
            return
        }
        val overspeedKmh = ConsumerMainScreenLogic.currentOverspeedKmh(uiState)
        val threshold = uiState.audioAlertThresholdKmh
        val notice = ConsumerMainScreenLogic.currentPenaltyNotice(uiState)
        if (threshold <= 0 || overspeedKmh < threshold || notice == null || (notice.drivingBanMonths ?: 0) > 0) {
            lastAnnouncedSpeechText = null
            return
        }
        val speechText = when (notice.severity) {
            PenaltySeverity.MONEY_ONLY -> notice.moneyFineEUR?.let { "$it ${uiState.activePenaltyRules.currencyCode}" } ?: notice.title
            PenaltySeverity.POINTS_AND_FINE -> "${notice.penaltyPoints ?: ""} ${ConsumerMainScreenLogic.secondaryMetricText(uiState)}"
        }
        val now = System.currentTimeMillis()
        val changedSignificantly = speechText != lastAnnouncedSpeechText
        if (!changedSignificantly && now - lastAudioFeedbackAtMs < 8_000L) {
            return
        }
        if (!isSpeechIdle()) return
        speakText(speechText)
        lastAudioFeedbackAtMs = now
        lastAnnouncedSpeechText = speechText
    }

    private fun maybeSpeakDrivingBanWarning() {
        if (visionDismissalWindow.evidence != null) return
        if (uiState.driveStatus != "running" || uiState.speedCaptureMode != SpeedCaptureModeState.IDLE) {
            wasDrivingBanWarningActive = false
            return
        }
        val notice = ConsumerMainScreenLogic.currentPenaltyNotice(uiState)
        val drivingBanMonths = notice?.drivingBanMonths ?: 0
        if (drivingBanMonths <= 0) {
            wasDrivingBanWarningActive = false
            return
        }
        val now = System.currentTimeMillis()
        val enteringWarning = !wasDrivingBanWarningActive
        if (!enteringWarning && now - lastDrivingBanWarningAtMs < DRIVING_BAN_WARNING_REMINDER_MS) {
            return
        }
        val speechText = if (drivingBanMonths == 1) {
            ConsumerRuntimeText.DRIVING_BAN_ONE.text()
        } else {
            ConsumerRuntimeText.DRIVING_BAN_MONTHS.text(drivingBanMonths)
        }
        runCatching {
            appContext.getSystemService(VibratorManager::class.java)?.defaultVibrator?.vibrate(
                VibrationEffect.createWaveform(longArrayOf(0, 120, 80, 120), -1),
            )
        }
        if (uiState.audioAlertsEnabled && isSpeechIdle() && clock.millis() >= confirmationToneUntilMs) {
            speakText(speechText)
        }
        wasDrivingBanWarningActive = true
        lastDrivingBanWarningAtMs = now
    }

    private fun ensureTextToSpeech() {
        if (textToSpeech != null) {
            return
        }
        textToSpeech = TextToSpeech(appContext) { status ->
            textToSpeechReady = status == TextToSpeech.SUCCESS
            if (textToSpeechReady) {
                textToSpeech?.language = Locale.forLanguageTag(speechLanguage.localeTag)
                textToSpeech?.setSpeechRate(0.9f)
                textToSpeech?.setOnUtteranceProgressListener(
                    object : UtteranceProgressListener() {
                        override fun onStart(utteranceId: String?) {
                            appendRuntimeDiagnosticEvent("speech_playback", mapOf("state" to "started", "utteranceId" to utteranceId))
                        }

                        override fun onDone(utteranceId: String?) = onSpeechFinished(utteranceId)

                        @Deprecated("Deprecated in Java")
                        override fun onError(utteranceId: String?) = onSpeechFinished(utteranceId, failed = true)

                        override fun onStop(utteranceId: String?, interrupted: Boolean) =
                            onSpeechFinished(utteranceId, interrupted = true)
                    },
                )
            }
        }
    }

    private fun onSpeechFinished(utteranceId: String?, interrupted: Boolean = false, failed: Boolean = false) {
        mainHandler.post {
            if (utteranceId == null) return@post
            appendRuntimeDiagnosticEvent("speech_playback", mapOf(
                "state" to if (failed) "failed" else if (interrupted) "interrupted" else "finished",
                "utteranceId" to utteranceId))
            speechPlaybackState.finish(utteranceId)
            if (!interrupted) currentSupplementaryText()?.let(::maybeSpeakSupplementaryText)
            if (!interrupted && utteranceId == speedCapturePromptUtteranceId && isAwaitingSpeedCapturePromptCompletion) {
                isAwaitingSpeedCapturePromptCompletion = false
                scheduleSpeedCaptureListeningStart()
            }
        }
    }

    private fun isSpeechIdle(): Boolean = speechPlaybackState.isIdle(textToSpeech?.isSpeaking == true)

    private fun stopSpeech() {
        speechPlaybackState.reset()
        textToSpeech?.stop()
    }

    private fun speakText(text: String) {
        // Numeric feedback can replace stale speech, but never either voice-capture flow.
        if (activeVisionDismissalSession != null || uiState.speedCaptureMode != SpeedCaptureModeState.IDLE) return
        ensureTextToSpeech()
        if (!textToSpeechReady) return
        val synthesizer = textToSpeech ?: return
        synthesizer.language = Locale.forLanguageTag(speechLanguage.localeTag)
        val utteranceId = "youspeed-${UUID.randomUUID()}"
        speechPlaybackState.begin(utteranceId, secondary = false)
        if (synthesizer.speak(text, TextToSpeech.QUEUE_FLUSH, null, utteranceId) == TextToSpeech.ERROR) {
            speechPlaybackState.finish(utteranceId)
        }
    }

    private fun speakSecondaryTrafficSign(text: String, locale: Locale, supplementaryKey: String? = null): Boolean {
        if (!textToSpeechReady || !isSpeechIdle() || uiState.speedCaptureMode != SpeedCaptureModeState.IDLE ||
            visionDismissalWindow.evidence != null || activeVisionDismissalSession != null) return false
        val synthesizer = textToSpeech ?: return false
        // A missing installed voice must not silently read a localized phrase in the wrong language.
        if (synthesizer.setLanguage(locale) < TextToSpeech.LANG_AVAILABLE) return false
        val utteranceId = "secondary-sign-${UUID.randomUUID()}"
        speechPlaybackState.begin(utteranceId, secondary = true, supplementaryKey = supplementaryKey)
        // The lane is empty. QUEUE_FLUSH is defensive; secondary signs are never enqueued.
        if (synthesizer.speak(text, TextToSpeech.QUEUE_FLUSH, null, utteranceId) == TextToSpeech.ERROR) {
            speechPlaybackState.finish(utteranceId)
            return false
        }
        return true
    }

    private fun prepareSpeedCaptureRecognizerAndMaybeStart() {
        if (!UserCorrectionAvailability.enabled) return
        updateState {
            copy(
                speedCaptureMode = SpeedCaptureModeState.PREPARING,
                speedCaptureTranscript = "",
                localObservationStatus = ConsumerRuntimeText.SPEECH_PREPARING.text(),
            )
        }
        if (uiState.germanSpeechModelState != GermanSpeechModelState.READY) {
            shouldResumeSpeedCaptureAfterSpeechModelReady = true
            ensureGermanSpeechModelPrepared(force = true, userInitiated = true)
            return
        }
        if (bundledVoskModel == null) {
            showSpeedCaptureFailure(reason = ConsumerRuntimeText.SPEECH_NOT_READY.text())
            return
        }
        startSpeedCaptureListening()
    }

    private fun startSpeedCapturePromptSpeech() {
        ensureTextToSpeech()
        updateState {
            copy(
                speedCaptureMode = SpeedCaptureModeState.SPEAKING_PROMPT,
                speedCaptureTranscript = "",
                localObservationStatus = SpeedCaptureSpeech.profileFor(speechLanguage).language.promptStatusText,
            )
        }
        if (!textToSpeechReady) {
            scheduleSpeedCaptureListeningStart()
            return
        }
        stopSpeech()
        isAwaitingSpeedCapturePromptCompletion = true
        speedCapturePromptUtteranceId = "speed-capture-prompt-${UUID.randomUUID()}"
        speechPlaybackState.begin(requireNotNull(speedCapturePromptUtteranceId), secondary = false)
        mainHandler.removeCallbacks(speedCapturePromptFallbackRunnable)
        mainHandler.postDelayed(speedCapturePromptFallbackRunnable, SpeedCaptureSpeech.promptFallbackDelayMs)
        textToSpeech?.language = Locale.forLanguageTag(speechLanguage.localeTag)
        textToSpeech?.speak(
            SpeedCaptureSpeech.profileFor(speechLanguage).language.promptText,
            TextToSpeech.QUEUE_FLUSH,
            null,
            speedCapturePromptUtteranceId,
        )
    }

    private fun scheduleSpeedCaptureListeningStart() {
        mainHandler.removeCallbacks(speedCapturePromptFallbackRunnable)
        mainHandler.removeCallbacks(speedCaptureListeningStartRunnable)
        mainHandler.postDelayed(speedCaptureListeningStartRunnable, SpeedCaptureSpeech.startDelayMs)
    }

    private fun startSpeedCaptureListening() {
        if (!UserCorrectionAvailability.enabled) return
        if (isSpeedCaptureResolved || uiState.speedCaptureMode !in setOf(
                SpeedCaptureModeState.PREPARING, SpeedCaptureModeState.SPEAKING_PROMPT,
            )) {
            return
        }
        val model = bundledVoskModel ?: return showSpeedCaptureFailure(reason = ConsumerRuntimeText.SPEECH_NOT_LOADED.text())
        stopSpeech() // Includes a prompt whose completion callback was lost before the fallback.
        stopActiveSpeedCaptureRecognition(clearStatus = false)
        isSpeedCaptureResolved = false
        updateState {
            copy(
                speedCaptureMode = SpeedCaptureModeState.LISTENING,
                speedCaptureTranscript = "",
                localObservationStatus = SpeedCaptureSpeech.profileFor(speechLanguage).language.listeningStatus,
            )
        }
        val session = runCatching {
            VoskSpeedCaptureSession(model, SpeedCaptureSpeech.profileFor(speechLanguage).voskGrammarJson)
        }.getOrElse {
            showSpeedCaptureFailure(reason = ConsumerRuntimeText.SPEECH_INIT_FAILED.text(it.message ?: it.javaClass.simpleName))
            return
        }
        activeVoskSpeedCaptureSession = session
        val started = runCatching {
            session.start(
                timeoutMs = SpeedCaptureSpeech.listeningWindowMs + SpeedCaptureSpeech.timeoutPaddingMs,
                listener = object : VoskSpeedCaptureSession.Listener {
                    // Closed sessions can still have callbacks queued on the main thread.
                    private fun ownsListeningWindow() = activeVoskSpeedCaptureSession === session &&
                        uiState.speedCaptureMode == SpeedCaptureModeState.LISTENING && !isSpeedCaptureResolved

                    override fun onPartialTranscript(transcript: String) {
                        if (ownsListeningWindow() && transcript.isNotBlank()) {
                            updateState { copy(speedCaptureTranscript = transcript) }
                        }
                    }

                    override fun onCompleted(transcripts: List<String>, source: String) {
                        if (!ownsListeningWindow()) return
                        finishSpeedCaptureListening(source = source, transcripts = transcripts)
                    }

                    override fun onError(message: String) {
                        if (!ownsListeningWindow()) return
                        showSpeedCaptureFailure(reason = ConsumerRuntimeText.SPEECH_FAILED.text(message))
                    }
                },
            )
        }.getOrElse {
            showSpeedCaptureFailure(reason = ConsumerRuntimeText.SPEECH_START_FAILED.text(it.message ?: it.javaClass.simpleName))
            return
        }
        if (!started) {
            showSpeedCaptureFailure(reason = ConsumerRuntimeText.SPEECH_ALREADY_ACTIVE.text())
        }
    }

    private fun finishSpeedCaptureListening(@Suppress("UNUSED_PARAMETER") source: String, transcripts: List<String> = emptyList()) {
        if (isSpeedCaptureResolved || uiState.speedCaptureMode != SpeedCaptureModeState.LISTENING) {
            return
        }
        isSpeedCaptureResolved = true
        updateState { copy(speedCaptureMode = SpeedCaptureModeState.EVALUATING) }
        stopActiveSpeedCaptureRecognition(clearStatus = false)
        val candidates = transcripts
            .map(String::trim)
            .filter(String::isNotEmpty)
            .distinct()
        if (candidates.isEmpty()) {
            cancelSpeedCapture(reason = null)
            return
        }
        val selection = candidates.firstNotNullOfOrNull { transcript ->
            SpeedCaptureSpeech.resolveSelection(transcript, speechLanguage)
        }
        if (selection != null) {
            persistSpeedCaptureSelection(selection)
            return
        }
        cancelSpeedCapture(reason = null)
    }

    private fun stopActiveSpeedCaptureRecognition(clearStatus: Boolean) {
        mainHandler.removeCallbacks(speedCapturePromptFallbackRunnable)
        mainHandler.removeCallbacks(speedCaptureListeningStartRunnable)
        val session = activeVoskSpeedCaptureSession
        activeVoskSpeedCaptureSession = null
        runCatching { session?.close() }
        if (clearStatus) {
            updateState { copy(localObservationStatus = "") }
        }
    }

    private fun showSpeedCaptureFailure(reason: String?) {
        stopActiveSpeedCaptureRecognition(clearStatus = false)
        stopSpeech()
        resetSpeedCaptureTransientState()
        if (!reason.isNullOrBlank()) {
            host?.showTransientMessage(reason)
        }
        updateState {
            copy(
                speedCaptureMode = SpeedCaptureModeState.IDLE,
                speedCaptureTranscript = "",
            )
        }
    }

    private fun resetSpeedCaptureTransientState() {
        mainHandler.removeCallbacks(speedCapturePromptFallbackRunnable)
        mainHandler.removeCallbacks(speedCaptureListeningStartRunnable)
        isAwaitingSpeedCapturePromptCompletion = false
        isSpeedCaptureResolved = false
        shouldResumeSpeedCaptureAfterSpeechModelReady = false
        speedCapturePromptUtteranceId = null
    }

    private fun ensureGermanSpeechModelPrepared(
        force: Boolean,
        userInitiated: Boolean,
    ) {
        if (!UserCorrectionAvailability.enabled) {
            if (isStartupWaitingForSpeechModel) finishStartupAfterSpeechModelReady()
            return
        }
        if (isDisposed.get()) {
            return
        }
        if (isGermanSpeechModelCheckInFlight) {
            return
        }
        if (!force && uiState.germanSpeechModelState == GermanSpeechModelState.READY) {
            return
        }
        isGermanSpeechModelCheckInFlight = true
        setGermanSpeechModelState(
            state = GermanSpeechModelState.DOWNLOADING,
            status = ConsumerRuntimeText.SPEECH_MODEL_PREPARING.text(),
            updateCaptureStatus = userInitiated || uiState.speedCaptureMode == SpeedCaptureModeState.PREPARING,
        )
        val submitted = submitBackgroundTask {
            runCatching { bundledVoskModelStore.prepareModel(speechLanguage.modelAssetPath) }
                .onSuccess { handle ->
                    replaceBundledVoskModel(handle)
                    markGermanSpeechModelReady(ConsumerRuntimeText.SPEECH_MODEL_READY.text())
                    if (shouldResumeSpeedCaptureAfterSpeechModelReady) {
                        mainHandler.post { continuePendingSpeedCaptureIfPossible() }
                    }
                }
                .onFailure { error ->
                    val message = ConsumerRuntimeText.SPEECH_MODEL_PREPARATION_FAILED.text(error.message ?: error.javaClass.simpleName)
                    isGermanSpeechModelCheckInFlight = false
                    setGermanSpeechModelState(
                        state = GermanSpeechModelState.UNAVAILABLE,
                        status = message,
                        updateCaptureStatus = userInitiated || shouldResumeSpeedCaptureAfterSpeechModelReady,
                    )
                    if (isStartupWaitingForSpeechModel) {
                        failStartupForSpeechModel(message)
                    } else if (userInitiated || uiState.speedCaptureMode != SpeedCaptureModeState.IDLE) {
                        mainHandler.post {
                            showSpeedCaptureFailure(reason = message)
                        }
                    }
                }
        }
        if (!submitted) {
            isGermanSpeechModelCheckInFlight = false
        }
    }

    private fun markGermanSpeechModelReady(status: String) {
        isGermanSpeechModelCheckInFlight = false
        setGermanSpeechModelState(
            state = GermanSpeechModelState.READY,
            status = status,
            updateCaptureStatus = false,
        )
        if (isStartupWaitingForSpeechModel) {
            finishStartupAfterSpeechModelReady()
        }
    }

    private fun continuePendingSpeedCaptureIfPossible() {
        if (!shouldResumeSpeedCaptureAfterSpeechModelReady) {
            return
        }
        stopSpeech()
        if (!hasMicrophonePermission()) {
            updateState {
                copy(
                    speedCaptureMode = SpeedCaptureModeState.REQUESTING_MIC_PERMISSION,
                    speedCaptureTranscript = "",
                    localObservationStatus = ConsumerRuntimeText.MIC_PERMISSION_REQUESTED.text(),
                )
            }
            host?.requestMicrophonePermission()
            return
        }
        shouldResumeSpeedCaptureAfterSpeechModelReady = false
        prepareSpeedCaptureRecognizerAndMaybeStart()
    }

    private fun setGermanSpeechModelState(
        state: GermanSpeechModelState,
        status: String,
        updateCaptureStatus: Boolean = false,
    ) {
        postState {
            copy(
                germanSpeechModelState = state,
                germanSpeechModelStatus = status,
                startupProgress = if (startupDataState == StartupDataState.LOADING && isStartupWaitingForSpeechModel) {
                    startupProgressForSpeechModelState(state)
                } else {
                    startupProgress
                },
                startupDetail = if (startupDataState == StartupDataState.LOADING && isStartupWaitingForSpeechModel) {
                    status
                } else {
                    startupDetail
                },
                localObservationStatus = if (updateCaptureStatus && speedCaptureMode != SpeedCaptureModeState.IDLE) {
                    status
                } else {
                    localObservationStatus
                },
            )
        }
    }

    private fun finishStartupAfterSpeechModelReady() {
        val prepared = pendingStartupData ?: return
        pendingStartupData = null
        isStartupWaitingForSpeechModel = false
        postState {
            copy(
                startupDataState = StartupDataState.READY,
                startupProgress = 1.0,
                startupDetail = prepared.startupDetail,
                onboardingCompleted = preferences.getBoolean(OnboardingPolicy.COMPLETED_KEY, false),
                activeBundleVersion = prepared.activeBundleVersion,
                activeDBPath = prepared.activeDBPath,

                syncStatus = prepared.syncStatus,
                localObservations = prepared.localObservations,
                driveStatus = "stopped",
                speedCaptureMode = SpeedCaptureModeState.IDLE,
                speedCaptureTranscript = "",
                localObservationStatus = "",
                lastError = "",
            )
        }
    }

    private fun failStartupForSpeechModel(message: String) {
        pendingStartupData = null
        isStartupWaitingForSpeechModel = false
        isGermanSpeechModelCheckInFlight = false
        postState {
            copy(
                startupDataState = StartupDataState.FAILED,
                startupProgress = 1.0,
                startupDetail = ConsumerRuntimeText.SPEECH_PREPARATION_FAILED.text(),
                speedCaptureMode = SpeedCaptureModeState.IDLE,
                speedCaptureTranscript = "",
                localObservationStatus = "",
                lastError = message,
            )
        }
    }

    private fun startupProgressForSpeechModelState(state: GermanSpeechModelState): Double {
        return when (state) {
            GermanSpeechModelState.CHECKING -> 0.70
            GermanSpeechModelState.DOWNLOADING -> 0.82
            GermanSpeechModelState.PENDING -> 0.78
            GermanSpeechModelState.READY -> 1.0
            GermanSpeechModelState.UNAVAILABLE -> 1.0
        }
    }

    private fun replaceBundledVoskModel(handle: BundledVoskModelHandle) {
        val previousModel = bundledVoskModel
        bundledVoskModel = handle.model
        bundledVoskModelPath = handle.modelPath
        if (previousModel != null && previousModel !== handle.model) {
            runCatching { previousModel.close() }
        }
    }

    private fun closeBundledVoskModel() {
        val model = bundledVoskModel
        bundledVoskModel = null
        bundledVoskModelPath = null
        if (model != null) {
            runCatching { model.close() }
        }
    }

    private fun playSpeedCaptureConfirmationTone() {
        if (activeVisionDismissalSession != null) return
        confirmationToneUntilMs = clock.millis() + 1000
        val tone = confirmationToneGenerator ?: ToneGenerator(AudioManager.STREAM_NOTIFICATION, 75).also {
            confirmationToneGenerator = it
        }
        runCatching { tone.startTone(ToneGenerator.TONE_PROP_BEEP2, 140) }
    }

    private fun activateLocalSpeedCorrectionIfPossible(selection: SpeedCaptureSelection, observation: LocalObservation) {
        val wayId = observation.wayId?.trim().orEmpty()
        if (wayId.isEmpty()) {
            activeLocalSpeedCorrection = null
            return
        }
        activeLocalSpeedCorrection = ActiveLocalSpeedCorrection(
            wayId = wayId,
            maxspeedValue = selection.value,
            numericSpeedKmh = observation.newSpeedKmh,
            roadIdentity = latestTrafficSignContext?.roadIdentity,
            direction = latestTrafficSignContext?.travelDirection ?: TrafficSignTravelDirection.UNKNOWN,
            observationId = observation.id,
            startedAt = clock.instant(),
        )
        immediateTrafficSignOverride = null
        trafficSignResolver.clear()
    }

    private fun applyActiveLocalSpeedCorrectionIfNeeded(result: SpeedLookupResult, location: Location): String? {
        return applyActiveLocalSpeedCorrectionIfNeeded(result,location,null)
    }
    private fun applyActiveLocalSpeedCorrectionIfNeeded(result: SpeedLookupResult, location: Location,onScopeConfirmed:((Long)->Unit)?): String? {
        val referenceDirection = SpeedReferenceRoadInput.direction(result.travelDirection,
            location.speed.toDouble().takeIf { location.hasSpeed() },
            location.bearing.toDouble().takeIf { location.hasBearing() },
            location.bearingAccuracyDegrees.toDouble().takeIf { location.hasBearingAccuracy() },
            location.accuracy.toDouble().takeIf { location.hasAccuracy() }, location.time, clock.millis())
        val referenceGeneration = speedReference.output()?.generation
        val selected=trafficSignBaseLimit(null,null,result,activeMapCountryCode ?: "ZZZ").resolution
        val selectedDistance=result.candidateTraces.firstOrNull {it.isSelected && it.wayId==result.wayId}?.distanceM
        val bundleFix=selectedDistance?.let {distance ->
            SpeedReferenceBundleFix(location.time/1000.0,(clock.millis()-location.time)/1000.0,
                if(location.hasAccuracy()) location.accuracy.toDouble() else Double.NaN,distance,
                selected?.referenceValue()!=null)
        }
        speedReference.context(result.wayId, DrivingRoadIdentity.key(result.streetRef, result.streetBaseName, result.highway),
            result.sourceRelationIds.map { it.toString() }.toSet(), referenceDirection.name.lowercase(Locale.US), result.wayId != null,bundleFix)
        if (speedReference.output()?.generation != referenceGeneration &&
            speedReference.lastEventReason in setOf("direction_reversal", "road_relation_exit")) {
            synchronized(trafficSignStateLock) {
                trafficSignResolver.clear(); immediateTrafficSignOverride = null
                conditionalCameraTracks.values.forEach { it.retired = true }
                latestTrafficSignContext = null; latestTrafficSignMatchedPosition = null
                val generation=trafficSignGeneration.incrementAndGet(isDriving && isTrafficSignRecognitionRuntimeEnabled())
                onScopeConfirmed?.invoke(generation)
                resetTrafficSignTraversalLocked()
            }
        }
        val value = speedReference.voice()
        if (value == null) { activeLocalSpeedCorrection = null; return null }
        return when (value.kind) { "numeric" -> value.kmh?.toString(); "walk" -> "walk"; "unlimited" -> "none"; else -> null }
    }

    private fun trafficSignBaseLimit(
        localOverrideValue: String?,
        localCorrectionId: String?,
        result: SpeedLookupResult,
        countryCode: String,
        staleSpeedLimitKmh: Int? = null,
        isUserCorrection: Boolean = false,
    ): TrafficSignBaseLimit {
        val localResolution = resolvedLimitForCanonicalValue(localOverrideValue)
        if (localResolution != null) {
            return TrafficSignBaseLimit(
                resolution = localResolution,
                source = EffectiveSpeedLimitSource.LOCAL_CORRECTION,
                reason = "local_correction:${localCorrectionId ?: "session"}",
                isUserCorrection = isUserCorrection,
            )
        }
        val bundleResolution = when {
            staleSpeedLimitKmh != null ->
                TrafficSignResolvedLimit(TrafficSignResolvedLimitKind.NUMERIC, staleSpeedLimitKmh)
            result.isUnlimitedSpeedLimit &&
                normalizedCountryCode(countryCode) == "DEU" &&
                (result.speedSource == DerivedSpeedSource.EXPLICIT_UNLIMITED_TAG ||
                    result.conditionalRuleContext != null ||
                    (result.citySource == CameraTownLocalityLatch.SOURCE && result.insideCity == false && result.highway == "motorway") ||
                    result.bundleSpeedProvenance?.kind in setOf("inventory_sign", "inventory_town_context", "inventory_reset_context")) ->
                TrafficSignResolvedLimit(TrafficSignResolvedLimitKind.UNLIMITED)
            result.speedLimitKmh != null ->
                TrafficSignResolvedLimit(TrafficSignResolvedLimitKind.NUMERIC, result.speedLimitKmh)
            else -> null
        }
        return TrafficSignBaseLimit(
            resolution = bundleResolution,
            source = when {
                bundleResolution == null -> EffectiveSpeedLimitSource.NONE
                staleSpeedLimitKmh != null -> EffectiveSpeedLimitSource.STALE_BUNDLE
                else -> EffectiveSpeedLimitSource.BUNDLE
            },
            reason = when {
                bundleResolution == null -> "bundle_no_limit"
                staleSpeedLimitKmh != null -> "stale_bundle_geometry_gap"
                else -> "bundle"
            },
        )
    }

    private fun applyInventorySigns(result: SpeedLookupResult, location: Location, dbPath: String,
                                    version: String, sha256: String?, country: String?, heading: Double?): SpeedLookupResult {
        var nodePassage:Pair<InventorySignFix,InventorySignDecision>?=null
        return runCatching {
            val lookupStartedAtNanos = System.nanoTime()
            val identity = "$dbPath|$version|${sha256.orEmpty()}"
            if (inventorySignDatabaseIdentity != identity) {
                inventorySignDatabase?.close()
                inventorySignRuntime.finish(clock.instant())
                inventorySignDatabase = InventorySignDatabase(dbPath)
                inventorySignDatabaseIdentity = identity
            }
            val direction = when (result.travelDirection) {
                TrafficSignTravelDirection.FORWARD -> 1; TrafficSignTravelDirection.REVERSE -> -1; else -> 0
            }
            val snapshot = inventorySignDatabase?.read(location.latitude, location.longitude, result.wayId, direction, trafficSignDisplayCatalog, country) ?: InventorySignSnapshot()
            val inventoryFix = InventorySignFix(location.latitude, location.longitude,
                Instant.ofEpochMilli(location.time), if (location.hasAccuracy()) location.accuracy.toDouble() else Double.NaN,
                result.wayId, direction, result.matchedWayStable, sha256 ?: version, heading,
                location.bearingAccuracyDegrees.toDouble().takeIf { location.hasBearingAccuracy() }, sha256, version)
            val decision = inventorySignRuntime.evaluate(snapshot, inventoryFix, clock.instant(),
                isTrafficSignRecognitionRuntimeEnabled(), uiState.trafficSignCameraRuntimeState == TrafficSignCameraRuntimeState.ACTIVE)
            nodePassage=inventoryFix to decision
            inventorySignRuntime.takePersistenceFailure()?.let {
                appendRuntimeDiagnosticEvent("inventory_sign_log_error", mapOf("reason" to it.message, "pending_retry" to true))
            }
            inventoryCaptureSignIds = decision.captureSignIds
            decision.primaryEndEncounter?.pictogram(trafficSignDisplayCatalog)?.let { sign ->
                showTrafficSignEndOverlay(trafficSignGeneration.get(), trafficSignDriveSessionId, sign)
            }
            val lookupCompletedAt = clock.instant()
            val queryMs = (System.nanoTime() - lookupStartedAtNanos) / 1_000_000.0
            postState {
                if (inventorySignDatabaseIdentity != identity || !inventorySignRuntime.isCurrentSecondary(decision.display?.id,decision.displayTriggeredAt)) this else {
                if (decision.displayChanged) appendRuntimeDiagnosticEvent("inventory_secondary_selection", mapOf(
                    "sign_id" to decision.display?.id, "source_id" to decision.display?.sourceId,
                    "sign_code" to decision.display?.code, "trigger_fix_at" to decision.displayTriggeredAt?.toString(),
                    "lookup_completed_at" to lookupCompletedAt.toString(), "ui_published_at" to clock.instant().toString(),
                    "fix_age_ms" to (clock.millis() - location.time), "query_ms" to queryMs,
                    "candidate_count" to snapshot.signs.size, "publication_stage" to "state_selection"))
                if (decision.displayChanged) appendRuntimeDiagnosticEvent("inventory_secondary_face",mapOf(
                    "sign_id" to decision.display?.id, "source_heading_deg" to decision.display?.sourceTravelHeading,
                    "heading_deg" to heading, "heading_accuracy_deg" to location.bearingAccuracyDegrees.toDouble().takeIf { location.hasBearingAccuracy() },
                    "reason" to decision.displayChangeReason,
                    "face_relation" to decision.display?.secondaryFaceRelation(inventoryFix)))
                val presentationId = decision.display?.let { "inventory:${it.id}:${decision.displayTriggeredAt}" }
                if (presentationId != inventorySignPresentationId) {
                    scheduleInventorySecondaryExpiry(decision.display, decision.displayTriggeredAt, presentationId)
                }
                copy(inventorySignPictogram = decision.display?.pictogram(trafficSignDisplayCatalog), inventorySignParameterText = decision.display?.parameterText, inventorySignCode = decision.display?.code,
                    inventorySignSourceId = decision.display?.sourceId,
                    inventorySignPresentationId = presentationId,
                    lastTrafficSignPictogram = if (decision.displayChanged && presentationId != null) null else lastTrafficSignPictogram)
                }
            }
            val rule = decision.speedRule
            if (rule == null) {
                val latchedInside = decision.insideCityContext
                val masksPriorPosted = decision.masksPostedFallback(result.wayId)
                if (latchedInside != null || masksPriorPosted) {
                    val inside = latchedInside ?: result.insideCity
                    val explicit = decision.permitsPostedFallback(result.wayId) &&
                        result.speedSource in setOf(DerivedSpeedSource.EXPLICIT_TAG, DerivedSpeedSource.EXPLICIT_UNLIMITED_TAG)
                    val speed = if (explicit) result.speedLimitKmh else inside?.let { isInside -> TrafficSignRoadDefaultPolicy.speedKmh(country, null,
                        result.highway.takeUnless { isInside }, isInside) }
                    return@runCatching result.copy(insideCity = inside, citySource = if (latchedInside != null) "settlement:inventory:high" else result.citySource,
                        speedSource = if (explicit) result.speedSource else DerivedSpeedSource.HIGHWAY_CLASS,
                        speedLimitKmh = speed, isUnlimitedSpeedLimit = if (explicit) result.isUnlimitedSpeedLimit else
                            inside == false && result.highway == "motorway" && PenaltyCountryCodes.alpha2(country) == "DE",
                        inventoryBoundaryEvent = decision.boundary, inventoryBoundarySignId = decision.boundarySignId, inventoryBoundaryAction = decision.boundaryAction)
                        .copy(bundleSpeedProvenance = if (explicit) DriveEvidencePresentation.mapProvenance(result.speedSource,result.wayId,result.travelDirection)
                            else DriveEvidencePresentation.inventoryProvenance(if (masksPriorPosted && decision.resetContextSign != null) "inventory_reset_context" else "inventory_town_context",
                                if (masksPriorPosted && decision.resetContextSign != null) decision.resetContextSign else decision.cityContextSign))
                }
                return@runCatching result.copy(inventoryBoundaryEvent = decision.boundary, inventoryBoundarySignId = decision.boundarySignId, inventoryBoundaryAction = decision.boundaryAction,
                    bundleSpeedProvenance = DriveEvidencePresentation.mapProvenance(result.speedSource,result.wayId,result.travelDirection))
            }
            val roadOffer = InventorySignRoadOffer.from(rule, result.insideCity, result.highway, country)
            result.copy(speedLimitKmh = roadOffer.speedKmh,
                isUnlimitedSpeedLimit = roadOffer.unlimited,
                insideCity = roadOffer.insideCity,
                citySource = if (rule.insideCity != null) "settlement:inventory:high" else result.citySource,
                speedSource = if (rule.speedKmh != null) DerivedSpeedSource.EXPLICIT_TAG else DerivedSpeedSource.HIGHWAY_CLASS,
                bundleSpeedProvenance = DriveEvidencePresentation.inventoryProvenance(
                    if (rule.speedKmh != null) "inventory_sign" else if (rule.sign.kind == "settlement_boundary") "inventory_town_context" else "inventory_reset_context", rule.sign, rule),
                inventoryBoundaryEvent = decision.boundary, inventoryBoundarySignId = decision.boundarySignId, inventoryBoundaryAction = decision.boundaryAction)
        }.getOrElse {
            inventoryCaptureSignIds = emptyList()
            appendRuntimeDiagnosticEvent("inventory_sign_error", mapOf("reason" to it.message))
            result
        }.let { inventoryResult ->
            nodePassage?.let { (fix,decision) ->
                val resultWithEnd = inventoryResult.copy(inventoryEndPictogram = decision.resetContextSign
                    ?.takeIf { decision.boundary == "applicable_end" && it.id == decision.boundarySignId }
                    ?.pictogram(trafficSignDisplayCatalog))
                inventorySignDatabase?.applyNodeAmendments(resultWithEnd,fix,decision,country,clock.millis()) ?: resultWithEnd
            }?:inventoryResult
        }
    }

    private fun applyCameraTownLocality(result: SpeedLookupResult, location: Location, countryCode: String?): SpeedLookupResult =
        synchronized(trafficSignStateLock) {
            var contextual = result
            if (result.inventoryBoundaryEvent in setOf("city_entry", "city_exit") &&
                !cameraTownLocality.supersedeByPhysicalBoundary(Instant.ofEpochMilli(location.time))) {
                // Consume an old duplicate once; retrying it with a later GPS
                // timestamp cannot turn it into a newer physical passage.
                inventorySignRuntime.acknowledgeBoundary(result.inventoryBoundarySignId)
                contextual = result.copy(inventoryBoundaryEvent = null, inventoryBoundarySignId = null)
            }
            cameraTownLocality.applying(contextual, countryCode, speedRegulationRegions?.region(location.latitude, location.longitude))
        }

    private fun speedLimitFallbackAfterEnd(action: TrafficSignAction): TrafficSignResolvedLimit? {
        if (latestTrafficSignBase.source == EffectiveSpeedLimitSource.STALE_BUNDLE) return null
        val context = latestTrafficSignContext?.takeIf { it.matchedWayStable } ?: return null
        val country = countryPackSelection.activeCountry ?: activeMapCountryCode
        val highway = latestTrafficSignMapFix?.geometry?.roadClass.takeUnless { action.kind == TrafficSignActionKind.CITY_ENTRY }
        val region = context.latitude?.let { lat -> context.longitude?.let { lon -> speedRegulationRegions?.region(lat, lon) } }
        val inside = when (action.kind) {
            TrafficSignActionKind.CITY_ENTRY -> true
            TrafficSignActionKind.CITY_EXIT -> false
            else -> latestTrafficSignInsideCity?.takeIf {
                latestTrafficSignCitySource?.startsWith("settlement:") == true &&
                    (latestTrafficSignCitySource?.endsWith(":high") == true || (PenaltyCountryCodes.alpha2(country) == "FR" && latestTrafficSignCitySource?.endsWith(":low") == true))
            }
        }
        if (highway == "motorway" && PenaltyCountryCodes.alpha2(country) == "DE")
            return TrafficSignResolvedLimit(TrafficSignResolvedLimitKind.UNLIMITED)
        return TrafficSignRoadDefaultPolicy.speedKmh(country, region, highway, inside)?.let {
            TrafficSignResolvedLimit(TrafficSignResolvedLimitKind.NUMERIC, it)
        }
    }

    private fun resolvedLimitForCanonicalValue(value: String?): TrafficSignResolvedLimit? = when (
        val normalized = value?.trim()?.lowercase(Locale.US)
    ) {
        null, "" -> null
        "walk" -> TrafficSignResolvedLimit(TrafficSignResolvedLimitKind.WALK)
        "none" -> TrafficSignResolvedLimit(TrafficSignResolvedLimitKind.UNLIMITED)
        else -> normalized.toIntOrNull()?.takeIf { it > 0 }?.let {
            TrafficSignResolvedLimit(TrafficSignResolvedLimitKind.NUMERIC, it)
        }
    }

    private fun evaluateTrafficSignSources(
        expectedLookupToken: Long,
        lookupSequence: Long,
        expectedGeneration: Long,
        position: TrafficSignPositionSample,
        result: SpeedLookupResult,
        location: Location,
        base: TrafficSignBaseLimit,
        bundleVersion: String,
        bundleSha256: String?,
        bundleDbPath: String,
        countryCode: String,
        localCorrectionRevision: String?,
        headingDegrees: Double?,
        matchedFixCount: Int,
    ): TrafficSignEvaluationOutcome? = lookupToken.commitIfCurrent(expectedLookupToken, lookupSequence) {
        synchronized(trafficSignStateLock) {
        if (trafficSignGeneration.get() != expectedGeneration ||
            !TrafficSignRoadContextFreshness.accepts(position, latestTrafficSignPosition, clock.millis())
        ) return@synchronized null
        var (evaluationGeneration, writePermitActive) = trafficSignGeneration.snapshot()
        var effectiveBase = base
        val settlementTransition = trafficSignCityEntryTracker.observeTransition(
            insideCity = result.insideCity,
            citySource = result.citySource,
            position = position,
            revision = "bundle:$bundleVersion|path:$bundleDbPath|sha:${bundleSha256?.trim()?.lowercase(Locale.US).orEmpty()}",
        )
        val acceptedInventoryBoundary = result.inventoryBoundaryEvent in setOf("city_entry", "city_exit") &&
            cameraTownLocality.supersedeByPhysicalBoundary(Instant.ofEpochMilli(location.time))
        val cityTransition = when {
            acceptedInventoryBoundary && result.inventoryBoundaryEvent == "city_entry" -> TrafficSignBundleContextTransition.ENTERED_CITY
            acceptedInventoryBoundary && result.inventoryBoundaryEvent == "city_exit" -> TrafficSignBundleContextTransition.EXITED_CITY
            cameraTownLocality.insideCity != null -> TrafficSignBundleContextTransition.NONE
            else -> when (result.inventoryBoundaryEvent) {
            "city_entry" -> TrafficSignBundleContextTransition.ENTERED_CITY
            "city_exit" -> TrafficSignBundleContextTransition.EXITED_CITY
            "applicable_end" -> TrafficSignBundleContextTransition.NONE
            else -> settlementTransition
            }
        }
        val inventoryCancellation = result.inventoryBoundaryEvent == "applicable_end"
        if (cityTransition != TrafficSignBundleContextTransition.NONE) {
            speedReference.boundary(if (cityTransition == TrafficSignBundleContextTransition.ENTERED_CITY) "city_entry" else "city_exit")
            activeLocalSpeedCorrection = null
            effectiveBase = trafficSignBaseLimit(null, null, result, countryCode)
            evaluationGeneration = trafficSignGeneration.incrementAndGet(writePermitActive)
            trafficSignResolver.clear()
            immediateTrafficSignOverride = null
            latestTrafficSignContext = null
            latestCollectionPhoneRoadMatch = null
            latestTrafficSignMatchedPosition = null
            latestResolverLocation = null
            latestTrafficSignDirection = TrafficSignTravelDirection.UNKNOWN
            resetTrafficSignTraversalLocked()
            inventorySignRuntime.acknowledgeBoundary(result.inventoryBoundarySignId)
        }
        if (inventoryCancellation && cityTransition == TrafficSignBundleContextTransition.NONE) {
            // The accepted bundle end removes the same typed layers as a camera end;
            // it supplies no camera frame or new camera assertion. Enclosing zones survive.
            activeLocalSpeedCorrection = null
            effectiveBase = trafficSignBaseLimit(null, null, result, countryCode)
            val application = trafficSignResolver.applyInventoryEnd(
                result.inventoryBoundaryAction ?: TrafficSignAction(TrafficSignActionKind.MAXIMUM_SPEED_END),
                result.inventoryBoundarySignId.orEmpty(), effectiveBase,
            )
            if (application.applied) {
                speedReference.boundary("applicable_end")
                val sign = result.inventoryEndPictogram
                    ?: result.inventoryBoundaryAction?.let { trafficSignDisplayCatalog.endSign(it, null) }
                showTrafficSignEndOverlay(evaluationGeneration, trafficSignDriveSessionId, sign)
            }
            immediateTrafficSignOverride = null
            inventorySignRuntime.acknowledgeBoundary(result.inventoryBoundarySignId)
        }
        latestTrafficSignInsideCity = cameraTownLocality.insideCity ?: result.insideCity
        latestTrafficSignCitySource = if (cameraTownLocality.insideCity != null) CameraTownLocalityLatch.SOURCE else result.citySource
        val tsrEnabledForEvaluation = cameraTSRDaylightAllowed && writePermitActive && uiState.trafficSignRecognitionEnabled && isDriving
        val previousContext = latestTrafficSignContext
        val previousWayId = normalizeTrafficSignWayId(previousContext?.wayId)
        val reversed = previousWayId != null &&
            previousWayId == normalizeTrafficSignWayId(result.wayId) &&
            previousContext?.travelDirection != TrafficSignTravelDirection.UNKNOWN &&
            result.travelDirection != TrafficSignTravelDirection.UNKNOWN &&
            previousContext?.travelDirection != result.travelDirection
        val bundleRevision = "bundle:$bundleVersion"
        val bundleChanged = previousContext != null &&
            (previousContext.sourceSignature.bundleRevision != bundleRevision ||
                previousContext.bundleSha256 != bundleSha256)
        if (reversed || bundleChanged) {
            resetTrafficSignTraversalLocked()
            if (bundleChanged) {
                trafficSignResolver.clear()
                immediateTrafficSignOverride = null
            }
        }
        val traversal = trafficSignTraversalTracker.update(
            wayId = result.wayId,
            direction = result.travelDirection,
            continuityAvailable = result.routeRelationContinuityAvailable,
            continuityGroups = result.routeRelationGroupIds,
            roadIdentity = DrivingRoadIdentity.key(result.streetRef, result.streetBaseName, result.highway),
        )
        trafficSignTraversalEpoch = traversal.epoch
        val currentWayId = normalizeTrafficSignWayId(result.wayId)
        val matchedWayStable = matchedFixCount >= 1 && (
            (currentWayId != null && currentWayId == previousWayId) || traversal.continuouslyRelated
        )
        val context = TrafficSignDetectionContext(
            wayId = result.wayId,
            latitude = location.latitude,
            longitude = location.longitude,
            headingDegrees = headingDegrees ?: 0.0,
            travelDirection = result.travelDirection,
            sourceSignature = TrafficSignRuntimeSourceSignature(
                osmRevision = "$bundleRevision|way:${result.wayId ?: "none"}|maxspeed:${result.speedLimitKmh ?: "none"}",
                localCorrectionRevision = localCorrectionRevision,
            ),
            bundleSha256 = bundleSha256,
            countryCode = normalizedCountryCode(countryCode) ?: "DEU",
            routeRelationGroupIds = result.routeRelationGroupIds.toSet(),
            sourceRelationIds = result.sourceRelationIds.toSet(),
            continuityCapable = result.routeRelationContinuityAvailable,
            traversalEpoch = trafficSignTraversalEpoch,
            matchedWayStable = matchedWayStable,
            roadIdentity = DrivingRoadIdentity.key(result.streetRef, result.streetBaseName, result.highway),
            speedMetersPerSecond = location.speed.toDouble().takeIf { location.hasSpeed() && it.isFinite() && it >= 0.0 }
                ?: (uiState.currentSpeedKmh / 3.6).coerceAtLeast(0.0),
        )
        val distance = latestResolverLocation?.distanceTo(location)?.toDouble()?.takeIf { it.isFinite() && it >= 0.0 } ?: 0.0
        latestResolverLocation = Location(location)
        latestTrafficSignMapFix = result.applicabilityGeometry?.let {
            TSRMapFix(it, location.time.toDouble(), location.accuracy.toDouble().takeIf { location.hasAccuracy() },
                headingDegrees, if (android.os.Build.VERSION.SDK_INT >= 26 && location.hasBearingAccuracy()) location.bearingAccuracyDegrees.toDouble() else null,
                matchedWayStable)
        }
        latestCollectionPhoneRoadMatch = SignCollectionPhoneRoadMatch.capture(
            result.wayId, bundleVersion, bundleSha256, Instant.ofEpochMilli(position.timestampMs),
            result.travelDirection.wireValue, matchedWayStable)
        latestTrafficSignContext = context
        latestTrafficSignMatchedPosition = position
        latestTrafficSignBase = effectiveBase
        latestTrafficSignDirection = result.travelDirection
        updateTrafficSignRoadContextDebugStateLocked(context)
        val bundleOnly = trafficSignBaseLimit(null, null, result, countryCode)
        val evaluatedRule=result.conditionalRuleContext?.takeIf {result.bundleSpeedProvenance?.kind?.startsWith("inventory") != true}
        val evaluation = evaluatedRule?.evaluate(clock.millis())
        updateBundledSpeedReference("$bundleVersion:${result.wayId ?: "none"}",
            if (result.wayId == null) null else bundleOnly.resolution?.referenceValue(), evaluatedRule, evaluation)
        conditionalClockContext = evaluatedRule?.let { rule ->
            result.wayId?.let { way -> ConditionalClockContext(rule, way, bundleDbPath, evaluationGeneration,
                evaluation) }
        }
        conditionalClockMinute = Math.floorDiv(clock.millis(), 60_000L)
        val effective = if (tsrEnabledForEvaluation || trafficSignResolver.activeAssertion() != null) {
            trafficSignResolver.reconcile(
                match = TrafficSignRoadMatch(
                    context = context.takeIf { !it.wayId.isNullOrBlank() },
                    matchedAtUtc = clock.instant(),
                    distanceFromPreviousM = distance,
                    stabilized = matchedWayStable,
                    traversalReversed = reversed,
                ),
                base = effectiveBase,
            )
        } else {
            trafficSignResolver.clear()
            immediateTrafficSignOverride = null
            effectiveBase.effective()
        }
            offerCameraReference(effective)
            reevaluateConditionalCamera()
            val outcome = TrafficSignEvaluationOutcome(
                effective = speedReference.output()?.effective() ?: EffectiveSpeedLimit(null, EffectiveSpeedLimitSource.NONE, "invalid_reference_policy"),
                // Capture one-shot outputs in the same lookup-token critical
                // section as resolver mutation. Persistence receives this
                // frozen outcome and runs outside both state locks.
                activatedPassage = trafficSignResolver.takeNewlyActivatedEvent(),
                persistablePassage = trafficSignResolver.takeNewlyPersistableEvent(),
                generation = evaluationGeneration,
                revision = trafficSignStateRevision.incrementAndGet(),
                tsrWasEnabled = tsrEnabledForEvaluation,
                invalidatedByCityContextTransition = cityTransition != TrafficSignBundleContextTransition.NONE,
            )
            outcome.persistablePassage?.let { passage ->
                submitBackgroundTask {
                    persistFinalizedTrafficSignPassage(
                        event = passage,
                        resolvedLimit = outcome.effective.resolution
                            ?.takeIf { outcome.activatedPassage?.finalizedEventId == passage.finalizedEventId }
                            ?: passage.resolution,
                    )
                }
            }
            outcome
        }
    }

    private fun resetTrafficSignTraversalLocked() {
        trafficSignTraversalTracker.reset()
        trafficSignTraversalEpoch = trafficSignTraversalTracker.epoch
    }

    private fun updateTrafficSignRoadContextDebugStateLocked(context: TrafficSignDetectionContext) {
        val invalid = !context.isValidForTrafficSignDebugging()
        if (uiState.trafficSignDebugRoadContextInvalid != invalid) {
            updateState { copy(trafficSignDebugRoadContextInvalid = invalid) }
        }
    }

    private fun normalizeTrafficSignWayId(raw: String?): String? = raw
        ?.trim()
        ?.takeIf { it.isNotEmpty() }
        ?.let { value ->
            value.toLongOrNull()?.toString()
                ?: value.toDoubleOrNull()
                    ?.takeIf { it.isFinite() && it % 1.0 == 0.0 }
                    ?.toLong()
                    ?.toString()
                ?: value
        }

    private fun hasLocationPermission(): Boolean {
        val fine = appContext.checkSelfPermission(android.Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
        val coarse = appContext.checkSelfPermission(android.Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED
        return fine || coarse
    }

    private fun hasFineLocationPermission(): Boolean {
        return appContext.checkSelfPermission(android.Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
    }

    private fun hasMicrophonePermission(): Boolean {
        return appContext.checkSelfPermission(android.Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
    }

    private fun hasCameraPermission(): Boolean {
        return appContext.checkSelfPermission(android.Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED
    }

    private fun resolveLookupCountryCode(
        dbPath: String,
        preferredCountryCode: String? = null,
    ): String? {
        return normalizedCountryCode(preferredCountryCode)
            ?: normalizedCountryCode(uiState.activePenaltyRules.countryCode)
            ?: inferCountryCodeFromDBPath(dbPath)
    }

    private fun <T> withLookupService(
        dbPath: String,
        countryCode: String?,
        matcherProfile: MatcherDebugProfile = uiState.matcherDebugProfile,
        block: (V3SpeedLimitLookup) -> T,
    ): T {
        check(!isDisposed.get()) { "Controller is disposed" }
        val key = LookupConnectionKey(dbPath,
            normalizedCountryCode(countryCode) ?: inferCountryCodeFromDBPath(dbPath), matcherProfile)
        return lookupResources.withReader(key, block)
    }

    private fun replaceLookupService(
        dbPath: String?,
        preferredCountryCode: String? = null,
        matcherProfile: MatcherDebugProfile = uiState.matcherDebugProfile,
        reason: String = "unspecified",
    ) {
        // A successful sync/delete may replace bytes at the same path. Always
        // discard every cached reader, including inactive routing candidates.
        lookupResources.invalidateAll()
        if (dbPath.isNullOrBlank() || isDisposed.get()) return
        runCatching {
            withLookupService(dbPath, resolveLookupCountryCode(dbPath, preferredCountryCode), matcherProfile) { }
        }.onFailure {
            appendRuntimeDiagnosticEvent("lookup_service_open_failed", mapOf(
                "reason" to reason, "dbPath" to dbPath,
                "errorClass" to it.javaClass.name, "error" to (it.message ?: it.javaClass.simpleName)))
        }
        logLookupResources(reason)
    }

    private fun closeLookupService(reason: String = "unspecified") {
        // Terminal close prevents a racing, already submitted location task
        // from reopening a reader after disposal has released the handles.
        lookupResources.close()
        logLookupResources(reason)
    }

    private fun logLookupResources(reason: String) {
        val stats = lookupResources.stats()
        appendRuntimeDiagnosticEvent("lookup_resources", mapOf(
            "reason" to reason, "opens" to stats.opens, "hits" to stats.hits,
            "evictions" to stats.evictions, "invalidations" to stats.invalidations,
            "liveConnections" to stats.liveConnections))
    }

    private fun bootstrapBundledSeedIfNeeded() {
        val active = bootstrapper.activeState()
        if (active?.dbPath?.isNotBlank() == true && File(active.dbPath).exists() && active.bundleVersion != "seed") {
            return
        }
        val assetName = BUNDLED_SEED_ASSET_NAME
        val bundledAssetSha = assetReader.openOrNull(assetName)?.use { input -> sha256Hex(input) } ?: return
        val seedDir = File(rootDir, "bundles/seed")
        if (!seedDir.exists()) {
            seedDir.mkdirs()
        }
        val seedFile = File(seedDir, BUNDLED_SEED_DB_FILE_NAME)
        val previousBundledAssetSha = preferences.getString(KEY_BUNDLED_SEED_ASSET_SHA256, null)
        val previousSeedBytes = seedFile.takeIf { it.exists() }?.length()
        val shouldRefreshSeed = !seedFile.exists() ||
            seedFile.length() == 0L ||
            previousBundledAssetSha != bundledAssetSha
        if (shouldRefreshSeed) {
            val tempSeedFile = File(seedDir, "$BUNDLED_SEED_DB_FILE_NAME.tmp")
            assetReader.openOrNull(assetName)?.use { input ->
                InflaterInputStream(BufferedInputStream(input)).use { inflater ->
                    FileOutputStream(tempSeedFile).use { output ->
                        inflater.copyTo(output)
                    }
                }
            } ?: return
            if (seedFile.exists()) {
                seedFile.delete()
            }
            if (!tempSeedFile.renameTo(seedFile)) {
                tempSeedFile.copyTo(seedFile, overwrite = true)
                tempSeedFile.delete()
            }
            preferences.edit().putString(KEY_BUNDLED_SEED_ASSET_SHA256, bundledAssetSha).apply()
            appendRuntimeDiagnosticEvent(
                event = "seed_refreshed",
                details = mapOf(
                    "assetName" to assetName,
                    "assetSha256" to bundledAssetSha,
                    "previousAssetSha256" to previousBundledAssetSha,
                    "previousDbBytes" to previousSeedBytes,
                    "dbPath" to seedFile.absolutePath,
                ),
            )
        }
        val seedState = ActiveBundleState(
            region = "karlsruhe-regbez",
            countryCode = "DEU",
            bundleVersion = "seed",
            dbFileName = seedFile.name,
            dbPath = seedFile.absolutePath,
            dbSha256 = sha256Hex(seedFile),
            dbBytes = seedFile.length(),
            manifestUrl = "asset://$assetName",
            activatedAtUTC = clock.instant().toString(),
        )
        File(rootDir, "active_bundle.json").writeText(ContractJson.encodeActiveBundleState(seedState))
        if (shouldRefreshSeed || active?.dbSha256 != seedState.dbSha256 || active.dbPath != seedState.dbPath) {
            appendRuntimeDiagnosticEvent(
                event = "seed_activated",
                details = mapOf(
                    "dbPath" to seedState.dbPath,
                    "dbSha256" to seedState.dbSha256,
                    "dbBytes" to seedState.dbBytes,
                    "bundleVersion" to seedState.bundleVersion,
                    "assetSha256" to bundledAssetSha,
                ),
            )
        }
    }

    private fun resolveLocalSpeedOverrides(observations: List<LocalObservation>): Map<String, Int> {
        val resolved = linkedMapOf<String, Int>()
        observations.sortedBy { it.modality == LocalObservationModality.COMPUTER_VISION }.forEach { observation ->
            val wayId = observation.wayId?.trim().orEmpty()
            if (observation.state == LocalObservationState.DISCARDED) {
                return@forEach
            }
            val speed = observation.newSpeedKmh ?: observation.newSpeedValue?.toIntOrNull()
            if (wayId.isNotEmpty() && speed != null && speed > 0 && wayId !in resolved) {
                resolved[wayId] = speed
            }
        }
        return resolved
    }

    private fun resolveLocalSpeedOverrideValues(observations: List<LocalObservation>): Map<String, String> {
        val resolved = linkedMapOf<String, String>()
        observations.sortedBy { it.modality == LocalObservationModality.COMPUTER_VISION }.forEach { observation ->
            val wayId = observation.wayId?.trim().orEmpty()
            val maxspeedValue = observation.newSpeedValue?.trim().orEmpty()
            if (observation.state == LocalObservationState.DISCARDED) {
                return@forEach
            }
            if (wayId.isNotEmpty() && maxspeedValue.isNotEmpty() && wayId !in resolved) {
                resolved[wayId] = maxspeedValue
            }
        }
        return resolved
    }

    private fun speedLimitDisplayTextForValue(maxspeedValue: String?): String? {
        return when (maxspeedValue?.trim()?.lowercase(Locale.US)) {
            "walk" -> "Schritt"
            else -> null
        }
    }

    private fun ensureDrivingLogsExist() {
        debugLogPersistence.write {
            prepareDrivingLogFiles(gpsLogFile(), matchLogFile())
            ensureRuntimeDiagnosticsLogExists()
        }
    }

    private fun gpsLogFile(): File = File(rootDir, "logs/gps_fix_log.csv")

    private fun matchLogFile(): File = File(rootDir, "logs/drive_match_log.ndjson")

    private fun runtimeDiagnosticsLogFile(): File = File(rootDir, "logs/runtime_diagnostics.ndjson")

    private fun ensureRuntimeDiagnosticsLogExists() {
        debugLogPersistence.write {
            runtimeDiagnosticsLogFile().parentFile?.mkdirs()
            if (!runtimeDiagnosticsLogFile().exists()) {
                runtimeDiagnosticsLogFile().writeText("")
            }
        }
    }

    private fun installCrashObserverIfNeeded() {
        synchronized(ConsumerSessionController::class.java) {
            crashLogTarget = CrashLogTarget(runtimeDiagnosticsLogFile(), debugLogPersistence)
            if (crashObserverInstalled) {
                return
            }
            val previousHandler = Thread.getDefaultUncaughtExceptionHandler()
            Thread.setDefaultUncaughtExceptionHandler { thread, throwable ->
                crashLogTarget?.let { target -> appendRuntimeDiagnosticEvent(
                    file = target.file,
                    persistence = target.persistence,
                    timestamp = Instant.now(),
                    event = "uncaught_exception",
                    details = mapOf(
                        "pid" to Process.myPid(),
                        "thread" to thread.name,
                        "errorClass" to throwable.javaClass.name,
                        "error" to (throwable.message ?: throwable.javaClass.simpleName),
                        "stacktrace" to throwable.stackTraceToString().take(12000),
                    ),
                )
                }
                previousHandler?.uncaughtException(thread, throwable)
            }
            crashObserverInstalled = true
        }
    }

    private fun appendRuntimeDiagnosticEvent(
        event: String,
        details: Map<String, Any?> = emptyMap(),
    ) {
        if (diagnosticJournalPolicy.retainInJournal(event, details)) tripJournal.tsr(event, details)
        val ticket = debugLogPersistence.ticket() ?: return
        val timestamp = clock.instant()
        val snapshot = details.toMap()
        // Never make inference, GPS or the UI wait for logging. The bounded
        // queue drops older pending diagnostics if storage cannot keep up.
        diagnosticsExecutor.execute {
            debugLogPersistence.write(ticket) {
                appendRuntimeDiagnosticEvent(runtimeDiagnosticsLogFile(), timestamp, event, snapshot, debugLogPersistence)
            }
        }
    }

    private fun appendGpsFixRow(
        fixId: Int,
        location: Location,
        speedKmh: Double,
        status: String,
        result: SpeedLookupResult?,
        overrideSpeedKmh: Int? = null,
        errorText: String? = null,
    ) {
        val row = listOf(
            fixId.toString(),
            Instant.ofEpochMilli(location.time).toString(),
            String.format(Locale.US, "%.7f", location.latitude),
            String.format(Locale.US, "%.7f", location.longitude),
            String.format(Locale.US, "%.2f", speedKmh),
            String.format(Locale.US, "%.2f", location.accuracy.toDouble()),
            if (location.hasVerticalAccuracy()) String.format(Locale.US, "%.2f", location.verticalAccuracyMeters.toDouble()) else "",
            if (location.hasBearing()) String.format(Locale.US, "%.2f", location.bearing.toDouble()) else "",
            status,
            result?.wayId.orEmpty(),
            result?.streetName.orEmpty(),
            result?.cityName.orEmpty(),
            result?.insideCity?.let { if (it) "1" else "0" }.orEmpty(),
            result?.citySource.orEmpty(),
            overrideSpeedKmh?.toString().orEmpty(),
            String.format(Locale.US, "%.3f", result?.queryTimeMs ?: 0.0),
            (result?.candidateCount ?: 0).toString(),
            (result?.speedCandidateCount ?: 0).toString(),
            result?.nearestCandidateDistanceM?.let { String.format(Locale.US, "%.2f", it) }.orEmpty(),
            result?.nearestSpeedCandidateDistanceM?.let { String.format(Locale.US, "%.2f", it) }.orEmpty(),
            errorText.orEmpty(),
        )
        gpsLogFile().appendText(row.joinToString(",") { csvEscape(it) } + "\n")
    }

    private fun appendMatchLogEntry(
        fixId: Int,
        location: Location,
        speedKmh: Double,
        status: String,
        result: SpeedLookupResult?,
        matchContext: WayMatchContext?,
        gpsSignalBars: Int,
        overrideSpeedKmh: Int? = null,
        errorText: String? = null,
        effective: EffectiveSpeedLimit? = null,
    ) {
        val timestampUtc = Instant.ofEpochMilli(location.time).toString()
        val horizontalAccM = location.accuracy.toDouble().takeIf { it >= 0.0 } ?: 0.0
        val verticalAccM = if (location.hasVerticalAccuracy()) location.verticalAccuracyMeters.toDouble() else 0.0
        val courseDeg = if (location.hasBearing()) location.bearing.toDouble() else -1.0
        val tunnelModeState = when {
            result?.isTunnelSegment == true || matchContext?.isInTunnelMode == true -> "active"
            else -> "inactive"
        }

        val entry = JSONObject().apply {
            put("fixID", fixId)
            put("timestampUTC", timestampUtc)
            put("lat", location.latitude)
            put("lon", location.longitude)
            put("speedKmh", speedKmh)
            put("horizontalAccM", horizontalAccM)
            put("verticalAccM", verticalAccM)
            put("courseDeg", courseDeg)
            put("gpsSignalBars", gpsSignalBars)
            put("status", status)
            effective?.let {
                put("effectiveSpeedLimitSource", it.source.wireValue)
                put("effectiveSpeedLimitReason", it.presentationReason)
                put("effectiveSpeedLimitKind", it.resolution?.kind?.name?.lowercase(Locale.US) ?: "unknown")
                put("effectiveSpeedLimitCurrent", !it.source.isStale && it.source != EffectiveSpeedLimitSource.NONE)
            }
            overrideSpeedKmh?.let { put("speedLimitOverrideKmh", it) }
            put("tunnelModeState", tunnelModeState)
            result?.let { put("result", buildRichMatchResultJson(it, matchContext, horizontalAccM)) }
            errorText?.let { put("error", it) }

            // Preserve the old Android flat schema for existing tooling.
            put("timestamp_utc", timestampUtc)
            put("speed_kmh", speedKmh)
            put("gps_signal_bars", gpsSignalBars)
            result?.wayId?.let { put("way_id", it) }
            result?.streetName?.let { put("street_name", it) }
            result?.cityName?.let { put("city_name", it) }
            result?.insideCity?.let { put("inside_city", it) }
            result?.citySource?.let { put("city_source", it) }
            overrideSpeedKmh?.let { put("speed_limit_kmh", it) }
            result?.queryTimeMs?.let { put("query_ms", it) }
            result?.candidateCount?.let { put("candidate_count", it) }
            result?.speedCandidateCount?.let { put("speed_candidate_count", it) }
            result?.nearestCandidateDistanceM?.let { put("nearest_candidate_m", it) }
            result?.nearestSpeedCandidateDistanceM?.let { put("nearest_speed_candidate_m", it) }
        }

        matchLogFile().appendText(entry.toString() + "\n")
    }

    private fun buildRichMatchResultJson(
        result: SpeedLookupResult,
        matchContext: WayMatchContext?,
        horizontalAccM: Double,
    ): JSONObject {
        val selectedTrace = result.candidateTraces.firstOrNull { it.isSelected }
        return JSONObject().apply {
            result.speedLimitKmh?.let { put("speedLimitKmh", it) }
            put("isUnlimitedSpeedLimit", result.isUnlimitedSpeedLimit)
            put("speedSource", result.speedSource.name.lowercase(Locale.US))
            (result.bundleSpeedProvenance ?: DriveEvidencePresentation.mapProvenance(result.speedSource,result.wayId,result.travelDirection))?.let { origin ->
                put("bundleSpeedProvenance", JSONObject().apply {
                    put("kind",origin.kind); origin.sourceId?.let { put("source_id",it) }; origin.signId?.let { put("sign_id",it) }
                    origin.ruleId?.let { put("rule_id",it) }; origin.signCode?.let { put("sign_code",it) }
                    origin.snapshotSha256?.let { put("snapshot_sha256",it) }; origin.wayId?.let { put("way_id",it) }
                    origin.direction?.let { put("direction",it) }
                })
            }
            put("travelDirection", result.travelDirection.name.lowercase(Locale.US))
            put("sourceRelationIDs", JSONArray(result.sourceRelationIds.toList()))
            put("routeRelationGroupIDs", JSONArray(result.routeRelationGroupIds.toList()))
            put("matchedWayStable", result.matchedWayStable)
            put("matchedFixCount", matchContext?.matchedFixCount ?: 0)
            matchContext?.preferredWayId?.let { put("preferredWayID", it) }
            result.wayId?.let { put("wayID", it) }
            result.highway?.let { put("highway", it) }
            selectedTrace?.service?.let { put("service", it) }
            selectedTrace?.tunnel?.let { put("tunnel", it) }
            put("isTunnelSegment", result.isTunnelSegment)
            result.streetName?.let { put("streetName", it) }
            result.streetBaseName?.let { put("streetBaseName", it) }
            result.streetRef?.let { put("streetRef", it) }
            result.matchedEndpointProximityM?.let { put("matchedEndpointProximityM", it) }
            result.cityName?.let { put("cityName", it) }
            result.insideCity?.let { put("insideCity", it) }
            result.citySource?.let { put("citySource", it) }
            put("cityResolveMs", 0.0)
            put("cityCandidateBoundaries", 0)
            put("cityContainingBoundaries", 0)
            put("cityPlaceCandidates", 0)
            put("queryTimeMs", result.queryTimeMs)
            put("lookupStageMs", JSONObject(result.lookupStageMs))
            put("candidateCount", result.candidateCount)
            put("speedCandidateCount", result.speedCandidateCount)
            result.nearestCandidateDistanceM?.let { put("nearestCandidateDistanceM", it) }
            result.nearestSpeedCandidateDistanceM?.let { put("nearestSpeedCandidateDistanceM", it) }
            put("nearbyTunnelCandidateWayIDs", jsonStringArray(result.nearbyTunnelCandidateWayIds.sorted()))
            put("nearbyTunnelCandidateRefs", jsonStringArray(result.nearbyTunnelCandidateRefs.sorted()))
            put("usedMiniHMM", result.usedMiniHMM)
            put("miniHMMCandidateCount", result.miniHMMCandidateCount)
            put("matchHypotheses", JSONArray().apply {
                result.matchHypotheses.forEach { put(buildHypothesisJson(it)) }
            })
            put("candidateTraces", JSONArray().apply {
                result.candidateTraces.forEach { put(buildCandidateTraceJson(it)) }
            })
            val selectionTrace = if (result.selectionTrace.isNotEmpty()) {
                buildSelectionTraceJson(result.selectionTrace)
            } else {
                buildFallbackSelectionTraceJson(matchContext, result, horizontalAccM)
            }
            put("selectionTrace", selectionTrace)
            result.activeCorridorState?.let { put("activeCorridorState", buildCorridorStateJson(it)) }
        }
    }

    private fun buildHypothesisJson(hypothesis: WayMatchHypothesis): JSONObject {
        return JSONObject().apply {
            put("wayID", hypothesis.wayId)
            hypothesis.streetRef?.let { put("streetRef", it) }
            hypothesis.highway?.let { put("highway", it) }
            hypothesis.corridorState?.let { put("corridorState", it) }
            hypothesis.corridorKind?.let { put("corridorKind", it) }
            hypothesis.corridorId?.let { put("corridorID", it) }
            hypothesis.corridorSideNodeKey?.let { put("corridorSideNodeKey", it) }
            put("cumulativeCost", hypothesis.cumulativeCost)
            put("emissionScore", hypothesis.emissionScore)
            put("endpointProximityM", hypothesis.endpointProximityM)
            hypothesis.startLat?.let { put("startLat", it) }
            hypothesis.startLon?.let { put("startLon", it) }
            hypothesis.endLat?.let { put("endLat", it) }
            hypothesis.endLon?.let { put("endLon", it) }
            put("isTunnel", hypothesis.isTunnel)
        }
    }

    private fun buildCandidateTraceJson(trace: MatcherCandidateTrace): JSONObject {
        return JSONObject().apply {
            put("rank", trace.rank)
            trace.wayId?.let { put("wayID", it) }
            trace.streetName?.let { put("streetName", it) }
            trace.streetRef?.let { put("streetRef", it) }
            trace.highway?.let { put("highway", it) }
            trace.service?.let { put("service", it) }
            trace.tunnel?.let { put("tunnel", it) }
            put("distanceM", trace.distanceM)
            put("endpointProximityM", trace.endpointProximityM)
            put("score", trace.score)
            trace.geometryScore?.let { put("geometryScore", it) }
            put("portalEligible", trace.portalEligible)
            put("continuityClass", trace.continuityClass)
            put("tunnelSelectable", trace.tunnelSelectable)
            put("corridorSelectable", trace.corridorSelectable)
            put("isSelected", trace.isSelected)
        }
    }

    private fun buildSelectionTraceJson(traces: List<MatchSelectionTrace>): JSONArray {
        return JSONArray().apply {
            traces.forEach { trace ->
                put(selectionTraceStep(step = trace.step, detail = trace.detail))
            }
        }
    }

    private fun buildFallbackSelectionTraceJson(
        matchContext: WayMatchContext?,
        result: SpeedLookupResult,
        horizontalAccM: Double,
    ): JSONArray {
        val selectedTrace = result.candidateTraces.firstOrNull { it.isSelected }
        val accuracyText = String.format(Locale.US, "%.1f", horizontalAccM)
        return JSONArray().apply {
            put(
                selectionTraceStep(
                    step = "context",
                    detail = buildString {
                        append("preferred=").append(matchContext?.preferredWayId ?: "nil")
                        append(" tunnel_mode=").append(matchContext?.isInTunnelMode == true)
                        append(" gps_loss=").append(matchContext?.hadRecentGpsSignalLoss == true)
                        append(" tunnel_approach=").append(matchContext?.tunnelApproachFixCount ?: 0)
                        append(" corridor_approach=").append(matchContext?.approachCorridorFixCount ?: 0)
                        append(" match_streak=").append(matchContext?.matchedFixCount ?: 0)
                        append(" accuracy_m=").append(accuracyText)
                    },
                ),
            )
            if (selectedTrace != null) {
                put(
                    selectionTraceStep(
                        step = "heuristic",
                        detail = "selected ${result.wayId ?: "nil"} continuity=${selectedTrace.continuityClass}",
                    ),
                )
            }
            if (result.usedWalkingTurnSwitch) {
                put(
                    selectionTraceStep(
                        step = "walking_turn_switch",
                        detail = "selected ${result.wayId ?: "nil"} due to low-speed geometric switch",
                    ),
                )
            }
            put(
                selectionTraceStep(
                    step = "final",
                    detail = "selected ${result.wayId ?: "nil"} tunnel=${result.isTunnelSegment} corridor=${result.activeCorridorState?.kind ?: "none"}",
                ),
            )
        }
    }

    private fun selectionTraceStep(step: String, detail: String): JSONObject {
        return JSONObject().apply {
            put("step", step)
            put("detail", detail)
        }
    }

    private fun buildCorridorStateJson(state: CorridorMatchState): JSONObject {
        return JSONObject().apply {
            put("kind", state.kind)
            put("corridorID", state.corridorId)
            put("sideNodeKey", state.sideNodeKey)
            put("depthM", state.depthM)
            put("spanM", state.spanM)
            put("depthNodes", state.depthNodes)
            put("spanNodes", state.spanNodes)
        }
    }

    private fun jsonStringArray(values: Iterable<String>): JSONArray {
        return JSONArray().apply {
            values.forEach { put(it) }
        }
    }

    private fun csvEscape(value: String): String {
        if (value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r")) {
            return "\"${value.replace("\"", "\"\"")}\""
        }
        return value
    }

    private fun inferCountryCodeFromDBPath(dbPath: String?): String? {
        val fileName = File(dbPath ?: return null).name.uppercase(Locale.US)
        if (fileName.length < 3) {
            return null
        }
        val prefix = fileName.take(3)
        return prefix.takeIf { it.all(Char::isLetter) }?.let(::normalizedCountryCode)
    }

    private fun normalizedCountryCode(raw: String?): String? {
        return PenaltyCountryCodes.normalize(raw)
    }

    private fun sha256Hex(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        FileInputStream(file).use { input ->
            updateDigest(digest, input)
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    private fun sha256Hex(input: InputStream): String {
        val digest = MessageDigest.getInstance("SHA-256")
        updateDigest(digest, input)
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    private fun updateDigest(digest: MessageDigest, input: InputStream) {
        input.use {
            val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
            while (true) {
                val read = input.read(buffer)
                if (read < 0) {
                    break
                }
                digest.update(buffer, 0, read)
            }
        }
    }

    private fun normalizeOnboardingState(state: ConsumerUiState): ConsumerUiState {
        if (state.startupDataState != StartupDataState.READY || state.appScreenshotState != null) return state
        if (hasUsableOnboardingMap(state)) return state
        if (state.onboardingCompleted || state.onboardingStep != 0) {
            preferences.edit().putBoolean(OnboardingPolicy.COMPLETED_KEY, false).putInt(OnboardingPolicy.STEP_KEY, 0).apply()
        }
        return state.copy(onboardingCompleted = false, onboardingStep = 0)
    }

    private fun withUpcomingSpeedLimit(state: ConsumerUiState): ConsumerUiState {
        val previewAllowed = isDriving && applicationActive && !lookupToken.isPaused() &&
            !state.effectiveSpeedLimitSource.isStale && state.trafficSignPendingSpeedKmh == null &&
            !state.isTrafficSignEndOverlayVisible && !speedReference.contextPending() &&
            !ConsumerMainScreenLogic.isInSpeedCaptureMode(state)
        val camera = conditionalCameraPreview?.takeIf { it.first == conditionalOCRAuthorityScope() }?.second
        val evaluation = conditionalClockContext?.takeIf {
            it.path == state.activeDBPath && it.way == state.limitWayId && it.generation == trafficSignGeneration.get() &&
                latestTrafficSignContext?.matchedWayStable == true
        }?.evaluation
        val bundle = evaluation?.inactivePreview
        val active = evaluation?.takeIf {
            previewAllowed && state.effectiveSpeedLimitSource == EffectiveSpeedLimitSource.BUNDLE && !it.unresolved &&
                it.kmh == state.speedLimitKmh && it.unlimited == state.isUnlimitedSpeedLimitActive
        }?.activeRestrictionText?.let(ConditionalSpeedRules::localizedRestrictionText)
        if (state.activeConditionalRestrictionText != active) {
            appendRuntimeDiagnosticEvent("conditional_speed_presentation_v1", mapOf("schemaVersion" to 1,
                "way" to state.limitWayId, "source" to state.effectiveSpeedLimitSource.wireValue,
                "selectedKmh" to state.speedLimitKmh, "activeText" to active, "obscured" to !previewAllowed))
        }
        return state.copy(
            activeConditionalRestrictionText = active,
            inactiveSpeedLimitPreview = if (previewAllowed) listOfNotNull(camera, bundle)
                .firstOrNull { it.speedKmh != state.speedLimitKmh } else null,
            upcomingSpeedLimit = upcomingSpeedLimitTracker.presentation(state.speedLimitKmh, state.isUnlimitedSpeedLimitActive,
                previewAllowed && state.effectiveSpeedLimitSource != EffectiveSpeedLimitSource.NONE &&
                    state.speedLimitDisplayText == null && speedReference.output()?.current == true &&
                    state.activeDBPath == upcomingBundlePath && state.activeBundleVersion == upcomingBundleVersion, clock.millis()),
        )
    }

    private fun preserveLastKnownLimit(state: ConsumerUiState): ConsumerUiState {
        val runtimeState = state.copy(trafficSignRuntimeStatus = recognitionStatus(state), presentationForeground = applicationActive)
        if (!isDriving || state.appScreenshotState != null) return withUpcomingSpeedLimit(runtimeState)
        val reference = speedReference.output()?.effective()
            ?: EffectiveSpeedLimit(null, EffectiveSpeedLimitSource.NONE, "invalid_reference_policy")
        val resolution = reference.resolution
        return withUpcomingSpeedLimit(runtimeState.copy(speedLimitKmh = resolution?.speedKmh,
            speedLimitDisplayText = if (resolution?.kind == TrafficSignResolvedLimitKind.WALK) "Schritt" else null,
            isUnlimitedSpeedLimitActive = resolution?.kind == TrafficSignResolvedLimitKind.UNLIMITED,
            effectiveSpeedLimitSource = reference.source, effectiveSpeedLimitReason = reference.presentationReason,
            cameraSpeedLimitEvidence = reference.cameraEvidence))
    }

    private fun recognitionStatus(state: ConsumerUiState): TrafficSignRuntimeStatus = DriveEvidencePresentation.recognitionStatus(
        state.trafficSignRecognitionEnabled, cameraTSRDaylightAllowed,
        state.currentLatitude != null && state.currentLongitude != null,
        DriveRecorderPolicy.shouldRunRecognition(state.trafficSignRecognitionEnabled, state.trafficSignRecognitionIndependentEnabled,
            driveRecorderEnabled, isDriving, applicationActive), state.trafficSignCameraRuntimeState)

    internal fun recordUiComposition(slot: String, phase: String, identity: String, source: String?, code: String?, durationMs: Double? = null) {
        if (isDisposed.get() || uiState.appScreenshotState != null) return
        appendRuntimeDiagnosticEvent("sign_ui_composition", mapOf(
            "slot" to slot, "phase" to phase, "presentation_id" to identity, "source" to source, "code_or_value" to code,
            "foreground" to applicationActive, "duration_ms" to durationMs,
            "end_reason" to if (phase == "end") "composition_replaced_hidden_or_disposed" else null,
            "measurement" to "compose_lifecycle_not_compositor_paint"))
    }

    private fun updateState(transform: ConsumerUiState.() -> ConsumerUiState) {
        if (isDisposed.get()) {
            return
        }
        if (Looper.myLooper() != Looper.getMainLooper()) {
            postState(transform)
            return
        }
        synchronizeTrafficSignSpeechGeneration()
        uiState = normalizeOnboardingState(preserveLastKnownLimit(uiState.transform())).withCurrentTrafficSignDisplayGeneration(
            previousGeneration = uiState.trafficSignGeneration, currentGeneration = trafficSignGeneration.get(),
        )
        reconcileVisionDismissalListening()
        if (!isSyncingNow() && bundleDownloadQueue.ids.isNotEmpty()) mainHandler.post { startNextBundleDownload() }
    }

    private fun postState(transform: ConsumerUiState.() -> ConsumerUiState) {
        if (isDisposed.get()) {
            return
        }
        mainHandler.post {
            if (isDisposed.get()) {
                return@post
            }
            synchronizeTrafficSignSpeechGeneration()
            uiState = normalizeOnboardingState(preserveLastKnownLimit(uiState.transform())).withCurrentTrafficSignDisplayGeneration(
                previousGeneration = uiState.trafficSignGeneration, currentGeneration = trafficSignGeneration.get(),
            )
            reconcileVisionDismissalListening()
            if (!isSyncingNow() && bundleDownloadQueue.ids.isNotEmpty()) mainHandler.post { startNextBundleDownload() }
        }
    }

    private fun submitTrafficSignDeliveryTask(task: () -> Unit): Boolean {
        if (isDisposed.get() || trafficSignDeliveryExecutor.isShutdown) return false
        return try {
            trafficSignDeliveryExecutor.execute { if (!isDisposed.get()) task() }
            true
        } catch (_: RejectedExecutionException) {
            false
        }
    }

    private fun submitPanoramaxStorageTask(task: () -> Unit): Boolean {
        if (isDisposed.get()) return false
        return try {
            panoramaxStorageWorker.execute { if (!isDisposed.get()) task() }
            true
        } catch (_: RejectedExecutionException) {
            false
        }
    }

    private fun submitBackgroundTask(task: () -> Unit): Boolean {
        if (isDisposed.get() || executor.isShutdown || executor.isTerminated) {
            return false
        }
        return try {
            executor.execute {
                if (!isDisposed.get()) {
                    task()
                }
            }
            true
        } catch (_: RejectedExecutionException) {
            false
        }
    }

    companion object {
        private data class CrashLogTarget(val file: File, val persistence: DebugLogPersistence)
        @Volatile private var crashLogTarget: CrashLogTarget? = null
        @Volatile private var crashObserverInstalled = false
        private const val KEY_AUDIO_ALERT_THRESHOLD = "youspeed.audio_alert_threshold_kmh"
        private const val KEY_AUDIO_ALERTS_ENABLED = "youspeed.audio_alerts_enabled"
        private const val KEY_OTHER_TRAFFIC_SIGN_DISPLAY_ENABLED = "youspeed.other_traffic_sign_display_enabled"
        private const val KEY_TRAFFIC_SIGN_RECOGNITION_ENABLED = "youspeed.traffic_sign_recognition_enabled"
        private const val KEY_PANORAMAX_CAPTURE_ENABLED = "youspeed.panoramax_capture_enabled"
        private const val KEY_BUNDLED_SEED_ASSET_SHA256 = "youspeed.bundled_seed_asset_sha256"
        private val VERIFIED_SHA256 = Regex("^[a-f0-9]{64}$")
        private const val KEY_HIDE_WELCOME = "youspeed.hide_welcome_screen"
        private const val KEY_MANUAL_ORIENTATION = "youspeed.manual_orientation"
        private const val KEY_MATCHER_DEBUG_PROFILE = "youspeed.matcher_debug_profile"
        private const val KEY_MATCHER_DEBUG_PROFILE_FORCED_VERSION = "youspeed.matcher_debug_profile_forced_version"
        private const val DRIVING_BAN_WARNING_REMINDER_MS = 24_000L
        private const val BUNDLED_SEED_ASSET_NAME = "karlsruhe-regbez_speeds.sqlite.zlib"
        private const val BUNDLED_SEED_DB_FILE_NAME = "karlsruhe-regbez_speeds.sqlite"
        private const val DERIVED_SPEED_COMPUTATION_MAX_WINDOW_MS = 4_500L
        private const val DERIVED_SPEED_COMPUTATION_MIN_WINDOW_SECONDS = 2.0
        private const val LOW_SPEED_DERIVED_FALLBACK_THRESHOLD_KMH = 7.0
        private const val TRAFFIC_SIGN_INFERENCE_LOG_INTERVAL_MS = 1_000L
        private const val STALE_BUNDLE_SPEED_LIMIT_MAX_AGE_MS = 15_000L
        private const val STALE_BUNDLE_SPEED_LIMIT_MAX_DISTANCE_M = 150.0
        private const val GPS_LOG_HEADER = "fix_id,timestamp_utc,lat,lon,speed_kmh,hacc_m,vacc_m,bearing_deg,status,way_id,street_name,city_name,inside_city,city_source,speed_limit_kmh,query_ms,candidate_count,speed_candidate_count,nearest_candidate_m,nearest_speed_candidate_m,error\n"

        internal fun prepareDrivingLogFiles(gpsLogFile: File, matchLogFile: File) {
            gpsLogFile.parentFile?.mkdirs()
            if (!gpsLogFile.exists()) gpsLogFile.writeText(GPS_LOG_HEADER)
            matchLogFile.parentFile?.mkdirs()
            if (!matchLogFile.exists()) matchLogFile.writeText("")
        }

        internal fun resetDrivingLogFiles(gpsLogFile: File, matchLogFile: File) {
            gpsLogFile.parentFile?.mkdirs()
            gpsLogFile.writeText(GPS_LOG_HEADER)
            matchLogFile.parentFile?.mkdirs()
            matchLogFile.writeText("")
        }

        private fun appendRuntimeDiagnosticEvent(
            file: File,
            timestamp: Instant,
            event: String,
            details: Map<String, Any?>,
            persistence: DebugLogPersistence,
        ) {
            runCatching {
                persistence.write {
                    file.parentFile?.mkdirs()
                    val entry = JSONObject().apply {
                        put("timestampUTC", timestamp.toString())
                        put("event", event)
                        details.forEach { (key, value) ->
                            if (value != null) {
                                put(key, value)
                            }
                        }
                    }
                    file.appendText(entry.toString() + "\n")
                }
            }
        }


        private fun gpsSignalBars(horizontalAccuracyM: Double?): Int {
            val accuracy = horizontalAccuracyM ?: return 0
            if (!accuracy.isFinite() || accuracy < 0.0) {
                return 0
            }
            return when {
                accuracy < 8.0 -> 4
                accuracy < 15.0 -> 3
                accuracy < 30.0 -> 2
                accuracy < 60.0 -> 1
                else -> 0
            }
        }

        private fun lookupRadiusForHorizontalAccuracy(horizontalAccuracyM: Double): Double {
            if (!horizontalAccuracyM.isFinite() || horizontalAccuracyM < 0.0) {
                return 180.0
            }
            val radius = (horizontalAccuracyM * 3.0) + 20.0
            return radius.coerceIn(60.0, 600.0)
        }

        internal fun derivedSpeedKmh(
            distanceM: Double,
            elapsedSeconds: Double,
            accuracyAllowanceM: Double = 0.0,
        ): Double {
            if (!distanceM.isFinite() || distanceM <= 0.0 || !elapsedSeconds.isFinite() || elapsedSeconds <= 0.0) {
                return 0.0
            }
            val adjustedDistanceM = max(0.0, distanceM - max(0.0, accuracyAllowanceM))
            if (adjustedDistanceM <= 0.0) {
                return 0.0
            }
            return (adjustedDistanceM / elapsedSeconds) * 3.6
        }

        @Suppress("UNUSED_PARAMETER")
        internal fun filteredDisplaySpeedKmh(
            rawSpeedKmh: Double,
            fallbackDerivedSpeedKmh: Double = 0.0,
            speedAccuracyKmh: Double?,
            previousDisplaySpeedKmh: Double,
        ): Double {
            val normalizedRawSpeedKmh = if (rawSpeedKmh.isFinite() && rawSpeedKmh > 0.0) rawSpeedKmh else 0.0
            val normalizedFallbackDerivedSpeedKmh = if (fallbackDerivedSpeedKmh.isFinite() && fallbackDerivedSpeedKmh > 0.0) {
                fallbackDerivedSpeedKmh
            } else {
                0.0
            }
            if (normalizedRawSpeedKmh < LOW_SPEED_DERIVED_FALLBACK_THRESHOLD_KMH) {
                return normalizedFallbackDerivedSpeedKmh
            }
            return normalizedRawSpeedKmh
        }

        internal fun trafficSignHeadingDegrees(
            reportedBearingDegrees: Double?,
            previousLatitude: Double?,
            previousLongitude: Double?,
            currentLatitude: Double,
            currentLongitude: Double,
        ): Double? {
            if (reportedBearingDegrees != null && reportedBearingDegrees.isFinite() &&
                reportedBearingDegrees >= 0.0 && reportedBearingDegrees < 360.0
            ) {
                return reportedBearingDegrees
            }
            if (previousLatitude == null || previousLongitude == null ||
                !previousLatitude.isFinite() || !previousLongitude.isFinite() ||
                !currentLatitude.isFinite() || !currentLongitude.isFinite() ||
                (previousLatitude == currentLatitude && previousLongitude == currentLongitude)
            ) {
                return null
            }
            val startLatitudeRadians = Math.toRadians(previousLatitude)
            val endLatitudeRadians = Math.toRadians(currentLatitude)
            val longitudeDeltaRadians = Math.toRadians(currentLongitude - previousLongitude)
            val y = sin(longitudeDeltaRadians) * cos(endLatitudeRadians)
            val x = cos(startLatitudeRadians) * sin(endLatitudeRadians) -
                sin(startLatitudeRadians) * cos(endLatitudeRadians) * cos(longitudeDeltaRadians)
            return (Math.toDegrees(atan2(y, x)) + 360.0) % 360.0
        }
    }
}

private class AndroidAssetReader(
    private val context: Context,
) : AppAssetReader {
    override fun readText(name: String): String {
        return context.assets.open(name).bufferedReader().use { it.readText() }
    }

    override fun readTextOrNull(name: String): String? {
        return runCatching { readText(name) }.getOrNull()
    }

    fun readTextOrEmpty(name: String): String = readTextOrNull(name).orEmpty()

    override fun openOrNull(name: String): InputStream? {
        return runCatching { context.assets.open(name) }.getOrNull()
    }

    override fun listOrNull(path: String): List<String>? {
        return runCatching { context.assets.list(path)?.toList().orEmpty() }.getOrNull()
    }
}

private fun Locale.getDisplayCountryForCode(code: String): String {
    return if (code.length == 2) {
        Locale("", code.uppercase(Locale.US)).getDisplayCountry(this)
    } else {
        ""
    }
}
