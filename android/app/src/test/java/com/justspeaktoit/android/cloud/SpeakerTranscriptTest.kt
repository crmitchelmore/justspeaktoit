package com.justspeaktoit.android.cloud

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Mirrors `Tests/SpeakCoreTests/SpeakerDiarizationTests.swift` for the shared naming rules. */
class SpeakerTranscriptTest {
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
    fun testRenamingAndNamingCandidates_matchSpeakCore() {
        val text = "Speaker 1: a\nSpeaker 2: b"
        assertEquals("Speaker 1: a\nYou: b", SpeakerTranscript.renaming("Speaker 2", SpeakerTranscript.YOU_NAME, text))
        assertEquals(text, SpeakerTranscript.renaming("Speaker 2", "Bad: name", text))
        assertEquals(listOf("Speaker 1", "Speaker 2"), SpeakerTranscript.namingCandidates(text, null, false))
        assertTrue(SpeakerTranscript.namingCandidates("Note: buy\nReminder: call", null, false).isEmpty())
        assertEquals(listOf("You", "Bob"), SpeakerTranscript.namingCandidates("You: hi\nBob: yo", null, false))
    }

    @Test
    fun testKeepingTurns_restoresLabelsOrFallsBackToRaw() {
        val raw = "Speaker 1: hello there\nSpeaker 2: hi"
        assertEquals("Speaker 1: Hello there.\nSpeaker 2: Hi.", SpeakerTranscript.keepingTurns(raw, "Hello there.\nHi."))
        assertEquals(raw, SpeakerTranscript.keepingTurns(raw, "Hello there. Hi."))
        assertEquals(raw, SpeakerTranscript.keepingTurns(raw, "Speaker 2: Hi.\nSpeaker 1: Hello there."))
        assertTrue(SpeakerTranscript.labelsSpeakers("deepgram/nova-3"))
        assertTrue(!SpeakerTranscript.labelsSpeakers("openai/gpt-4o-transcribe"))
        assertEquals("Just words.", SpeakerTranscript.keepingTurns("just words", "Just words."))
        assertTrue(CleanupPolicy.userMessage(raw).contains(GeneratedCloudCatalog.CLEANUP_SPEAKER_TURNS_RULE))
    }
}
