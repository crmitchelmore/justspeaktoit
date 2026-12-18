package com.justspeaktoit.android.diagnostics

import com.justspeaktoit.android.assertJsonEquals
import com.justspeaktoit.android.cloud.RepoSources
import com.justspeaktoit.android.dictation.DictationFailure
import com.justspeaktoit.android.history.HistoryEntry
import com.justspeaktoit.android.history.HistoryStatus
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class IssueReportParityTest {
    private val fixture = JSONObject(RepoSources.fixture("privacy/issue-reports.json"))
    private val environment = IssueEnvironment(
        architecture = "arm64",
        channel = "development",
        appVersion = fixture.getString("appVersion"),
        appBuild = fixture.getString("appBuild"),
    )

    @Test
    fun testFrozenReportsMatchSharedAllowlist() {
        val cases = fixture.getJSONArray("cases")
        assertTrue(cases.length() > 0)
        for (index in 0 until cases.length()) {
            val example = cases.getJSONObject(index)
            val input = example.getJSONObject("input")
            val omit = input.getJSONArray("omit")
            val sections = (0 until omit.length()).map { i ->
                IssueReport.Section.entries.single { it.wire == omit.getString(i) }
            }.toSet()
            val report = IssueReport.build(facts(input), sections)
            val actual = JSONObject(report.json)
            val expected = example.getJSONObject("expected")
            expected.optJSONObject("environment")?.put("platform", "android")
            // Android History does not collect timings. No other fields are ignored.
            example.optJSONObject("android")?.let { difference ->
                expected.put("timeline", difference.getJSONArray("timeline"))
                if (difference.has("truncatedTimeline")) {
                    expected.getJSONObject("truncated").put("timeline", difference.getInt("truncatedTimeline"))
                }
            }
            val name = example.getString("name")
            assertJsonEquals(expected, actual, name)
            val truncated = expected.getJSONObject("truncated")
            assertEquals(name, truncated.getInt("recordedModels"), report.truncation.recordedModels)
            assertEquals(name, truncated.getInt("failures"), report.truncation.failures)
        }
    }

    private fun facts(input: JSONObject): IssueFacts {
        val source = input.getString("source")
        if (source == "settings") return IssueFacts.forSettings(environment)
        require(source == "legacy" || source == "history")
        val failed = input.getInt("failures") > 0
        val entry = HistoryEntry(
            id = "private-id", createdAtMs = 1_700_000_000_000, mode = "Cloud", model = input.getString("model"),
            status = if (failed) HistoryStatus.Failed else HistoryStatus.Completed, text = "private transcript",
            failure = if (failed) DictationFailure.TooManyRequests.name else null, audioPath = "private/audio.wav",
        )
        val admission = IssueFacts.forHistory(entry, environment)
        return admission.copy(
            // Native Android entries always have admission; exercise the context-free wire form.
            context = admission.context.takeUnless { source == "legacy" },
            recordedModels = List(input.getInt("models")) { admission.recordedModels.single() },
            failures = List(input.getInt("failures")) { admission.failures.single() },
        )
    }
}
