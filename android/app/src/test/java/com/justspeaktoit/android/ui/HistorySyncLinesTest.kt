package com.justspeaktoit.android.ui

import com.justspeaktoit.android.R
import com.justspeaktoit.android.sync.HistorySyncAvailability
import com.justspeaktoit.android.sync.HistorySyncProblem
import com.justspeaktoit.android.sync.HistorySyncStatus
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class HistorySyncLinesTest {
    private val synced = HistorySyncStatus(HistorySyncAvailability.Available, signedIn = true, lastSuccessfulSyncMs = 123L)

    @Test
    fun testProblemAndRetryPreserveLastSuccess() {
        val failed = synced.copy(problem = HistorySyncProblem.Network)
        assertEquals(HistorySyncLines(R.string.history_sync_problem_network, 123L), failed.displayLines())
        assertEquals(HistorySyncLines(R.string.settings_history_sync_syncing, 123L), synced.copy(syncing = true).displayLines())
        assertEquals(HistorySyncLines(null, 123L), synced.displayLines())
    }

    @Test
    fun testFirstFailureAndExplicitSignOutHaveNoSuccessLine() {
        val firstFailure = synced.copy(problem = HistorySyncProblem.Server, lastSuccessfulSyncMs = null)
        assertEquals(HistorySyncLines(R.string.history_sync_problem_server, null), firstFailure.displayLines())
        assertNull(synced.copy(signedIn = false).displayLines().lastSuccessMs)
    }
}
