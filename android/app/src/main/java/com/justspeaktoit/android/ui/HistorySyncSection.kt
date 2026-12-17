package com.justspeaktoit.android.ui

import android.text.format.DateUtils
import androidx.annotation.StringRes
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.material3.Button
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import com.justspeaktoit.android.R
import com.justspeaktoit.android.sync.HistorySyncAvailability
import com.justspeaktoit.android.sync.HistorySyncProblem
import com.justspeaktoit.android.sync.HistorySyncStatus

/** Opt-in iCloud History sync through CloudKit Web Services, as on Windows and Linux. */
@Composable
internal fun HistorySyncSection(status: HistorySyncStatus, actions: SettingsActions) {
    if (status.availability == HistorySyncAvailability.Available) {
        Text(stringResource(R.string.settings_history_sync_note), style = MaterialTheme.typography.bodyMedium)
    }
    val lines = status.displayLines()
    val message = lines.message?.let { stringResource(it) }
    val lastSuccess = lines.lastSuccessMs?.let {
        stringResource(
            R.string.settings_history_sync_synced_at,
            DateUtils.formatDateTime(LocalContext.current, it, DateUtils.FORMAT_SHOW_DATE or DateUtils.FORMAT_SHOW_TIME),
        )
    }
    Text(
        listOfNotNull(message, lastSuccess).joinToString("\n"),
        style = MaterialTheme.typography.bodyLarge,
        color = if (status.problem != null) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurface,
        modifier = Modifier
            .testTag(AutomationIds.SETTINGS_HISTORY_SYNC_STATUS)
            .semantics { liveRegion = LiveRegionMode.Polite },
    )
    if (status.availability != HistorySyncAvailability.Available) return
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        if (status.signedIn) {
            Button(
                onClick = actions.onSyncHistoryNow,
                enabled = !status.syncing,
                modifier = Modifier.testTag(AutomationIds.SETTINGS_HISTORY_SYNC_NOW),
            ) {
                Text(stringResource(R.string.settings_history_sync_now))
            }
            OutlinedButton(
                onClick = actions.onSignOutOfHistorySync,
                modifier = Modifier.testTag(AutomationIds.SETTINGS_HISTORY_SYNC_SIGN_OUT),
            ) {
                Text(stringResource(R.string.settings_history_sync_sign_out))
            }
        } else {
            Button(
                onClick = actions.onSignInToHistorySync,
                enabled = !status.signingIn,
                modifier = Modifier.testTag(AutomationIds.SETTINGS_HISTORY_SYNC_SIGN_IN),
            ) {
                Text(stringResource(R.string.settings_history_sync_sign_in))
            }
        }
    }
    if (status.signedIn) {
        Text(stringResource(R.string.settings_history_sync_sign_out_note), style = MaterialTheme.typography.bodySmall)
    }
    Text(stringResource(R.string.settings_history_sync_restore_note), style = MaterialTheme.typography.bodySmall)
}

internal data class HistorySyncLines(@StringRes val message: Int?, val lastSuccessMs: Long?)

internal fun HistorySyncStatus.displayLines(): HistorySyncLines {
    val message = when {
        problem != null -> problemMessage(problem)
        availability == HistorySyncAvailability.MissingToken -> R.string.settings_history_sync_not_configured
        availability == HistorySyncAvailability.Misconfigured -> R.string.settings_history_sync_misconfigured
        signingIn -> R.string.settings_history_sync_signing_in
        !signedIn -> R.string.settings_history_sync_off
        syncing -> R.string.settings_history_sync_syncing
        lastSuccessfulSyncMs == null -> R.string.settings_history_sync_waiting
        else -> null
    }
    val showLast = availability == HistorySyncAvailability.Available && (signedIn || problem != null)
    return HistorySyncLines(message, lastSuccessfulSyncMs.takeIf { showLast })
}

@StringRes
private fun problemMessage(problem: HistorySyncProblem): Int = when (problem) {
    HistorySyncProblem.SignInNotOffered -> R.string.history_sync_problem_sign_in_not_offered
    HistorySyncProblem.UntrustedSignInPage -> R.string.history_sync_problem_untrusted_page
    HistorySyncProblem.SignInTimedOut -> R.string.history_sync_problem_sign_in_timed_out
    HistorySyncProblem.CallbackUnavailable -> R.string.history_sync_problem_callback_unavailable
    HistorySyncProblem.BrowserUnavailable -> R.string.history_sync_problem_browser_unavailable
    HistorySyncProblem.SignedOut -> R.string.history_sync_problem_signed_out
    HistorySyncProblem.Network -> R.string.history_sync_problem_network
    HistorySyncProblem.Server -> R.string.history_sync_problem_server
    HistorySyncProblem.ChangesNotSaved -> R.string.history_sync_problem_changes_not_saved
    HistorySyncProblem.Incomplete -> R.string.history_sync_problem_incomplete
    HistorySyncProblem.Storage -> R.string.history_sync_problem_storage
    HistorySyncProblem.Unknown -> R.string.history_sync_problem_unknown
}
