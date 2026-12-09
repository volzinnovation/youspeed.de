package de.youspeed.android.alpha

import android.graphics.Bitmap
import android.os.SystemClock
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

/** Exercises the real walkthrough UI without accessing the user's maps or preferences. */
@RunWith(AndroidJUnit4::class)
class OnboardingInstrumentedTest {
    @get:Rule val compose = createComposeRule()
    private val ui = mutableStateOf(ConsumerUiState())
    private val mapReady = mutableStateOf(false)
    private val syncing = mutableStateOf(false)
    private var nextCount = 0
    private var downloadCount = 0
    private var settingsCount = 0
    private var selectedMap: String? = null

    @Test fun manualMapChoiceAndDownloadNeverBypassActivation() {
        val option = BundleDownloadOption(
            "test-region", "DE", "Germany", "Test region",
            V3ManifestEndpoint("de", "DE", "test-region", "test-region", "Test region", "https://example.invalid/manifest.json"),
        )
        ui.value = ConsumerUiState(
            bundleDownloadSections = listOf(BundleDownloadCountrySection("de", "DE", "Germany", listOf(option))),
        )
        render()
        compose.onNodeWithTag("onboarding-next-button").assertIsNotEnabled()
        compose.onNodeWithTag("onboarding-choose-map-button").performScrollTo().performClick()
        compose.onNodeWithTag("onboarding-map-choice-test-region").performScrollTo().performClick()
        compose.runOnIdle { assertEquals("test-region", selectedMap) }
        compose.onNodeWithTag("onboarding-map-download-button").performScrollTo().performClick()
        compose.runOnIdle { assertEquals(1, downloadCount); syncing.value = true }
        compose.onNodeWithTag("onboarding-next-button").assertIsNotEnabled()
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        compose.runOnIdle {
            ui.value = ui.value.copy(
                syncProgressDetail = context.getString(R.string.bundle_validating),
                syncValidationDeadlineMs = SystemClock.elapsedRealtime() + 30_000,
            )
        }
        val estimatePrefix = context.getString(R.string.bundle_validation_remaining).substringBefore("%1\$s").trim()
        compose.onNodeWithText(estimatePrefix, substring = true).assertExists()
        compose.runOnIdle { ui.value = ui.value.copy(syncValidationDeadlineMs = SystemClock.elapsedRealtime() - 1) }
        compose.onNodeWithText(context.getString(R.string.bundle_validation_longer)).assertExists()
        compose.runOnIdle {
            syncing.value = false
            ui.value = ui.value.copy(syncStatus = "failed", syncValidationDeadlineMs = null, lastError = "Download interrupted")
        }
        compose.onNodeWithTag("onboarding-next-button").assertIsNotEnabled()
        compose.onNodeWithTag("onboarding-map-download-button").performScrollTo().performClick()
        compose.runOnIdle {
            assertEquals(2, downloadCount)
            mapReady.value = true
            ui.value = ui.value.copy(lastError = "", activeBundleVersion = "2026-09-11", activeDBPath = "/fixture/validated.sqlite")
        }
        compose.onNodeWithTag("onboarding-next-button").assertIsEnabled().performClick()
        compose.runOnIdle { assertEquals(1, nextCount) }
    }

    @Test fun deniedPreciseLocationHasRecoveryAndBlocksProgress() {
        ui.value = ConsumerUiState(onboardingStep = 1, onboardingLocationRequested = true, preciseLocationGranted = false)
        mapReady.value = true
        render()
        compose.onNodeWithTag("onboarding-next-button").assertIsNotEnabled()
        compose.onNodeWithTag("onboarding-location-settings-button").performScrollTo().performClick()
        compose.runOnIdle {
            assertEquals(1, settingsCount)
            ui.value = ui.value.copy(preciseLocationGranted = true)
        }
        compose.onNodeWithTag("onboarding-next-button").assertIsEnabled().performClick()
        compose.runOnIdle { assertEquals(1, nextCount) }
    }

    @Test fun optionalCameraAndPhotoChoicesRemainExplicit() {
        ui.value = ConsumerUiState(onboardingStep = 3, preciseLocationGranted = true)
        mapReady.value = true
        render()
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val title = compose.onNodeWithTag("onboarding-title").fetchSemanticsNode()
        val recognitionToggle = compose.onNodeWithTag("onboarding-recognition-toggle").fetchSemanticsNode()
        val body = compose.onNodeWithText(context.getString(R.string.onboarding_sources_body)).fetchSemanticsNode()
        assertTrue("Step 4 recognition setting follows its title",
            recognitionToggle.positionInRoot.y >= title.positionInRoot.y + title.size.height)
        assertTrue("Step 4 settings appear before the explanatory body",
            recognitionToggle.positionInRoot.y < body.positionInRoot.y)
        compose.onNodeWithTag("onboarding-recognition-toggle").performScrollTo().assertIsOff().performClick()
        compose.onNodeWithTag("onboarding-recognition-toggle").assertIsOn()
        compose.onNodeWithTag("onboarding-independent-toggle").performScrollTo().assertIsOff().performClick()
        compose.onNodeWithTag("onboarding-independent-toggle").assertIsOn()
        compose.runOnIdle { ui.value = ui.value.copy(onboardingStep = 4, panoramaxCaptureEnabled = true) }
        compose.onNodeWithTag("onboarding-panoramax-toggle").performScrollTo().assertIsOn().performClick()
        compose.onNodeWithTag("onboarding-panoramax-toggle").assertIsOff()
        compose.onNodeWithTag("onboarding-next-button").assertIsEnabled()
    }

    @Test fun optionalJournalSetupPreservesUnsetUntilTheUserChoosesAndDoesNotRequireSaving() {
        val base=InstrumentationRegistry.getInstrumentation().targetContext
        val root=File(base.cacheDir,"journal-setup-${java.util.UUID.randomUUID()}").apply {mkdirs()}
        val preference="journal-setup-${java.util.UUID.randomUUID()}"
        val context=object:android.content.ContextWrapper(base) {
            override fun getFilesDir()=root
            override fun getSharedPreferences(name:String,mode:Int)=base.getSharedPreferences(preference,mode)
        }
        val journal=TripJournal(context,false)
        try {
            ui.value=ConsumerUiState(onboardingStep=1,preciseLocationGranted=true,panoramaxCaptureEnabled=false);mapReady.value=true
            render(journal)
            compose.onNodeWithTag("onboarding-trip-journal-toggle").performScrollTo().assertIsOff()
            compose.onNodeWithTag("onboarding-next-button").assertIsEnabled().performClick()
            compose.runOnIdle {assertEquals(1,nextCount);assertEquals(false,journal.configured);assertEquals(false,journal.enabled)}
            compose.onNodeWithTag("onboarding-trip-journal-toggle").performScrollTo().performClick().assertIsOn()
            compose.runOnIdle {assertEquals(true,journal.enabled);assertTrue(journal.snapshot().first.isEmpty());assertEquals(false,ui.value.panoramaxCaptureEnabled);assertEquals(false,ui.value.trafficSignRecognitionEnabled)}
            compose.onNodeWithTag("onboarding-trip-journal-toggle").performClick().assertIsOff()
            compose.runOnIdle {assertEquals(true,journal.configured);assertEquals(false,journal.enabled)}
            val pictures=File(base.filesDir,"journal-setup-validation").apply {mkdirs()}
            compose.onRoot().captureToImage().asAndroidBitmap().let {bitmap->File(pictures,"optional-journal-setup.png").outputStream().use {bitmap.compress(Bitmap.CompressFormat.PNG,100,it)}}
        } finally {journal.close();base.deleteSharedPreferences(preference);root.deleteRecursively()}
    }

    @Test fun everyStepRendersWithReachableNavigation() {
        ui.value = ConsumerUiState(preciseLocationGranted = true)
        mapReady.value = true
        render()
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        for (step in 0..4) {
            compose.runOnIdle { ui.value = ui.value.copy(onboardingStep = step) }
            compose.onNodeWithTag("onboarding-next-button").assertIsEnabled()
            when (step) {
                3 -> compose.onNodeWithText(context.getString(R.string.onboarding_source_camera_body))
                    .performScrollTo().assertIsDisplayed()
                4 -> compose.onNodeWithText(context.getString(R.string.onboarding_panoramax_review_body))
                    .performScrollTo().assertIsDisplayed()
            }
            compose.waitForIdle()
            val bitmap = compose.onRoot().captureToImage().asAndroidBitmap()
            val output = File(context.getExternalFilesDir(null), "onboarding-step-$step.png")
            output.outputStream().use { assertTrue(bitmap.compress(Bitmap.CompressFormat.PNG, 100, it)) }
        }
    }

    @Test fun cameraExampleOpensAndClosesWithoutChangingSettings() {
        ui.value = ConsumerUiState(onboardingStep = 3, preciseLocationGranted = true)
        mapReady.value = true
        render()
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        compose.onNodeWithContentDescription(context.getString(R.string.onboarding_camera_limit_caption))
            .performScrollTo().performClick()
        compose.onNodeWithText(context.getString(R.string.onboarding_close_example)).performClick()
        compose.runOnIdle {
            assertEquals(0, nextCount)
            assertEquals(false, ui.value.trafficSignRecognitionEnabled)
            assertEquals(3, ui.value.onboardingStep)
        }
        compose.onNodeWithTag("onboarding-next-button").assertIsEnabled()
    }

    private fun render(journal:TripJournal?=null) {
        compose.setContent {
            MaterialTheme {
                Surface(color = Color.Black) {
                    OnboardingScreen(
                        ui = ui.value,
                        hasUsableMap = mapReady.value,
                        isSyncing = syncing.value,
                        onNext = { nextCount++ },
                        onBack = {},
                        onUseLocation = {},
                        onOpenLocationSettings = { settingsCount++ },
                        onSelectMap = { selectedMap = it; ui.value = ui.value.copy(onboardingSelectedMapId = it) },
                        onDownloadMap = { downloadCount++ },
                        onAudioEnabled = { ui.value = ui.value.copy(audioAlertsEnabled = it) },
                        onAudioThreshold = { ui.value = ui.value.copy(audioAlertThresholdKmh = it) },
                        onRecognitionEnabled = { ui.value = ui.value.copy(trafficSignRecognitionEnabled = it) },
                        onIndependentRecognitionEnabled = { ui.value = ui.value.copy(trafficSignRecognitionIndependentEnabled = it) },
                        onPanoramaxEnabled = { ui.value = ui.value.copy(panoramaxCaptureEnabled = it) },
                        journalOption = {if(journal!=null) TripJournalSetupOption(journal)},
                    )
                }
            }
        }
    }
}
