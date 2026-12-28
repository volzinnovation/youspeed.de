package de.youspeed.android.alpha

import java.time.Instant

// A single deterministic event queue. Never loads Android or an app store.
internal class SharedPreferences {
    val data = mutableMapOf<String, Any>()
    fun edit() = this
    fun putInt(key: String, value: Int) = apply { data[key] = value }
    fun putLong(key: String, value: Long) = apply { data[key] = value }
    fun putString(key: String, value: String) = apply { data[key] = value }
    fun apply() = Unit
    fun contains(key: String) = key in data
    fun getBoolean(key: String, default: Boolean) = data[key] as? Boolean ?: default
    fun getInt(key: String, default: Int) = data[key] as? Int ?: default
    fun getLong(key: String, default: Long) = data[key] as? Long ?: default
    fun getString(key: String, default: String?) = data[key] as? String ?: default
}

internal object BuildConfig { const val VERSION_NAME = "example" }
internal object Clock {
    var second = 0
    fun now(): Instant = Instant.EPOCH.plusSeconds(second.toLong())
}

internal class Lifecycle {
    enum class State {
        PAUSED, RESUMED;
        fun isAtLeast(other: State) = this >= other
    }
    var currentState = State.RESUMED
}

internal class ComponentActivity {
    var isFinishing = false
    var isDestroyed = false
    val lifecycle = Lifecycle()
}

internal class Pending(private val origin: ComponentActivity) {
    var isSuccessful = true
    val result = Any()
    var launches = 0
    var prepared = -1
    private var listener: ((Pending) -> Unit)? = null
    fun requestReviewFlow(): Pending {
        check(prepared == -1)
        prepared = Clock.second
        return this
    }
    fun addOnCompleteListener(action: (Pending) -> Unit) {
        check(listener == null)
        listener = action
    }
    fun finish() {
        val action = checkNotNull(listener)
        listener = null
        action(this)
    }
    fun launchReviewFlow(activity: ComponentActivity, token: Any) {
        check(activity === origin && token === result && isSuccessful && launches == 0)
        launches++
    }
}

internal object ReviewManagerFactory {
    var pending: Pending? = null
    fun create(activity: ComponentActivity) = Pending(activity).also { pending = it }
}

internal enum class TunnelModeState { ACTIVE, OFF }
internal enum class StartupLogReviewState { COMPLETE, WAIT }
internal enum class StartupDataState { READY, WAIT }
internal object ConsumerMainScreenLogic {
    fun hasUsableGpsFix(scene: Scene) = scene.state != "gps"
    fun isInSpeedCaptureMode(scene: Scene) = scene.state == "capture"
}

internal class Scene(val before: String) {
    val controller get() = this
    val uiState get() = this
    var after: String? = null
    val state get() = after ?: when {
        before == "reset" && Clock.second == 64 -> "settings"
        before == "last" && Clock.second == 65 -> "move"
        before == "blocked" -> "gps"
        else -> "ready"
    }
    val currentSpeedKmh: Double? get() = when (state) {
        "move" -> 0.1
        "none" -> null
        "nan" -> Double.NaN
        else -> 0.0
    }
    val stationarySpeedObservedAt: Instant? get() = when (state) {
        "missing" -> null
        "future" -> Clock.now().plusMillis(1)
        "old" -> Clock.now().minusMillis(3001)
        "edge" -> Clock.now().minusMillis(3000)
        else -> Clock.now()
    }
    val tunnelModeState get() = if (state=="tunnel") TunnelModeState.ACTIVE else TunnelModeState.OFF
    val drivingControlsAllowed get() = state!="hidden"
    val appScreenshotState get() = if (state=="screenshot") true else null
    val startupLogReviewState get() = if (state=="log") StartupLogReviewState.WAIT else StartupLogReviewState.COMPLETE
    val startupDataState get() = if (state=="data") StartupDataState.WAIT else StartupDataState.READY
    fun shouldPresentOnboarding() = state=="intro"
    val openTrips get() = state=="trips"
    val openSettings get() = state=="settings"
    val openDataManager get() = state=="manager"
    val openLegal get() = state=="legal"
    val openDebug get() = state=="debug"
    val openLocalRecordings get() = state=="clips"
    val openPanoramaxGallery get() = state=="gallery"
    val calibrationVisible get() = state=="calibration"
    val dashcamButtonActionPending get() = state=="saving"
    val dashcamButtonActionError get() = if (state=="error") true else null
}
