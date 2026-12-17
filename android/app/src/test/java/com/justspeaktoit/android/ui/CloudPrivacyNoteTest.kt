package com.justspeaktoit.android.ui

import com.justspeaktoit.android.R
import com.justspeaktoit.android.cloud.CloudCatalog
import com.justspeaktoit.android.dictation.DictationUiState
import com.justspeaktoit.android.history.Retention
import org.junit.Assert.assertEquals
import org.junit.Test

class CloudPrivacyNoteTest {
    @Test
    fun testPlaybackIsOfferedOnlyForRetainedBatchRecordings() {
        val kept = DictationUiState(
            cloudModel = CloudCatalog.batchTranscriptionModels.first(),
            retention = Retention.Week,
            keepRecordings = true,
        )
        assertEquals(R.string.privacy_cloud_kept, kept.cloudPrivacyNote())
        assertEquals(R.string.privacy_cloud, kept.copy(retention = Retention.Off).cloudPrivacyNote())
        assertEquals(R.string.privacy_cloud, kept.copy(keepRecordings = false).cloudPrivacyNote())
        val live = kept.copy(cloudModel = CloudCatalog.liveTranscriptionModels.first())
        assertEquals(R.string.privacy_cloud_live, live.cloudPrivacyNote())
    }
}
