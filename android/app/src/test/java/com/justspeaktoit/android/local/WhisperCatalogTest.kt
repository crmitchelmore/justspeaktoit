package com.justspeaktoit.android.local

import com.justspeaktoit.android.settings.SettingsSearchAsset
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

class WhisperCatalogTest {
    private val asset by lazy {
        WhisperCatalog.parse(SettingsSearchAsset.locate("app/src/main/assets/${WhisperCatalog.ASSET}").readText())
    }

    @Test
    fun testAsset_offersTheSharedPinsUnderTheirSharedIdentifiers() {
        val whisper = asset.filter { it.decoder == WhisperModel.Decoder.Whisper }
        assertEquals(
            listOf("tiny", "base", "small", "large-v3-turbo").map { "local/whisperkit/$it" },
            whisper.map { it.catalogId },
        )
        asset.forEach { model ->
            assertTrue(model.url, model.url.startsWith("https://huggingface.co/"))
            assertEquals(64, model.sha256.length)
            assertTrue(model.bytes > 0)
            assertTrue(model.provenance.isNotBlank())
        }
        val turbo = whisper.single { it.catalogId.endsWith("large-v3-turbo") }
        assertEquals("q5_0", turbo.quantization)
        assertTrue(whisper.all { it.license == "MIT" })
        assertTrue(whisper.filter { it != turbo }.all { it.minimumDeviceMemoryBytes == null })
        val tdt = asset.filter { it.decoder == WhisperModel.Decoder.ParakeetTDT }
        assertEquals(listOf("v2", "v3").map { "local/fluidaudio/parakeet-tdt-$it" }, tdt.map { it.catalogId })
        assertEquals(listOf(false, true), tdt.map { it.multilingual })
        assertTrue(tdt.all { it.license == "CC-BY-4.0" && "NVIDIA" in it.provenance })
        assertTrue(tdt.all { it.nativeLanguage("es-ES").isEmpty() })
    }

    @Test
    fun testCohere_usesTheExportedLanguagePolicyAndItsOwnDecoder() {
        val cohere = asset.single { it.decoder == WhisperModel.Decoder.CohereTranscribe }
        assertEquals("local/fluidaudio/cohere-transcribe-03-2026", cohere.catalogId)
        assertTrue(cohere.filename.endsWith(".gguf"))
        assertEquals("fr", cohere.nativeLanguage(" FR-ca "))
        assertEquals("zh", cohere.nativeLanguage("zh_Hans"))
        for (tag in listOf(null, "auto", "sv-SE")) assertEquals("en", cohere.nativeLanguage(tag))
    }

    @Test
    fun testOffered_hidesModelsThatNeedMoreMemory_unlessAlreadyDownloaded() {
        for (model in asset.filter { it.decoder != WhisperModel.Decoder.Whisper || it.catalogId.endsWith("turbo") }) {
            val floor = checkNotNull(model.minimumDeviceMemoryBytes)
            assertFalse(model in WhisperCatalog.offered(asset, floor - 1, installed = emptySet()))
            assertTrue(model in WhisperCatalog.offered(asset, floor - 1, installed = setOf(model.catalogId)))
            assertTrue(model in WhisperCatalog.offered(asset, floor, installed = emptySet()))
        }
        assertEquals(asset, WhisperCatalog.offered(asset, Long.MAX_VALUE, installed = emptySet()))
    }

    @Test
    fun testFind_matchesOnlyCatalogueIds() {
        assertEquals("local/whisperkit/base", WhisperCatalog.find(asset, "local/whisperkit/base")?.catalogId)
        assertNull(WhisperCatalog.find(asset, "apple/local/en-GB"))
        assertNull(WhisperCatalog.find(asset, null))
    }

    @Test
    fun testAllowsHost_acceptsExactHostsAndSubdomainsOnly() {
        val model = pinnedModel()
        assertTrue(model.allowsHost("huggingface.co"))
        assertTrue(model.allowsHost("cdn-lfs.HF.co"))
        assertFalse(model.allowsHost("evilhf.co"))
        assertFalse(model.allowsHost("huggingface.co.example.com"))
        assertFalse(model.allowsHost(""))
    }

    @Test
    fun testParse_rejectsUntrustedUrlsMissingPinsAndUnsafeFilenames() {
        fun withField(key: String, value: Any) = JSONObject(SettingsSearchAsset.locate(
            "app/src/main/assets/${WhisperCatalog.ASSET}",
        ).readText()).also { root ->
            root.put("models", JSONArray().put(root.getJSONArray("models").getJSONObject(0).put(key, value)))
        }.toString()
        listOf(
            "url" to "http://huggingface.co/ggml-tiny.bin",
            "url" to "https://example.com/ggml-tiny.bin",
            "sha256" to "abc",
            "decoder" to "unknown",
            "nativeID" to 2,
            "revision" to "main",
            "repository" to "another/whisper.cpp",
            "bytes" to 0,
            "filename" to "../ggml-tiny.bin",
        ).forEach { (key, value) ->
            assertThrows("$key=$value", IllegalArgumentException::class.java) {
                WhisperCatalog.parse(withField(key, value))
            }
        }
    }
}
