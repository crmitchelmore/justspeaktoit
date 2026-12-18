package com.justspeaktoit.android.ui

import androidx.annotation.StringRes
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.justspeaktoit.android.R
import com.justspeaktoit.android.transfer.BackupVerification
import com.justspeaktoit.android.transfer.ConfigTransferState
import com.justspeaktoit.android.transfer.ImportPreview
import com.justspeaktoit.android.transfer.TransferCategory
import com.justspeaktoit.android.transfer.TransferOutcome
import java.text.DateFormat
import java.util.Date

private const val SHOWN_NOTICES = 8

@Composable
internal fun BackupVerificationDialog(state: BackupVerification, verify: () -> Unit, dismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = dismiss,
        title = { Text(stringResource(R.string.transfer_check_title)) },
        text = {
            Column(
                modifier = Modifier.verticalScroll(rememberScrollState()).semantics { liveRegion = LiveRegionMode.Polite },
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                when (state) {
                    BackupVerification.Offered -> Text(stringResource(R.string.transfer_check_offer))
                    BackupVerification.Reading -> Text(stringResource(R.string.settings_transfer_working))
                    BackupVerification.Unreadable -> Text(stringResource(R.string.transfer_check_failed))
                    is BackupVerification.Report -> {
                        Text(stringResource(R.string.transfer_check_version, state.version))
                        if (state.categories.isEmpty()) Text(stringResource(R.string.transfer_check_empty))
                        state.categories.forEach { (category, count) ->
                            val title = stringResource(categoryTitle(category))
                            Text(
                                if (count == null) stringResource(R.string.transfer_check_missing, title)
                                else stringResource(R.string.transfer_check_count, title, count),
                            )
                        }
                        if (!state.androidSettingsReadable) {
                            Text(stringResource(R.string.transfer_check_android_missing), color = MaterialTheme.colorScheme.error)
                        }
                        val recordings = TransferCategory.Recordings
                        if (recordings in state.categories && state.categories[recordings] == null) {
                            Text(stringResource(R.string.transfer_check_audio_unknown))
                        } else {
                            Text(stringResource(R.string.transfer_check_audio, state.verifiedAudio, state.skippedAudio))
                        }
                        if (state.notices > 0) {
                            Text(
                                stringResource(R.string.transfer_check_incomplete, state.notices),
                                color = MaterialTheme.colorScheme.error,
                            )
                        }
                        Text(stringResource(R.string.transfer_check_limit))
                    }
                }
            }
        },
        confirmButton = {
            if (state == BackupVerification.Offered) {
                Button(onClick = verify, modifier = Modifier.testTag(AutomationIds.SETTINGS_TRANSFER_VERIFY)) {
                    Text(stringResource(R.string.transfer_check_verify))
                }
            }
        },
        dismissButton = {
            TextButton(onClick = dismiss, modifier = Modifier.testTag(AutomationIds.SETTINGS_TRANSFER_VERIFY_CLOSE)) {
                Text(stringResource(R.string.transfer_check_close))
            }
        },
    )
}

/**
 * Exports the configuration archive the Mac and iPhone also read, and imports one after showing
 * what it would change. API keys go either way only when the user turns that on.
 */
@Composable
internal fun ConfigTransferSection(state: ConfigTransferState, dictating: Boolean, actions: SettingsActions) {
    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Text(stringResource(R.string.settings_transfer_note), style = MaterialTheme.typography.bodyMedium)
        ConsentSwitchRow(
            R.string.settings_transfer_export_keys,
            state.exportCredentials,
            actions.onExportCredentialsChanged,
            Modifier.testTag(AutomationIds.SETTINGS_TRANSFER_EXPORT_KEYS),
        )
        if (state.exportCredentials) {
            Text(
                stringResource(R.string.settings_transfer_export_keys_warning),
                style = MaterialTheme.typography.bodyMedium,
                color = MaterialTheme.colorScheme.error,
            )
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Button(
                onClick = actions.onExportConfiguration,
                enabled = !state.busy,
                modifier = Modifier.testTag(AutomationIds.SETTINGS_TRANSFER_EXPORT),
            ) {
                Text(stringResource(R.string.settings_transfer_export))
            }
            OutlinedButton(
                onClick = actions.onImportConfiguration,
                enabled = !state.busy && !dictating,
                modifier = Modifier.testTag(AutomationIds.SETTINGS_TRANSFER_IMPORT),
            ) {
                Text(stringResource(R.string.settings_transfer_import))
            }
        }
        TransferStatus(state, dictating)
        state.preview?.let { ImportPreviewCard(it, state, dictating, actions) }
    }
}

@Composable
private fun TransferStatus(state: ConfigTransferState, dictating: Boolean) {
    val message = when {
        state.busy -> stringResource(R.string.settings_transfer_working)
        state.preview != null && dictating -> stringResource(R.string.transfer_stop_dictating)
        else -> when (state.outcome) {
            TransferOutcome.Exported -> stringResource(R.string.settings_transfer_exported)
            TransferOutcome.ExportFailed -> stringResource(R.string.settings_transfer_export_failed)
            TransferOutcome.Imported -> stringResource(R.string.settings_transfer_imported)
            TransferOutcome.ImportedConfiguration -> stringResource(R.string.settings_transfer_imported) +
                " " + stringResource(R.string.transfer_sharing_notice)
            TransferOutcome.ImportFailed -> stringResource(R.string.settings_transfer_import_failed)
            TransferOutcome.Unreadable -> listOfNotNull(
                stringResource(R.string.settings_transfer_unreadable),
                state.detail,
            ).joinToString(" ")
            null -> null
        }
    } ?: return
    val failed = state.outcome in setOf(
        TransferOutcome.ExportFailed,
        TransferOutcome.ImportFailed,
        TransferOutcome.Unreadable,
    )
    Text(
        message,
        style = MaterialTheme.typography.bodyMedium,
        color = if (failed && !state.busy) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurface,
        modifier = Modifier
            .testTag(AutomationIds.SETTINGS_TRANSFER_STATUS)
            .semantics { liveRegion = LiveRegionMode.Polite },
    )
}

@Composable
private fun ImportPreviewCard(
    preview: ImportPreview,
    state: ConfigTransferState,
    dictating: Boolean,
    actions: SettingsActions,
) {
    val created = DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT).format(Date(preview.createdAtMs))
    Column(
        verticalArrangement = Arrangement.spacedBy(6.dp),
        modifier = Modifier.fillMaxWidth().testTag(AutomationIds.SETTINGS_TRANSFER_PREVIEW),
    ) {
        Text(
            stringResource(R.string.transfer_preview_title, created),
            style = MaterialTheme.typography.titleSmall,
            modifier = Modifier.semantics { heading() },
        )
        preview.categories.forEach { category ->
            Column {
                Text(stringResource(categoryTitle(category.category)), style = MaterialTheme.typography.bodyLarge)
                Text(
                    stringResource(
                        R.string.transfer_preview_counts,
                        category.added,
                        category.updated,
                        category.unchanged,
                        category.skipped,
                    ),
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
        preview.turnOffHistory?.let { turnOff ->
            ConsentSwitchRow(
                R.string.transfer_turn_off_history,
                turnOff,
                actions.onImportTurnOffHistoryChanged,
                Modifier.testTag(AutomationIds.SETTINGS_TRANSFER_HISTORY_OFF),
            )
            Text(stringResource(R.string.transfer_turn_off_history_note), style = MaterialTheme.typography.bodyMedium)
        }
        if (preview.credentials > 0) {
            ConsentSwitchRow(
                R.string.transfer_import_keys,
                state.importCredentials,
                actions.onImportCredentialsChanged,
                Modifier.testTag(AutomationIds.SETTINGS_TRANSFER_IMPORT_KEYS),
            )
            Text(
                stringResource(R.string.transfer_import_keys_note, preview.credentials),
                style = MaterialTheme.typography.bodyMedium,
            )
        }
        preview.notices.take(SHOWN_NOTICES).forEach { notice ->
            Text(notice, style = MaterialTheme.typography.bodySmall)
        }
        val hidden = preview.notices.size - SHOWN_NOTICES
        if (hidden > 0) {
            Text(
                pluralStringResource(R.plurals.transfer_more_notices, hidden, hidden),
                style = MaterialTheme.typography.bodySmall,
            )
        }
        if (!preview.hasChanges) {
            Text(stringResource(R.string.transfer_nothing), style = MaterialTheme.typography.bodyMedium)
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            Button(
                onClick = actions.onApplyConfigurationImport,
                enabled = preview.hasChanges && !state.busy && !dictating,
                modifier = Modifier.testTag(AutomationIds.SETTINGS_TRANSFER_APPLY),
            ) {
                Text(stringResource(R.string.transfer_apply))
            }
            TextButton(
                onClick = actions.onDismissConfiguration,
                enabled = !state.busy,
                modifier = Modifier.testTag(AutomationIds.SETTINGS_TRANSFER_CANCEL),
            ) {
                Text(stringResource(R.string.transfer_cancel))
            }
        }
    }
}

@StringRes
private fun categoryTitle(category: TransferCategory): Int = when (category) {
    TransferCategory.Settings -> R.string.transfer_category_settings
    TransferCategory.History -> R.string.transfer_category_history
    TransferCategory.Recordings -> R.string.transfer_category_recordings
    TransferCategory.Credentials -> R.string.transfer_category_credentials
    TransferCategory.Profiles -> R.string.transfer_category_profiles
    TransferCategory.Vocabulary -> R.string.transfer_category_vocabulary
    TransferCategory.Connections -> R.string.transfer_category_connections
    TransferCategory.Models -> R.string.transfer_category_models
}
