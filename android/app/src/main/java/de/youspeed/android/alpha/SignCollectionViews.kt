package de.youspeed.android.alpha

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.HelpOutline
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import java.util.Locale

internal object SignCollectionText {
    fun text(en: String, de: String) = if (Locale.getDefault().language == "de") de else en

}
@Composable internal fun SignCollectionConsentDialog(collection: SignCollectionCoordinator) {
    if (!collection.consentPresented) return
    var remember by remember { mutableStateOf(false) }
    fun decide(granted: Boolean) { collection.decide(granted, remember) }
    fun dismiss() { collection.dismissConsent() }
    AlertDialog(onDismissRequest = ::dismiss, title = { Text(stringResource(R.string.sign_collection_title)) }, text = {
        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(stringResource(R.string.sign_collection_consent),
                modifier = Modifier.weight(1f, fill = false).verticalScroll(rememberScrollState()))
            Row(verticalAlignment = Alignment.CenterVertically) {
                Checkbox(checked = remember, onCheckedChange = { remember = it })
                Text(stringResource(R.string.sign_collection_dont_ask_again), modifier = Modifier.weight(1f))
            }
        }
    }, confirmButton = { TextButton(onClick = { decide(true) }) { Text(stringResource(R.string.sign_collection_allow)) } },
        dismissButton = { TextButton(onClick = { decide(false) }) { Text(stringResource(R.string.sign_collection_decline)) } })
}
@Composable internal fun SignCollectionSettings(collection: SignCollectionCoordinator) {
    var confirm by remember { mutableStateOf(false) }
    var showSharingHelp by remember { mutableStateOf(false) }
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        if (collection.status in listOf("local_operation_failed", "storage_unavailable")) Text(stringResource(R.string.sign_collection_operation_failed), color = MaterialTheme.colorScheme.error)
        Row(verticalAlignment = Alignment.CenterVertically) {
            Row(modifier = Modifier.weight(1f), verticalAlignment = Alignment.CenterVertically) {
                Text(stringResource(R.string.sign_collection_title), modifier = Modifier.weight(1f, fill = false))
                IconButton(
                    onClick = { showSharingHelp = true },
                    modifier = Modifier.testTag("settings-sign-collection-help"),
                ) {
                    Icon(Icons.AutoMirrored.Outlined.HelpOutline, contentDescription = stringResource(R.string.sign_collection_help))
                }
            }
            Switch(checked = collection.enabled, onCheckedChange = collection::updateEnabled)
        }
        Text(if (collection.authorized) stringResource(R.string.sign_collection_authorized)
            else stringResource(R.string.sign_collection_authorization_needed))
        Text(stringResource(R.string.sign_collection_offline_queue))
        TextButton(onClick = { confirm = true }) { Text(stringResource(R.string.sign_collection_delete)) }
        collection.deletions.forEachIndexed { index, phases ->
            Text(if (index == collection.deletions.lastIndex) stringResource(R.string.sign_collection_latest_deletion) else stringResource(R.string.sign_collection_earlier_deletion))
            listOf("active_data_removed" to stringResource(R.string.sign_collection_active_data_removed),
                "archives_purged" to stringResource(R.string.sign_collection_archives_purged),
                "backup_expiry_complete" to stringResource(R.string.sign_collection_backup_expired)).forEach { (key, label) ->
                Text((if (phases[key] == true) "✓ " else "… ") + label)
            }
        }
    }
    if (showSharingHelp) AlertDialog(
        onDismissRequest = { showSharingHelp = false },
        title = { Text(stringResource(R.string.sign_collection_title)) },
        text = {
            Text(stringResource(R.string.sign_collection_crop_disclosure),
                modifier = Modifier.verticalScroll(rememberScrollState()))
        },
        confirmButton = {
            TextButton(onClick = { showSharingHelp = false }) { Text(stringResource(android.R.string.ok)) }
        },
    )
    if (confirm) AlertDialog(onDismissRequest = { confirm = false }, title = { Text(stringResource(R.string.sign_collection_delete_title)) },
        text = { Text(stringResource(R.string.sign_collection_delete_body)) },
        confirmButton = { TextButton(onClick = { confirm = false; collection.deleteObservations() }) { Text(stringResource(R.string.sign_collection_delete)) } },
        dismissButton = { TextButton(onClick = { confirm = false }) { Text(stringResource(R.string.ui_cancel)) } })
}
