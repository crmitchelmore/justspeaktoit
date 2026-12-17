package com.justspeaktoit.android.cloud

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Mirrors `Tests/SpeakCoreTests/SpeakerDiarizationTests.swift` for the shared naming rules. */
class SpeakerTranscriptTest {
    private fun JSONArray.objects() = (0 until length()).map { getJSONObject(it) }

    @Test
    fun testSharedSpeakerTurns_matchFormattingNamingAndCleanup() {
        val fixture = JSONObject(RepoSources.fixture("speaker-turns/parity.json"))
        for (example in fixture.getJSONArray("format").objects()) {
            val pieces = example.getJSONArray("pieces").objects().map {
                SpeakerTranscript.Piece(if (it.has("speaker")) it.getString("speaker") else null, it.getString("text"))
            }
            val expected = if (example.isNull("labelled")) null else example.getString("labelled")
            assertEquals(expected, SpeakerTranscript.labelled(pieces))
        }
        for (example in fixture.getJSONArray("transcripts").objects()) {
            val raw = example.getString("raw")
            val labels = example.getJSONArray("labels")
            assertEquals((0 until labels.length()).map(labels::getString), SpeakerTranscript.speakers(raw))
            assertEquals(example.getString("renamed"), SpeakerTranscript.renaming("Speaker 1", "Ana", raw))
            assertEquals(example.getString("kept"), SpeakerTranscript.keepingTurns(raw, example.getString("cleaned")))
        }
    }

    @Test
    fun testLabelled_numbersSpeakersByFirstAppearanceAndLeavesOneVoiceUnlabelled() {
        val pieces = listOf(
            SpeakerTranscript.Piece("b", "Hi"),
            SpeakerTranscript.Piece("a", " hello"),
            SpeakerTranscript.Piece(null, "."),
            SpeakerTranscript.Piece("b", " bye"),
        )
        assertEquals("Speaker 1: Hi\nSpeaker 2: hello.\nSpeaker 1: bye", SpeakerTranscript.labelled(pieces))
        assertNull(SpeakerTranscript.labelled(listOf(SpeakerTranscript.Piece("a", "solo"))))
    }

    @Test
    fun testMergeWarning_matchesTrimmedNameAndYouButNotCurrentLabel() {
        val labels = listOf("Speaker 1", "You", "Ana")
        assertTrue(SpeakerTranscript.wouldMerge("Speaker 1", " Ana ", labels))
        assertTrue(SpeakerTranscript.wouldMerge("Speaker 1", SpeakerTranscript.YOU_NAME, labels))
        assertFalse(SpeakerTranscript.wouldMerge("Speaker 1", "Speaker 1", labels))
        assertFalse(SpeakerTranscript.wouldMerge("Speaker 1", "ana", labels))
    }

    @Test
    fun testRenamingAndNamingCandidates_matchSpeakCore() {
        val text = "Speaker 1: a\nSpeaker 2: b"
        assertEquals("Speaker 1: a\nYou: b", SpeakerTranscript.renaming("Speaker 2", SpeakerTranscript.YOU_NAME, text))
        assertEquals(text, SpeakerTranscript.renaming("Speaker 2", "Bad: name", text))
        assertEquals(listOf("Speaker 1", "Speaker 2"), SpeakerTranscript.namingCandidates(text, null, false))
        assertTrue(SpeakerTranscript.namingCandidates("Note: buy\nReminder: call", null, false).isEmpty())
        assertEquals(listOf("You", "Bob"), SpeakerTranscript.namingCandidates("You: hi\nBob: yo", null, false))
    }

    @Test
    fun testHistory_preservesLegacyMatchesButNotUnrecognisedStreams() {
        val legacy = listOf(
            "assemblyai/universal-3-pro", "azure/mai-transcribe-1.5", "deepgram/nova-2",
            "elevenlabs/scribe_v1", "gladia/legacy", "revai/legacy", "speechmatics/legacy",
            "mistral/voxtral-mini-latest", "mistral/voxtral-mini-transcribe-3-0", "mistral/voxtral-small-transcribe-3-0",
            "modulate/velma-2-stt-batch", "modulate/velma-2-stt-streaming", "soniox/stt-async-v6",
            "google/gemini-3.5-transcribe", "openai/gpt-4o-transcribe-diarize", "xai/speech-to-text",
        )
        legacy.forEach { assertTrue(it, SpeakerTranscript.labelsSpeakers(it)) }
        assertTrue(SpeakerTranscript.labelsSpeakers("deepgram/nova-3-streaming"))
        assertFalse(SpeakerTranscript.labelsSpeakers("deepgram/flux-streaming"))
        assertFalse(SpeakerTranscript.labelsSpeakers("openai/gpt-4o-transcribe"))
        assertFalse(SpeakerTranscript.labelsSpeakers(null))
    }

    @Test
    fun testKeepingTurns_restoresLabelsOrFallsBackToRaw() {
        val raw = "Speaker 1: hello there\nSpeaker 2: hi"
        assertEquals("Speaker 1: Hello there.\nSpeaker 2: Hi.", SpeakerTranscript.keepingTurns(raw, "Hello there.\nHi."))
        assertEquals(raw, SpeakerTranscript.keepingTurns(raw, "Hello there. Hi."))
        assertEquals(raw, SpeakerTranscript.keepingTurns(raw, "Speaker 2: Hi.\nSpeaker 1: Hello there."))
        assertEquals("Just words.", SpeakerTranscript.keepingTurns("just words", "Just words."))
        assertTrue(CleanupPolicy.userMessage(raw).contains(GeneratedCloudCatalog.CLEANUP_SPEAKER_TURNS_RULE))
    }
}
