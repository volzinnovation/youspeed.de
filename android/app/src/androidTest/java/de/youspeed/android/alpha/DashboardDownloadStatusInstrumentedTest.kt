package de.youspeed.android.alpha

import android.content.Intent
import androidx.activity.compose.setContent
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.test.core.app.ActivityScenario
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.util.Locale
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class DashboardDownloadStatusInstrumentedTest {
    @get:Rule val compose = createEmptyComposeRule()

    @Test fun mapProgressAndSuccessStayOffTheDrivingDashboard() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val intent = Intent(context, MainActivity::class.java).putExtra("screenshot_state", "warn-level-0")
        val started = ConsumerRuntimeText.DOWNLOAD_STARTED.text("Baden-Württemberg", locale = Locale.GERMANY)
        val loaded = ConsumerRuntimeText.MAP_LOADED.text("Baden-Württemberg", locale = Locale.GERMANY)
        val ui = mutableStateOf(ConsumerUiState())
        ActivityScenario.launch<MainActivity>(intent).use { scenario ->
            scenario.onActivity { activity ->
                val controller = activity.sessionController
                ui.value = controller.uiState.copy(
                    syncStatus = "syncing",
                    activeDownloadOptionId = "baden-wuerttemberg",
                    maintenanceMessage = started,
                )
                activity.setContent {
                    MaterialTheme {
                        MainScreen(
                            controller = controller,
                            ui = ui.value,
                            presentationVisible = true,
                            onOpenSettings = {},
                            onOpenCalibration = {},
                            onOpenLegal = {},
                            onOpenDebug = {},
                            onTogglePanoramaxCapture = {},
                            onOpenTrips = {},
                            onOpenPanoramaxGallery = {},
                            onToggleDriveRecorder = {},
                            onCapture = {},
                        )
                    }
                }
            }
            compose.onNodeWithTag("primary-metric").assertIsDisplayed()
            compose.onNodeWithText(started).assertDoesNotExist()

            compose.runOnIdle {
                ui.value = ui.value.copy(
                    syncStatus = "ready_full_download",
                    activeDownloadOptionId = null,
                    maintenanceMessage = loaded,
                )
            }
            compose.onNodeWithTag("primary-metric").assertIsDisplayed()
            compose.onNodeWithText(loaded).assertDoesNotExist()
        }
    }
}
