package com.justspeaktoit.android.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.AssistChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.justspeaktoit.android.R
import com.justspeaktoit.android.cloud.SpeakerTranscript
import com.justspeaktoit.android.history.HistoryEntry

/**
 * The speakers in a speaker-labelled entry (`Speaker 1: …` lines), each a chip that renames the
 * speaker or marks them as you. The name replaces the label in the transcript, so it syncs with it.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun HistorySpeakers(entry: HistoryEntry, onRename: (label: String, name: String) -> Unit) {
    // Only imported files are labelled here, by a model that tells speakers apart; that keeps names
    // editable after every `Speaker N` label has been named.
    val speakers = SpeakerTranscript.namingCandidates(
        entry.rawText, entry.text, knownMultiSpeaker = SpeakerTranscript.labelsSpeakers(entry.model),
    )
    if (speakers.isEmpty()) return
    var renaming by rememberSaveable(entry.id) { mutableStateOf<String?>(null) }
    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
        Text(stringResource(R.string.history_speakers), style = MaterialTheme.typography.labelMedium)
        FlowRow(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            speakers.forEachIndexed { index, label ->
                val description = stringResource(R.string.history_speaker_rename_description, label)
                AssistChip(
                    onClick = { renaming = label },
                    label = { Text(label) },
                    modifier = Modifier
                        .testTag(AutomationIds.historySpeaker(entry.id, index))
                        .semantics { contentDescription = description },
                )
            }
        }
    }
    renaming?.let { label ->
        SpeakerNameDialog(label, onDismiss = { renaming = null }) { name ->
            renaming = null
            onRename(label, name)
        }
    }
}

@Composable
private fun SpeakerNameDialog(label: String, onDismiss: () -> Unit, onSave: (String) -> Unit) {
    var name by rememberSaveable(label) { mutableStateOf(label) }
    val valid = SpeakerTranscript.validName(name)
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.history_speaker_rename_title, label)) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(stringResource(R.string.history_speaker_rename_body))
                OutlinedTextField(
                    value = name,
                    onValueChange = { name = it },
                    label = { Text(stringResource(R.string.history_speaker_name)) },
                    singleLine = true,
                    modifier = Modifier.testTag(AutomationIds.HISTORY_SPEAKER_NAME),
                )
                TextButton(
                    onClick = { onSave(SpeakerTranscript.YOU_NAME) },
                    enabled = label != SpeakerTranscript.YOU_NAME,
                    modifier = Modifier.testTag(AutomationIds.HISTORY_SPEAKER_YOU),
                ) { Text(stringResource(R.string.history_speaker_you)) }
            }
        },
        confirmButton = {
            TextButton(
                onClick = { valid?.let(onSave) },
                enabled = valid != null && valid != label,
                modifier = Modifier.testTag(AutomationIds.HISTORY_SPEAKER_SAVE),
            ) { Text(stringResource(R.string.action_save)) }
        },
        dismissButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.action_cancel)) } },
    )
}
