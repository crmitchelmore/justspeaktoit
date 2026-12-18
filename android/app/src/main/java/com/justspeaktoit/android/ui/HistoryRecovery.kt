package com.justspeaktoit.android.ui

import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import com.justspeaktoit.android.R
import com.justspeaktoit.android.cloud.BatchWire
import com.justspeaktoit.android.history.HistoryCleanupDiff
import com.justspeaktoit.android.history.HistoryEntry
import com.justspeaktoit.android.history.HistoryStatus
import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

internal fun historyRecordingAvailable(path: String): Boolean = runCatching {
    val file = File(path)
    if (!file.isFile) return false
    BatchWire.requirePcm16Wav(file, maxSeconds = Int.MAX_VALUE.toLong(), maxBytes = UInt.MAX_VALUE.toLong())
    true
}.getOrDefault(false)

@Composable
internal fun HistoryRecovery(
    entry: HistoryEntry,
    available: Boolean,
    checking: Boolean,
    references: Int,
    enabled: Boolean,
    onRemove: () -> Unit,
) {
    val state = when {
        available -> R.string.history_recording_available
        entry.audioPath != null -> if (checking) R.string.history_audio_checking else R.string.history_audio_missing
        entry.originPlatform != null -> R.string.history_audio_synced
        else -> R.string.history_audio_unlinked
    }
    val incomplete = entry.status != HistoryStatus.Completed || entry.failure != null || entry.text.isBlank()
    val summary = if (incomplete) {
        val text = when {
            entry.text.isBlank() -> R.string.history_no_words
            entry.status == HistoryStatus.Completed -> R.string.history_final_words
            else -> R.string.history_partial_words
        }
        val first = when {
            entry.text.isNotBlank() -> R.string.history_copy_first
            available -> R.string.history_listen_first
            else -> R.string.history_check_source
        }
        stringResource(R.string.history_survived, stringResource(first), stringResource(state), stringResource(text))
    } else {
        stringResource(state)
    }
    Text(summary, style = MaterialTheme.typography.bodySmall, modifier = Modifier.testTag("historyEvidence-${entry.id}"))
    val raw = entry.rawText
    if (entry.cleanedUp && raw != null) CleanupReview(entry.id, raw, entry.text)
    if (!available || entry.text.isBlank() || entry.originPlatform != null) return
    var confirming by remember(entry, references) { mutableStateOf(false) }
    TextButton(
        onClick = { confirming = true },
        enabled = enabled,
        modifier = Modifier.testTag("historyDeleteRecording-${entry.id}"),
    ) { Text(stringResource(R.string.history_delete_recording)) }
    if (confirming) {
        AlertDialog(
            onDismissRequest = { confirming = false },
            text = {
                Text(
                    if (references > 0) stringResource(R.string.history_recording_shared, references)
                    else stringResource(R.string.history_delete_recording_warning),
                )
            },
            confirmButton = {
                TextButton(
                    onClick = { confirming = false; onRemove() },
                    enabled = enabled,
                    modifier = Modifier.testTag("historyDeleteRecordingConfirm"),
                ) {
                    Text(stringResource(if (references > 0) R.string.history_unlink else R.string.action_delete))
                }
            },
            dismissButton = {
                TextButton(onClick = { confirming = false }, modifier = Modifier.testTag("historyDeleteRecordingCancel")) {
                    Text(stringResource(R.string.action_cancel))
                }
            },
        )
    }
}

@Composable
private fun CleanupReview(id: String, raw: String, polished: String) {
    var open by remember(raw, polished) { mutableStateOf(false) }
    var index by remember(raw, polished) { mutableStateOf(0) }
    TextButton(onClick = { open = !open }, modifier = Modifier.testTag("historyCleanupChanges-$id")) {
        Text(stringResource(if (open) R.string.history_hide_changes else R.string.history_show_changes))
    }
    if (!open) return
    val changes by produceState<List<HistoryCleanupDiff.Change>?>(null, raw, polished) {
        value = withContext(Dispatchers.Default) { HistoryCleanupDiff.changes(raw, polished) }
    }
    val edits = changes ?: return
    val change = edits.getOrNull(index)
    Text(
        if (change == null) stringResource(R.string.history_no_changes) else stringResource(
            R.string.history_change, index + 1, edits.size, change.position, change.before, change.after,
        ),
        modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
    )
    if (edits.size > 1) {
        TextButton(onClick = { index = (index + 1) % edits.size }, modifier = Modifier.testTag("historyNextChange-$id")) {
            Text(stringResource(R.string.history_next_change))
        }
    }
}
