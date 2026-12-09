package de.youspeed.android.alpha

import android.animation.ValueAnimator
import android.content.Context
import android.view.accessibility.AccessibilityManager
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import org.json.JSONObject

@Composable
internal fun LegalSheet(ui: ConsumerUiState, onDismiss: () -> Unit) {
    val context = LocalContext.current
    val locale = LocalConfiguration.current.locales[0].toLanguageTag()
    val missing = stringResource(R.string.ui_legal_missing)
    val legal = ui.legalText.ifBlank { missing }
    val html = remember(context, locale, legal) { legalCreditsHTML(context, locale, legal) }

    var destination by rememberSaveable { mutableStateOf<String?>(null) }
    val night = Color(0xFF080B14)
    val gold = Color(0xFFFFD57F)
    SheetScaffold(
        title = stringResource(R.string.ui_legal_title),
        onDismiss = onDismiss,
        testTag = "legal-sheet",
        contentPadding = 0.dp,
        containerColor = night,
        headerContentColor = Color.White,
    ) {
        Column(Modifier.fillMaxSize()) {
            Row(
                modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                for ((page, title) in listOf(
                    "penalty-documentation" to R.string.penalty_documentation_title,
                    "traffic-sign-documentation" to R.string.traffic_sign_documentation_title,
                )) {
                    OutlinedButton(
                        onClick = { destination = page },
                        modifier = Modifier.weight(1f).heightIn(min = 48.dp).testTag("$page-button"),
                        shape = RoundedCornerShape(12.dp),
                        colors = ButtonDefaults.outlinedButtonColors(
                            containerColor = gold.copy(alpha = 0.09f), contentColor = gold,
                        ),
                        border = BorderStroke(1.dp, gold.copy(alpha = 0.35f)),
                    ) {
                        Text(stringResource(title), textAlign = TextAlign.Center)
                    }
                }
            }
            OfflineDocumentationContent(html, Modifier.weight(1f).fillMaxWidth().testTag("legal-credits")) { uri ->
                if (uri.scheme == "youspeed-credits" && uri.host in listOf("sources", "licenses")) {
                    destination = uri.host
                    true
                } else false
            }
        }
    }

    when (destination) {
        "sources" -> AttributionSheet(onDismiss = { destination = null })
        "licenses" -> AttributionNoticeSheet(AttributionCatalog.SHARED_NOTICES, onDismiss = { destination = null })
        "penalty-documentation" -> PenaltyDocumentationSheet(ui.activePenaltyRules.ruleSet, onDismiss = { destination = null })
        "traffic-sign-documentation" -> TrafficSignDocumentationSheet(ui.activePenaltyRules.ruleSet.countryCode, onDismiss = { destination = null })
    }
}

private fun legalCreditsHTML(context: Context, locale: String, legal: String): String {
    fun asset(path: String) = context.assets.open(path).bufferedReader().use { it.readText() }
    val accessibility = context.getSystemService(AccessibilityManager::class.java)
    val input = JSONObject()
        .put("locale", locale)
        .put("title", context.getString(R.string.ui_legal_title))
        .put("noticeTitle", context.getString(R.string.ui_legal_notice))
        .put("disclaimer", context.getString(R.string.legal_disclaimer_long))
        .put("legal", legal)
        .put("version", BuildConfig.VERSION_NAME)
        .put("build", BuildConfig.VERSION_CODE)
        .put("reduceMotion", !ValueAnimator.areAnimatorsEnabled() || accessibility?.isTouchExplorationEnabled == true)
        .put("translations", JSONObject(asset("legal-credits/translations.json")))
        .put("sources", JSONObject(asset(AttributionCatalog.ASSET_PATH)).getJSONArray("entries"))
    return asset("legal-credits/index.html").replace("__YOUSPEED_INPUT__", input.toString().replace("<", "\\u003c"))
}
