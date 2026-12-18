import Foundation

/// Android Settings sections. Titles equal the English string resources the
/// Settings screen renders. One entry per cloud model and provider key is added
/// at runtime from the app's `CloudCatalog`.
extension SettingsSearchCatalog {
    static let androidEntries: [SettingsSearchEntry] = [
        SettingsSearchEntry(
            id: "android.cloudModel", title: "Cloud transcription model", section: .transcription,
            systemImage: "waveform",
            summary: "The cloud model used when dictating in cloud mode.",
            keywords: ["transcription model", "model picker", "openai", "deepgram", "whisper", "provider"],
            settingKeys: ["cloud_model"], platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.cloudModel.openRouter", title: "Browse OpenRouter models…", section: .transcription,
            systemImage: "magnifyingglass",
            summary: "Browse OpenRouter's audio-input models for batch transcription, with prices and details.",
            keywords: [
                "openrouter", "browse openrouter models", "openrouter transcription", "audio models",
                "speech to text models", "transcription browser", "model pricing", "gemini", "voxtral"
            ],
            settingKeys: ["cloud_model"], platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.downloadedModels", title: "Downloaded models", section: .transcription,
            systemImage: "arrow.down.circle",
            summary: "Download Whisper, Parakeet or Cohere models to transcribe on the phone, "
                + "without a key or network.",
            keywords: [
                "downloaded models", "local model", "whisper", "whisper.cpp", "parakeet", "tdt", "ggml",
                "cohere", "transcribe.cpp", "gguf",
                "download", "offline",
                "private", "on device", "remove model", "storage", "wi-fi", "mobile data"
            ],
            settingKeys: ["downloadedTranscriptionModel", "downloadedModelsOnMobileData"], platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.language", title: "Dictation language", section: .transcription,
            systemImage: "globe",
            summary: "The language you speak. Automatic uses the phone's language.",
            keywords: ["language", "locale", "spoken language", "accent", "english", "spanish", "french", "german"],
            settingKeys: ["preferredLocale"], platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.personalCorrections", title: "Personal corrections", section: .corrections,
            systemImage: "character.book.closed",
            summary: "Words the recogniser gets wrong and how to write them; also sent to cloud models as vocabulary.",
            keywords: [
                "vocabulary", "dictionary", "custom words", "names", "spelling", "replace", "lexicon",
                "keyterms", "jargon"
            ],
            settingKeys: ["personal_corrections"], platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.learnedCorrections", title: "Learned corrections", section: .corrections,
            systemImage: "text.badge.checkmark",
            summary: "Learn corrections from your edits to text the keyboard typed, and review the suggestions.",
            keywords: [
                "learn", "learning", "auto-correct", "autocorrect", "auto corrections", "suggestions", "edits",
                "threshold", "dismiss"
            ],
            settingKeys: ["autoCorrectionsEnabled", "autoCorrectionsPromotionThreshold", "autoCorrectionCandidates"],
            platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.readAloudVoice", title: "Read aloud voice", section: .voiceOutput,
            systemImage: "speaker.wave.3",
            summary: "The voice that reads transcripts aloud: the phone's text-to-speech or a cloud voice.",
            keywords: [
                "voice output", "text to speech", "tts", "speak", "read aloud", "voice", "elevenlabs", "azure",
                "deepgram", "cartesia", "gemini", "groq", "speechmatics", "soniox"
            ],
            settingKeys: ["readAloudVoice"], platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.pronunciation", title: "Pronunciation dictionary", section: .pronunciation,
            systemImage: "character.book.closed",
            summary: "Words read aloud differently from how they are written, such as names and acronyms.",
            keywords: [
                "pronunciation dictionary", "pronounce", "say as", "read aloud", "acronyms", "names",
                "text to speech", "tts", "regex"
            ],
            settingKeys: ["pronunciationDictionary"], platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.spokenFormatting", title: "Spoken punctuation and lists", section: .transcription,
            systemImage: "textformat",
            summary: "Choose a dictation style for the app and keyboard. Runs on this phone before cleanup.",
            keywords: ["dictation style", "spoken formatting", "email", "handles", "bullets", "new line"]
                + DictationStylePreset.allCases.map(\.displayName),
            settingKeys: [ApplicationPreferenceKey.spokenFormattingEnabled.rawValue,
                          ApplicationPreferenceKey.dictationStylePreset.rawValue], platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.cleanup", title: "Clean up transcripts", section: .postProcessing,
            systemImage: "wand.and.stars",
            summary: "Send the final transcript to the chosen cleanup model to fix punctuation and filler words.",
            keywords: [
                "post-processing", "polish", "cleanup", "llm", "openrouter", "grammar", "cleanup model",
                "anthropic", "claude", "openai", "gemini", "groq", "mistral", "browse openrouter models",
                "openrouter models", "model browser", "model pricing", "zero listed prices",
                "discover models", "model discovery", "live models", "newest models", "gemini nano", "nano",
                "on-device cleanup", "on this phone", "offline cleanup", "local cleanup", "private cleanup", "aicore"
            ],
            settingKeys: ["cleanup_enabled", "cleanup_model", "cleanupModelDiscoveryEnabled"], platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.downloadedCleanup", title: "Downloaded cleanup models", section: .postProcessing,
            systemImage: "arrow.down.circle",
            summary: "Download a small language model to clean up transcripts on the phone, without a key or network.",
            keywords: [
                "downloaded cleanup", "local cleanup", "local llm", "llama", "llama.cpp", "gguf", "qwen",
                "smollm", "on device", "offline", "private", "post-processing", "remove model", "storage"
            ],
            settingKeys: ["localCleanupModel"], platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.cleanupPrompt", title: "Cleanup prompt", section: .postProcessing,
            systemImage: "text.quote",
            summary: "Replace the built-in cleanup instructions with your own system prompt.",
            keywords: [
                "custom prompt", "system prompt", "instructions", "post-processing prompt", "polish prompt",
                "tone", "style", "formatting"
            ],
            settingKeys: ["postProcessingSystemPrompt"], platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.profiles", title: "Dictation profiles", section: .profiles,
            systemImage: "person.crop.rectangle.stack",
            summary: "Named sets of cloud model, language and cleanup settings, chosen in the app or the keyboard.",
            keywords: [
                "profile", "profiles", "power mode", "preset", "mode", "work", "personal", "context",
                "per app", "custom prompt"
            ],
            settingKeys: ["dictationProfiles", "activeDictationProfileID"], platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.keepAudio", title: "Keep audio when a recording is cancelled", section: .general,
            systemImage: "xmark.bin",
            summary: "Keep cancelled cloud recordings in History so you can transcribe them later.",
            keywords: ["keep audio", "cancel", "discard", "delete recording", "cancelled recording"],
            settingKeys: ["keepAudioOnCancel"], platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.keepRecordings", title: "Keep recordings in History", section: .general,
            systemImage: "waveform.circle",
            summary: "Keep finished cloud recordings with their History entry to play back or transcribe again.",
            keywords: ["recordings", "audio files", "playback", "play recording", "listen", "keep audio", "storage"],
            settingKeys: ["keepRecordingsInHistory"], platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.recordingSounds", title: "Recording sounds", section: .general,
            systemImage: "speaker.wave.2",
            summary: "Start and stop sounds, their profile and volume, or your own custom sounds.",
            keywords: [
                "play start/stop sounds", "sound profile", "chime", "beep", "volume", "mute sounds",
                "custom sound", "own sound", "choose sound file"
            ],
            settingKeys: ["recordingSoundsEnabled", "recordingSoundProfile", "recordingSoundVolume"],
            platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.microphone", title: "Microphone", section: .general,
            systemImage: "mic",
            summary: "Choose the microphone Cloud recordings use: built-in, wired, USB or Bluetooth.",
            keywords: ["input device", "microphone", "mic", "headset", "bluetooth", "usb", "external microphone"],
            settingKeys: ["preferredAudioInputUID"], platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.silenceDetection", title: "Stop recording after silence", section: .general,
            systemImage: "waveform.slash",
            summary: "Stop a Cloud recording and transcribe it once you have been quiet for a set time.",
            keywords: ["silence", "auto stop", "automatic stop", "pause", "quiet", "threshold", "hands-free"],
            settingKeys: ["silenceDetectionEnabled", "silenceThreshold", "silenceDuration"], platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.handsFree", title: "Hands-free dictation", section: .general,
            systemImage: "waveform.badge.mic",
            summary: "Listen for speech in Cloud mode, record from just before you speak and stop when you go quiet.",
            keywords: [
                "hands-free", "hands free", "voice activation", "voice activated", "sound activated",
                "automatic start", "pre-roll", "listen", "VAD"
            ],
            settingKeys: ["handsFreeDictationEnabled"], platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.keyboardLiveCloud", title: "Dictation keyboard", section: .general,
            systemImage: "keyboard",
            summary: "Let the keyboard stream to your live Cloud model, showing text as you speak.",
            keywords: [
                "keyboard", "IME", "live", "streaming", "cloud", "BYOK", "partial", "real-time",
                "use live cloud models in the keyboard"
            ],
            settingKeys: ["keyboardLiveCloudEnabled"], platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.appearance", title: "Appearance", section: .general, systemImage: "paintpalette",
            summary: "Light, dark or the phone's theme, and wallpaper colours on Android 12 and later.",
            keywords: [
                "theme", "dark mode", "light mode", "night mode", "dynamic colour", "dynamic color",
                "material you", "wallpaper colours"
            ],
            settingKeys: ["appearance", "dynamicColor"], platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.historySync", title: "History sync", section: .general,
            systemImage: "icloud",
            summary: "Sign in to iCloud to sync History with your Mac, iPhone, iPad, Windows and Linux devices.",
            keywords: ["icloud", "cloudkit", "sync history", "apple account", "apple id", "sign in", "sign out"],
            platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.sendToMac", title: "Send to Mac", section: .general,
            systemImage: "desktopcomputer",
            summary: "Pair with a Mac on the same network, then send a transcript from History to paste on it.",
            keywords: [
                "send to mac", "pair", "pairing code", "six-digit code", "forget mac", "paste on mac",
                "bonjour", "local network", "desktop", "transfer"
            ],
            platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.resourcesInUse", title: "System resources in use", section: .general,
            systemImage: "gauge.with.dots.needle.33percent",
            summary: "See what the app holds now, such as the microphone or a cloud request, and release it.",
            keywords: [
                "status", "resources", "microphone in use", "mic stuck", "release", "release everything",
                "stop recording", "orange dot", "privacy indicator"
            ],
            platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.apiKeys", title: "API keys", section: .apiKeys, systemImage: "key.fill",
            summary: "Add or remove provider keys, encrypted with the Android Keystore, and check account balances.",
            keywords: [
                "credentials", "token", "keystore", "openrouter key", "openai key", "deepgram key", "balance",
                "credit", "billing", "azure region", "azure endpoint", "resource endpoint", "alibaba workspace",
                "alibaba region", "stepfun region"
            ],
            platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.configTransfer", title: "Export and import", section: .dataMigration,
            systemImage: "archivebox",
            summary: "Save settings, profiles, corrections and History to a file, or import one from another device.",
            keywords: [
                "backup", "export", "import", "restore", "zip", "migrate", "transfer settings",
                "move to new phone"
            ],
            platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.privacy", title: "Privacy", section: .about, systemImage: "hand.raised",
            summary: "Choose whether to share anonymous analytics and crash reports. Both start off.",
            keywords: ["privacy", "telemetry", "analytics", "crash reports", "diagnostics", "consent", "opt out"],
            platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.hideAppPreviews", title: "Hide app previews", section: .about, systemImage: "eye.slash",
            summary: "Hide transcripts and settings in Recents.",
            keywords: ["privacy", "app switcher", "recents", "screenshot", "shield", "history", "credentials"],
            settingKeys: ["hideAppPreviews"], platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.cloudSharing", title: "AI providers you allowed", section: .about,
            systemImage: "arrow.up.circle",
            summary: "The cloud AI providers you allowed to receive your audio or text. Withdraw any of them.",
            keywords: [
                "ai providers", "third-party ai", "consent", "withdraw consent", "data sharing", "cloud",
                "privacy policy"
            ],
            settingKeys: ["cloudSharingConsent"], platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.analytics", title: "Share anonymous analytics", section: .about,
            systemImage: "chart.bar",
            summary: "Off until you turn it on. Sends typed usage events to PostHog EU, never transcripts or audio.",
            keywords: ["analytics", "telemetry", "tracking", "usage data", "posthog", "opt out", "opt in"],
            settingKeys: ["analyticsConsent"], platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.diagnostics", title: "Send crash reports and diagnostics", section: .about,
            systemImage: "ladybug",
            summary: "Off until you turn it on. Sends crash reports to Sentry EU, never transcripts or audio.",
            keywords: ["crash reports", "diagnostics", "sentry", "errors", "bug reports", "opt out", "telemetry"],
            settingKeys: ["diagnosticsConsent"], platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.tipJar", title: "Support development", section: .about, systemImage: "heart.fill",
            summary: "Leave an optional tip through Google Play. Tips don't unlock features.",
            keywords: ["tip jar", "tip", "donate", "support", "buy me a coffee", "google play", "purchase"],
            platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.troubleshooting", title: "Troubleshooting", section: .troubleshooting,
            systemImage: "wrench.and.screwdriver",
            summary: "Find what's stopping dictation and fix it.",
            keywords: [
                "troubleshoot", "not working", "permissions", "microphone", "speech recognition", "api key",
                "rejected key", "keyboard", "on-device model", "download model", "fix"
            ],
            platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.setupGuide", title: "Setup guide", section: .general,
            systemImage: "sparkles",
            summary: "Run the first-run setup again: microphone, speech route, keyboard, tile and a test dictation.",
            keywords: [
                "onboarding", "setup", "first run", "welcome", "tutorial", "get started", "permissions",
                "keyboard", "quick settings tile", "test dictation"
            ],
            settingKeys: ["hasCompletedOnboarding"], platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.privacyPolicy", title: "Privacy policy", section: .about,
            systemImage: "hand.raised",
            summary: "Open the Just Speak to It privacy policy on the website.",
            keywords: ["privacy", "data", "policy", "data safety", "what is collected"],
            platforms: .android
        ),
        SettingsSearchEntry(
            id: "android.reportIssue", title: "Report an issue", section: .about,
            systemImage: "ladybug",
            summary: "Preview a GitHub issue draft with privacy-safe diagnostics before you share it.",
            keywords: ["bug", "report", "feedback", "diagnostics", "github", "problem", "support"],
            platforms: .android
        )
    ]

    /// Android groups these entries under a heading other than their section's title, so search
    /// results name the heading people see on screen.
    static let androidSectionTitles: [String: String] = [
        "android.privacy": "Privacy",
        "android.hideAppPreviews": "Privacy",
        "android.analytics": "Privacy",
        "android.diagnostics": "Privacy"
    ]
}

/// The catalogue the Android app reads, as JSON. `SettingsSearchAndroidExportTests`
/// fails when the committed asset is stale; regenerate it with
/// `UPDATE_SETTINGS_SEARCH_ANDROID=1 swift test --filter SettingsSearchAndroidExportTests`.
public enum SettingsSearchAndroidExport {
    public static func json() throws -> Data {
        struct Entry: Encodable {
            let id, title, section, sectionTitle, summary: String
            let keywords, settingKeys: [String]
        }
        struct Document: Encodable {
            let version: Int
            let stopWords: [String]
            let synonyms: [[String]]
            let entries: [Entry]
        }
        let document = Document(
            version: 2,
            stopWords: SettingsSearchIndex.stopWords.sorted(),
            synonyms: SettingsSearchSynonyms.groups,
            entries: SettingsSearchCatalog.entries(for: .android).map {
                Entry(
                    id: $0.id, title: $0.title, section: $0.section.rawValue,
                    sectionTitle: SettingsSearchCatalog.androidSectionTitles[$0.id] ?? $0.section.title,
                    summary: $0.summary, keywords: $0.keywords, settingKeys: $0.settingKeys
                )
            }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(document)
        data.append(0x0A)
        return data
    }
}
