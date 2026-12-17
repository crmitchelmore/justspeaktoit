package com.justspeaktoit.android.dictation

import com.justspeaktoit.android.cloud.DictationStylePreset
import org.junit.Assert.assertEquals
import org.junit.Test

class SpokenTextFormatterTest {
    private fun format(text: String, style: DictationStylePreset = DictationStylePreset.Polished) =
        SpokenTextFormatter.format(text, style)

    @Test
    fun testPunctuation_preservesNounsAndEmailComponents() {
        assertEquals("", format("  \n "))
        assertEquals(
            "Hello, world?\n\nHow are you!",
            format("hello comma world question mark new paragraph how are you exclamation point"),
        )
        assertEquals(
            "We had a period of rain and forgot the comma",
            format("we had a period of rain and forgot the comma"),
        )
        assertEquals(
            "Send to ada.lovelace@example.co.uk or @ada",
            format("send to Ada dot Lovelace at Example dot co dot uk or at sign ada"),
        )
    }

    @Test
    fun testLists_numberingRequiresTwoItemsAndNotesConvertsMarkdown() {
        assertEquals("• Buy milk\n• Call Alex", format("bullet point buy milk next bullet call Alex"))
        assertEquals("1. Check tests\n2. Ship alpha", format("number one check tests number 2 ship alpha"))
        assertEquals("Room number one", format("room number one"))
        assertEquals("• First\n• Second", format("- First\n* Second", DictationStylePreset.Notes))
        assertEquals("- First\n* Second", format("- First\n* Second", DictationStylePreset.Verbatim))
    }

    @Test
    fun testCasual_removesOnlyAShortSingleSentencePeriod() {
        fun casual(text: String) = format(text, DictationStylePreset.Casual)
        assertEquals("On my way", casual("on my way full stop"))
        assertEquals("First. Second.", casual("first. second."))
        assertEquals("Wait...", casual("wait ellipsis"))
        val short = "é".repeat(98) + "🌻"
        assertEquals(short.replaceFirstChar { it.uppercase() }, casual("$short."))
        assertEquals("A".repeat(100) + ".", casual("A".repeat(100) + "."))
    }
}
