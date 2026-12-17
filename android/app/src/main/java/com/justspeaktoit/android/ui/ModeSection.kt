package com.justspeaktoit.android.ui

import androidx.annotation.StringRes
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.size
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.SegmentedButton
import androidx.compose.material3.SegmentedButtonDefaults
import androidx.compose.material3.SingleChoiceSegmentedButtonRow
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.unit.dp
import com.justspeaktoit.android.R
import com.justspeaktoit.android.dictation.DictationUiState
import com.justspeaktoit.android.dictation.ModeAvailability
import com.justspeaktoit.android.dictation.ModeStatus
import com.justspeaktoit.android.dictation.RecognitionMode
import com.justspeaktoit.android.history.Retention
import java.util.Locale

/** Picks the recognition mode and explains where audio goes, or what the mode still needs. */
@Composable
internal fun ModeSection(state: DictationUiState, actions: DictationActions) {
    if (state.checkingAvailability && state.options.isEmpty()) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp)
            Text(stringResource(R.string.checking_availability), style = MaterialTheme.typography.bodyMedium)
        }
        return
    }
    val active = state.displayedMode
    Text(stringResource(R.string.mode_picker_label), style = MaterialTheme.typography.labelLarge)
    SingleChoiceSegmentedButtonRow(modifier = Modifier.fillMaxWidth()) {
        state.options.forEachIndexed { index, option ->
            SegmentedButton(
                selected = option.mode == active,
                onClick = { actions.onChooseMode(option.mode) },
                enabled = !state.dictation.isActive,
                shape = SegmentedButtonDefaults.itemShape(index, state.options.size),
            ) {
                Text(stringResource(option.mode.label()))
            }
        }
    }
    val availability = state.activeAvailability ?: return
    val languageName = Locale.forLanguageTag(state.onDeviceLanguageTag).displayName
    Text(
        text = availability.explanation(languageName, state),
        style = MaterialTheme.typography.bodyMedium,
        color = if (availability.usable) {
            MaterialTheme.colorScheme.onSurfaceVariant
        } else {
            MaterialTheme.colorScheme.error
        },
    )
    if (availability.status == ModeStatus.NeedsDownload) {
        OutlinedButton(onClick = actions.onDownloadModel) {
            Text(stringResource(R.string.action_download_model))
        }
    }
    if (availability.status == ModeStatus.NeedsModel) {
        OutlinedButton(
            onClick = actions.onShowSettings,
            modifier = Modifier.testTag(AutomationIds.MODE_CHOOSE_DOWNLOADED_MODEL),
        ) {
            Text(stringResource(R.string.action_choose_downloaded_model))
        }
    }
}

@Composable
private fun ModeAvailability.explanation(languageName: String, state: DictationUiState): String = when (status) {
    ModeStatus.Ready -> when (mode) {
        RecognitionMode.Cloud -> stringResource(
            state.cloudPrivacyNote(),
            state.sessionCloudModel.provider.displayName,
            state.sessionCloudModel.displayName,
        )
        RecognitionMode.Downloaded -> state.localModels.displayName(state.localModels.selectedId)
            ?.let { stringResource(R.string.privacy_downloaded, it) }
            ?: stringResource(mode.privacyNote())
        else -> stringResource(mode.privacyNote())
    }
    ModeStatus.NeedsKey -> stringResource(
        R.string.status_mode_needs_key,
        state.sessionCloudModel.provider.displayName,
        state.sessionCloudModel.displayName,
    )
    ModeStatus.NeedsDownload -> stringResource(R.string.status_mode_needs_download, languageName)
    ModeStatus.Unverified -> stringResource(R.string.status_mode_unverified, languageName)
    ModeStatus.Downloading -> stringResource(R.string.status_mode_downloading, languageName)
    ModeStatus.LanguageUnsupported -> stringResource(R.string.status_mode_language_unsupported, languageName)
    ModeStatus.RequiresNewerAndroid -> stringResource(R.string.status_mode_requires_android12)
    ModeStatus.NeedsModel -> stringResource(R.string.status_mode_needs_model)
    ModeStatus.NotProvided -> stringResource(
        when (mode) {
            RecognitionMode.OnDevice -> R.string.status_mode_not_provided_on_device
            RecognitionMode.Downloaded -> R.string.status_mode_downloaded_unavailable
            else -> R.string.status_mode_not_provided_service
        },
    )
}

@StringRes
internal fun DictationUiState.cloudPrivacyNote(): Int = when {
    sessionCloudModel.live != null -> R.string.privacy_cloud_live
    keepRecordings && retention != Retention.Off -> R.string.privacy_cloud_kept
    else -> R.string.privacy_cloud
}

@StringRes
private fun RecognitionMode.privacyNote(): Int = when (this) {
    RecognitionMode.OnDevice -> R.string.privacy_on_device
    RecognitionMode.SpeechService -> R.string.privacy_speech_service
    RecognitionMode.Cloud -> R.string.privacy_cloud_generic
    RecognitionMode.Downloaded -> R.string.privacy_downloaded_generic
}
