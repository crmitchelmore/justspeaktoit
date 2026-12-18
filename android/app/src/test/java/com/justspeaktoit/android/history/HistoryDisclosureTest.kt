package com.justspeaktoit.android.history

import com.justspeaktoit.android.assertJsonEquals
import com.justspeaktoit.android.diagnostics.IssueEnvironment
import com.justspeaktoit.android.diagnostics.IssueFacts
import com.justspeaktoit.android.diagnostics.IssueReport
import com.justspeaktoit.android.sync.HistoryRecordCodec
import com.justspeaktoit.android.sync.HistorySyncProjection
import com.justspeaktoit.android.sync.SyncableHistoryEntry
import com.justspeaktoit.android.transfer.HistoryRecords
import java.lang.reflect.Modifier
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class HistoryDisclosureTest {
    // No desktop automation server on Android. Each list names possible outputs, not whole values.
    private data class Rule(val sync: List<String>, val archive: Archive, val diagnostics: List<String>)
    private enum class Archive { Both, HistoryOnly, Never }

    private val rules = mapOf(
        "id" to Rule(listOf("entryID"), Archive.Both, emptyList()),
        "createdAtMs" to Rule(listOf("createdAt"), Archive.Both, emptyList()),
        "mode" to Rule(listOf("model"), Archive.Both, listOf("context")),
        "model" to Rule(listOf("model"), Archive.Both, listOf("context", "recordedModels")),
        "status" to Rule(emptyList(), Archive.Both, listOf("failures")),
        "text" to Rule(listOf("rawTranscription", "postProcessedText", "wordCount"), Archive.HistoryOnly, emptyList()),
        "failure" to Rule(emptyList(), Archive.HistoryOnly, listOf("failures")),
        "cleanedUp" to Rule(listOf("rawTranscription", "postProcessedText"), Archive.Both, emptyList()),
        "audioPath" to Rule(emptyList(), Archive.Never, emptyList()),
        "rawText" to Rule(listOf("rawTranscription"), Archive.Never, emptyList()),
        "durationSeconds" to Rule(listOf("duration"), Archive.Never, emptyList()),
        "originPlatform" to Rule(listOf("originPlatform"), Archive.Never, emptyList()),
    )
    private val entry = HistoryEntry(
        id = "fbed0000-0000-4000-8000-000000000123", createdAtMs = 1_700_000_000_000,
        mode = "Cloud", model = "private/model", status = HistoryStatus.Completed,
        text = "Selected text", failure = "private failure", cleanedUp = true,
        audioPath = "private/path.wav", rawText = "raw original words", durationSeconds = 3.5,
        originPlatform = "linux",
    )

    @Test
    fun testLocalFieldsRequireReviewEvenIfNotEncoded() {
        val stored = HistoryEntry::class.java.declaredFields
            .filterNot { it.isSynthetic || Modifier.isStatic(it.modifiers) }.map { it.name }.toSet()
        assertEquals(rules.keys, stored)
        val encoded = JSONObject(HistoryCodec.encode(listOf(entry))).getJSONArray("entries").getJSONObject(0)
        assertEquals(rules.keys, encoded.keys().asSequence().toSet())
        assertEquals(entry, HistoryCodec.decode(HistoryCodec.encode(listOf(entry))).single())
    }

    @Test
    fun testSyncProjectsOnlyCompletedTextAndNineWireFields() {
        val failed = entry.copy(status = HistoryStatus.Failed)
        assertFalse(HistorySyncProjection.isSyncable(failed))
        assertTrue(HistorySyncProjection.isSyncable(entry))
        val synced = HistorySyncProjection.entry(entry, updatedAtMs = 1_700_000_000_100)
        val assignments = HistoryRecordCodec.assignments(synced)
        assertEquals(rules.values.flatMap { it.sync }.toSet() + "updatedAt", assignments.map { it.first }.toSet())
        assertEquals(
            SyncableHistoryEntry(
                entry.id.uppercase(), entry.createdAtMs, "raw original words", "Selected text",
                "private/model", 3.5, 2, "linux", 1_700_000_000_100,
            ),
            synced,
        )
        val original = HistorySyncProjection.entry(entry.copy(cleanedUp = false), updatedAtMs = synced.updatedAtMs)
        assertEquals(synced.copy(rawTranscription = entry.text, postProcessedText = null), original)
    }

    @Test
    fun testHistoryAndAudioOnlyArchiveDifferentValues() {
        for (cleaned in listOf(true, false)) {
            val local = entry.copy(cleanedUp = cleaned)
            val encoded = JSONObject(HistoryCodec.encode(listOf(local))).getJSONArray("entries").getJSONObject(0)
            for (audioOnly in listOf(false, true)) {
                val value = HistoryRecords.value(local, HistoryRecords.exportId(local.id), audioOnly)
                val selected = if (cleaned) "postProcessedTranscription" else "rawTranscription"
                val expected = JSONObject(
                    """
                    {
                      "id":"${entry.id.uppercase()}", "createdAt":"2023-11-14T22:13:20Z", "updatedAt":"2023-11-14T22:13:20Z",
                      "modelsUsed":["private/model"], "modelUsages":[{"modelIdentifier":"private/model","phase":"batch"}],
                      "recordingDuration":0, "networkExchanges":[], "events":[], "phaseTimestamps":{}, "errors":[],
                      "trigger":{"gesture":"uiButton","hotKeyDescription":"Android dictation","outputMethod":"none"},
                      "androidHistory":{"mode":"Cloud","status":"Completed","cleanedUp":$cleaned,"createdAtMs":1700000000000}
                    }
                    """.trimIndent(),
                )
                if (!audioOnly) {
                    expected.put(selected, local.text)
                    expected.getJSONObject("androidHistory").put("failure", local.failure)
                }
                assertJsonEquals(expected, value)
                for ((field, rule) in rules) {
                    if (rule.archive == Archive.Never || (audioOnly && rule.archive == Archive.HistoryOnly)) {
                        assertFalse(field, value.toString().contains(encoded.get(field).toString()))
                    }
                }
            }
        }
    }

    @Test
    fun testDiagnosticsExcludePrivateValuesAndUnknownFailureText() {
        val failed = entry.copy(status = HistoryStatus.Failed)
        val facts = IssueFacts.forHistory(failed, IssueEnvironment(), emptySet())
        val report = IssueReport.build(facts)
        val json = JSONObject(report.json)
        val envelope = setOf("schemaVersion", "contextState", "environment", "omittedSections", "truncated", "timeline")
        assertEquals(rules.values.flatMap { it.diagnostics }.toSet(), json.keys().asSequence().toSet() - envelope)
        assertEquals("customOrUnknown", json.getJSONObject("context").getJSONObject("model").getString("classification"))
        assertEquals("unknown", json.getJSONArray("failures").getJSONObject(0).getString("code"))
        for (value in listOf("private", entry.id, entry.text, entry.createdAtMs.toString(), "raw original words", "linux")) {
            assertFalse(value, report.json.contains(value))
        }
    }
}
