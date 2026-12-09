package de.youspeed.android.alpha

import android.content.Intent
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasAnyAncestor
import androidx.compose.ui.test.hasAnyDescendant
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isDialog
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.compose.ui.test.onAllNodesWithTag
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithTag
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollToNode
import androidx.test.core.app.ActivityScenario
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertThrows
import org.junit.Rule
import org.junit.Test

class MobileSettingsUiInstrumentedTest {
    @get:Rule val compose = createEmptyComposeRule()

    @Test fun settingsShowSharingHelpAndHideMapillary() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val launch = Intent(context, MainActivity::class.java).putExtra("screenshot_state", "camera-limit-active")
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
        ActivityScenario.launch<MainActivity>(launch).use {
            compose.waitUntil(30_000) { compose.onAllNodesWithTag("settings-button").fetchSemanticsNodes().isNotEmpty() }
            compose.onNode(hasClickAction() and hasAnyAncestor(hasTestTag("settings-button")), useUnmergedTree = true)
                .performClick()
            val settings = compose.onNodeWithTag("settings-list")
            val privacy = context.getString(R.string.trip_journal_settings_privacy)
            settings.performScrollToNode(hasText(privacy))
            compose.onNodeWithText(privacy).assertIsDisplayed()

            val disclosure = context.getString(R.string.sign_collection_crop_disclosure)
            settings.performScrollToNode(hasTestTag("settings-sign-collection-help"))
            compose.onNodeWithText(disclosure).assertDoesNotExist()
            compose.onNodeWithTag("settings-sign-collection-help").performClick()
            compose.onNodeWithText(disclosure).assertExists()
            val helpDialog = isDialog() and hasAnyDescendant(hasText(disclosure))
            compose.onAllNodes(hasAnyAncestor(helpDialog) and hasClickAction()).assertCountEquals(1)
            compose.onNodeWithText(context.getString(android.R.string.ok)).performClick()
            compose.onAllNodesWithText(disclosure).assertCountEquals(0)

            settings.performScrollToNode(hasText(context.getString(R.string.camera_recognition_settings_title)))
            val title = context.getString(R.string.street_imagery_settings_title)
            settings.performScrollToNode(hasText(title))
            compose.onNodeWithText(title).assertIsDisplayed()
            settings.performScrollToNode(hasText(context.getString(R.string.street_imagery_server)))
            compose.onNodeWithTag("mapillary-account-token").assertDoesNotExist()
            assertThrows(AssertionError::class.java) {
                settings.performScrollToNode(hasText("Live road advisories") or hasText("Live-Verkehrshinweise") or
                    hasText("Signalements routiers en direct") or hasText("Actuele verkeersmeldingen"))
            }
        }
    }

    @Test fun photoGalleryOffersNoMapillaryUpload() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val launch = Intent(context, MainActivity::class.java).putExtra("screenshot_state", "camera-limit-active")
        ActivityScenario.launch<MainActivity>(launch).use {
            compose.waitUntil(30_000) { compose.onAllNodesWithTag("panoramax-gallery-button").fetchSemanticsNodes().isNotEmpty() }
            compose.onNode(hasClickAction() and hasAnyAncestor(hasTestTag("panoramax-gallery-button")), useUnmergedTree = true)
                .performClick()
            compose.onNodeWithTag("gallery-tab-pictures").assertIsDisplayed()
            compose.onNodeWithTag("mapillary-gallery-open").assertDoesNotExist()
        }
    }
}
