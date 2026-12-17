package com.justspeaktoit.android.ime

import android.text.InputType
import android.view.inputmethod.EditorInfo
import com.justspeaktoit.android.cloud.GeneratedCloudCatalog
import com.justspeaktoit.android.dictation.ModeAvailability
import com.justspeaktoit.android.dictation.RecognitionMode
import com.justspeaktoit.android.dictation.RecognizerAvailability

/** Pure rules for the dictation keyboard, kept separate so they are unit-tested. */
object KeyboardPolicy {
    /** Dictation is never offered in password fields, so spoken secrets are not sent to a recogniser. */
    fun allowsDictation(inputType: Int): Boolean {
        val variation = inputType and InputType.TYPE_MASK_VARIATION
        return when (inputType and InputType.TYPE_MASK_CLASS) {
            InputType.TYPE_CLASS_TEXT -> variation != InputType.TYPE_TEXT_VARIATION_PASSWORD &&
                variation != InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD &&
                variation != InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD
            InputType.TYPE_CLASS_NUMBER -> variation != InputType.TYPE_NUMBER_VARIATION_PASSWORD
            else -> true
        }
    }

    /**
     * Edits are learned only in ordinary text fields: never in password fields, fields that ask for
     * no suggestions, or fields that ask keyboards not to learn from them (for example incognito tabs).
     */
    fun allowsLearning(inputType: Int, imeOptions: Int): Boolean =
        (inputType and InputType.TYPE_MASK_CLASS) == InputType.TYPE_CLASS_TEXT &&
            allowsDictation(inputType) &&
            (inputType and InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS) == 0 &&
            (imeOptions and EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING) == 0

    /**
     * How long a stopped keyboard session may take to produce its final text, for every route. It
     * matches the speech recogniser's own finalise deadline; a live Cloud stream that has not settled
     * by then fails visibly.
     */
    const val FINISH_TIMEOUT_MS = 10_000L

    /**
     * Picks the keyboard's recogniser. A saved Cloud choice is used only after the user opted the
     * keyboard in to live Cloud models in Settings, and only when the session's Cloud model streams
     * live ([KeyboardCloud.Live]); a batch model is never uploaded instead and returns null, so the
     * keyboard says why rather than switching route. Without the opt-in a Cloud choice is treated as
     * no choice. Automatic never picks Cloud. A Downloaded choice is honoured only when [downloaded] says
     * the chosen Whisper model is on the phone and its estimate fits the keyboard's finish bound
     * ([KeyboardLocalModels.whisperLimitSeconds]); otherwise it is treated as no choice, because the user
     * is waiting in another app's text field and the platform recogniser finishes sooner. An explicit
     * on-device or speech-service choice is honoured and never silently replaced if unusable.
     */
    fun mode(
        chosen: RecognitionMode?,
        options: List<ModeAvailability>,
        cloud: KeyboardCloud = KeyboardCloud.Off,
        downloaded: Boolean = false,
    ): RecognitionMode? {
        if (chosen == RecognitionMode.Cloud && cloud != KeyboardCloud.Off) {
            return RecognitionMode.Cloud.takeIf { cloud == KeyboardCloud.Live }
        }
        if (chosen == RecognitionMode.Downloaded && downloaded) return RecognitionMode.Downloaded
        val platform = options.filter { it.mode !in APP_ONLY_MODES }
        return if (chosen != null && chosen !in APP_ONLY_MODES) {
            chosen.takeIf { mode -> platform.any { it.mode == mode && it.usable } }
        } else {
            RecognizerAvailability.defaultMode(platform)
        }
    }

    /** What the opt-in allows for a session, given whether the session's Cloud model streams live. */
    fun cloud(optedIn: Boolean, liveModel: Boolean): KeyboardCloud = when {
        !optedIn -> KeyboardCloud.Off
        liveModel -> KeyboardCloud.Live
        else -> KeyboardCloud.NotLive
    }

    /**
     * Whether an unavailable keyboard should name the batch Cloud model as the reason: only when the user
     * chose Cloud and the opt-in is on, so an unusable on-device or speech-service choice never blames Cloud.
     */
    fun blamesBatchCloud(chosen: RecognitionMode?, cloud: KeyboardCloud): Boolean =
        chosen == RecognitionMode.Cloud && cloud == KeyboardCloud.NotLive

    /** Modes the keyboard never picks by itself: Cloud (BYOK, opt-in) and Downloaded models (when they fit). */
    private val APP_ONLY_MODES = setOf(RecognitionMode.Cloud, RecognitionMode.Downloaded)

    /**
     * The speech service may send audio to its provider, so it is disclosed before capture unless
     * the user explicitly chose it in the app.
     */
    fun needsDisclosure(mode: RecognitionMode, chosen: RecognitionMode?): Boolean =
        mode == RecognitionMode.SpeechService && chosen != RecognitionMode.SpeechService

    /** Text to commit: a separating space is added when the cursor follows a word. */
    fun textToCommit(transcript: String, before: CharSequence?): String {
        val text = transcript.trim()
        if (text.isEmpty()) return ""
        val last = before?.lastOrNull() ?: return text
        return if (last.isWhitespace() || last in "([{\"'") text else " $text"
    }

    /** SpeakCore's KeyboardTextInsertionFormatter, using the keyboard's local vocabulary for names. */
    internal fun formattedTextToCommit(
        transcript: String,
        before: CharSequence?,
        isProperNoun: (String) -> Boolean,
    ): String {
        val text = transcript.trim()
        if (text.isEmpty() || text.first() in GeneratedCloudCatalog.ATTACHING_PUNCTUATION) return text
        val context = before?.trim { it.isWhitespace() && it != '\n' && it != '\r' }
            ?.trimEnd { it in GeneratedCloudCatalog.CLOSING_WRAPPERS } ?: ""
        val midSentence = context.isNotEmpty() && context.last() !in GeneratedCloudCatalog.SENTENCE_ENDINGS &&
            !(context.length == 1 && context.first() in GeneratedCloudCatalog.OPENING_WRAPPERS)
        val prefix = if (before?.lastOrNull()?.isWhitespace() == false) " " else ""
        if (!midSentence || !text.first().isUpperCase()) return prefix + text
        val word = text.takeWhile { it.isLetterOrDigit() || it == '\'' || it == '’' }
        val preserve = word in GeneratedCloudCatalog.firstPersonPronouns || word.count { it.isUpperCase() } >= 2 ||
            (word.length == 1 && word != "A") || isProperNoun(word)
        return prefix + if (preserve) text else text.replaceFirstChar { it.lowercase() }
    }
}

/** Whether the keyboard may use the app's Cloud (BYOK) mode for a session. */
enum class KeyboardCloud {
    /** The user has not opted the keyboard in, so a Cloud choice is treated as no choice. */
    Off,

    /** Opted in, and the session's Cloud model streams live. */
    Live,

    /** Opted in, but the session's Cloud model is batch only, which the keyboard does not upload. */
    NotLive,
}
