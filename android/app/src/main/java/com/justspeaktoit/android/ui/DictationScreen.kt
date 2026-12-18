package com.justspeaktoit.android.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import com.justspeaktoit.android.R
import com.justspeaktoit.android.cloud.AudioInputChoice
import com.justspeaktoit.android.cloud.GeneratedCloudCatalog
import com.justspeaktoit.android.dictation.DictationFailure
import com.justspeaktoit.android.dictation.DictationUiState
import com.justspeaktoit.android.dictation.DictationState
import com.justspeaktoit.android.dictation.RecognitionMode
import com.justspeaktoit.android.dictation.recordsAudio
import kotlinx.coroutines.flow.StateFlow

// The dictation screen: header, mode picker (ModeSection.kt), transcript and its
// actions (TranscriptPanel.kt) and the record button (RecordControls.kt).

enum class MicPermission { Granted, NotRequested, Denied, DeniedPermanently }

data class DictationActions(
    val onRecordTapped: () -> Unit,
    val onStop: () -> Unit,
    val onCancel: () -> Unit,
    val onChooseMode: (RecognitionMode) -> Unit,
    val onDownloadModel: () -> Unit,
    val onClear: () -> Unit,
    val onOpenSettings: () -> Unit,
    val onShowSettings: () -> Unit,
    val onShowOriginal: () -> Unit,
    val onShowHistory: () -> Unit = {},
    val onConfirmSharedAudio: () -> Unit = {},
    val onDismissSharedAudio: () -> Unit = {},
    /** Makes a profile active, or none with null; applies from the next session. */
    val onChooseProfile: (String?) -> Unit = {},
    /** Stops hands-free listening; a hands-free recording under way is transcribed. */
    val onTurnOffHandsFree: () -> Unit = {},
)

@Composable
fun DictationScreen(
    state: DictationUiState,
    level: StateFlow<Float>,
    permission: MicPermission,
    actions: DictationActions,
) {
    val snackbar = remember { SnackbarHostState() }
    Scaffold(snackbarHost = { SnackbarHost(snackbar) }) { padding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding)
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp, vertical = 16.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            DictationTopBar(sessionActive = state.dictation.isActive, actions = actions)
            ProfileChooser(state.profiles, state.profile, state.dictation.isActive, actions.onChooseProfile)
            ModeSection(state, actions)
            TranscriptCard(state)
            PermissionNotice(permission, actions)
            MicrophoneFallbackNotice(state)
            RecordControls(state, level, actions)
            ResultActions(state, snackbar, actions)
        }
    }
    if (state.sharedAudio != null) SharedAudioDialog(state, actions)
}

@Composable
private fun DictationTopBar(sessionActive: Boolean, actions: DictationActions) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(
            text = stringResource(R.string.app_name),
            style = MaterialTheme.typography.headlineMedium,
            fontWeight = FontWeight.SemiBold,
            modifier = Modifier.weight(1f),
        )
        IconButton(
            onClick = actions.onShowHistory,
            enabled = !sessionActive,
            modifier = Modifier.testTag(AutomationIds.OPEN_HISTORY),
        ) {
            Icon(
                painter = painterResource(R.drawable.ic_history),
                contentDescription = stringResource(R.string.history_title),
            )
        }
        // Settings stays open during a session so its microphone and request can be released there.
        IconButton(
            onClick = actions.onShowSettings,
            modifier = Modifier.testTag(AutomationIds.OPEN_SETTINGS),
        ) {
            Icon(
                painter = painterResource(R.drawable.ic_settings),
                contentDescription = stringResource(R.string.settings_title),
            )
        }
    }
}

@Composable
private fun SharedAudioDialog(state: DictationUiState, actions: DictationActions) {
    val offer = state.sharedAudio ?: return
    val preview = offer.preview
    val error = offer.error ?: preview?.failure
    val model = state.sessionCloudModel
    AlertDialog(
        onDismissRequest = actions.onDismissSharedAudio,
        title = { Text(stringResource(R.string.shared_audio_title)) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(stringResource(R.string.shared_audio_body, model.provider.displayName, model.displayName))
                if (preview != null) {
                    val unknown = stringResource(R.string.shared_unknown)
                    Text(stringResource(
                        R.string.shared_audio_details,
                        preview.durationUs?.let { stringResource(R.string.shared_seconds, it / 1_000_000.0) } ?: unknown,
                        preview.channels?.toString() ?: unknown, preview.format.extension.uppercase(), preview.codec ?: unknown,
                    ))
                    Text(stringResource(if (preview.decoderAvailable) R.string.shared_decoder else R.string.shared_decoder_unknown))
                    if (error == null) Text(stringResource(R.string.shared_upload_format))
                    Text(stringResource(
                        R.string.shared_audio_price, preview.estimate(model.catalogId) ?: unknown,
                        GeneratedCloudCatalog.IMPORT_PRICE_REVIEWED,
                    ))
                    if (state.sessionCleanupEnabled) {
                        val cloud = state.sessionCleanupModel.provider?.takeIf { state.sessionLocalCleanupModelId == null }
                        if (cloud != null) Text(stringResource(R.string.shared_cleanup_price, cloud.displayName))
                    }
                } else if (error == null) {
                    Text(stringResource(R.string.shared_inspecting))
                }
                if (error != null) {
                    val message = when {
                        error == DictationFailure.Audio -> R.string.shared_unreadable
                        error == DictationFailure.UnsupportedAudio && model.requiresPCM16WAV -> R.string.shared_pcm_required
                        error == DictationFailure.UnsupportedAudio && preview != null -> R.string.shared_format_rejected
                        else -> error.message()
                    }
                    Text(stringResource(message), color = MaterialTheme.colorScheme.error)
                }
            }
        },
        confirmButton = {
            TextButton(
                onClick = actions.onConfirmSharedAudio, enabled = preview != null && error == null,
                modifier = Modifier.testTag("sharedAudio.transcribe"),
            ) {
                Text(stringResource(R.string.action_transcribe))
            }
        },
        dismissButton = {
            TextButton(onClick = actions.onDismissSharedAudio, modifier = Modifier.testTag("sharedAudio.cancel")) {
                Text(stringResource(R.string.action_cancel))
            }
        },
    )
}

/** Says when a recording will use the system default because the chosen microphone is gone. */
@Composable
private fun MicrophoneFallbackNotice(state: DictationUiState) {
    val fallback = state.displayedMode?.recordsAudio == true && state.audioInputChoice is AudioInputChoice.Unavailable
    if (!fallback && state.dictation !is DictationState.Listening) return
    val input = state.initialInput
    val label = when {
        fallback -> stringResource(R.string.microphone_unavailable)
        input?.name == null -> stringResource(R.string.microphone_route_unknown)
        input.mismatch -> stringResource(R.string.microphone_route_mismatch, input.name)
        else -> stringResource(R.string.microphone_route_observed, input.name)
    }
    val routeTag = if (fallback) {
        Modifier.testTag(AutomationIds.DICTATION_MICROPHONE_FALLBACK)
    } else {
        Modifier.testTag(AutomationIds.DICTATION_MICROPHONE_OBSERVED)
    }
    Text(
        label,
        color = if (fallback || input?.mismatch == true) {
            MaterialTheme.colorScheme.error
        } else {
            MaterialTheme.colorScheme.onSurface
        },
        modifier = routeTag.semantics { liveRegion = LiveRegionMode.Polite },
    )
}

@Composable
private fun PermissionNotice(permission: MicPermission, actions: DictationActions) {
    when (permission) {
        MicPermission.Denied -> Text(
            stringResource(R.string.permission_rationale),
            style = MaterialTheme.typography.bodyMedium,
        )
        MicPermission.DeniedPermanently -> Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(stringResource(R.string.permission_denied_settings), color = MaterialTheme.colorScheme.error)
            OutlinedButton(onClick = actions.onOpenSettings) { Text(stringResource(R.string.action_open_settings)) }
        }
        else -> Unit
    }
}
