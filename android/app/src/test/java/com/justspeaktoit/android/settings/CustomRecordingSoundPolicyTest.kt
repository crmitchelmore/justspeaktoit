package com.justspeaktoit.android.settings

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class CustomRecordingSoundPolicyTest {
    @Test
    fun acceptsShortMonoAndStereoSoundsInEachFormat() {
        for (ext in listOf("wav", "OGG", "mp3")) {
            for (channels in 1..2) {
                assertNull(CustomRecordingSoundPolicy.validate(ext, 40_000, 400, channels))
            }
        }
    }

    @Test
    fun acceptsTheCapWithANoteAboveTheRecommendation() {
        val note = CustomRecordingSoundPolicy.validate("wav", 400_000, 2_000, 2)
        assertTrue(note.orEmpty(), note.orEmpty().contains("Under 1 second"))
    }

    @Test
    fun refusesEachLimitWithAClearMessage() {
        val refused = listOf(
            { CustomRecordingSoundPolicy.validate("m4a", 1_000, 500, 1) } to "Choose a WAV, OGG or MP3 file",
            { CustomRecordingSoundPolicy.validate("wav", 0, 500, 1) } to "empty",
            { CustomRecordingSoundPolicy.validate("wav", 1_048_577, 500, 1) } to "Keep it under 1 MB",
            { CustomRecordingSoundPolicy.validate("wav", 1_000, 20, 1) } to "too short",
            { CustomRecordingSoundPolicy.validate("wav", 1_000, 2_100, 1) } to "lasts 2.1 seconds",
            { CustomRecordingSoundPolicy.validate("wav", 1_000, 500, 6) } to "mono or stereo",
        )
        for ((call, expected) in refused) {
            val error = assertThrows(CustomSoundException::class.java) { val _ = call() }
            assertTrue(error.message.orEmpty(), error.message.orEmpty().contains(expected))
        }
    }

    @Test
    fun labelsSecondsLikeSpeakCore() {
        assertEquals("1 second", CustomRecordingSoundPolicy.secondsLabel(1_000))
        assertEquals("1.5 seconds", CustomRecordingSoundPolicy.secondsLabel(1_480))
        assertEquals("2 seconds", CustomRecordingSoundPolicy.secondsLabel(2_000))
    }
}
