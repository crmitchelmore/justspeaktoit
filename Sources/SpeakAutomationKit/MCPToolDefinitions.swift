import SpeakCore

extension MCPRequestHandler {
    private static let cappedTimeout: MCPJSONValue = [
        "type": "number", "exclusiveMinimum": 0,
        "description": .string("Positive deadline in seconds, capped at \(Int(AutomationLimits.maxTimeout)).")
    ]

    private static let fileSchema: MCPJSONValue = [
        "type": "object",
        "properties": [
            "path": [
                "type": "string", "minLength": 1, "maxLength": .integer(Int64(AutomationLimits.maxPathLength)),
                "description": .string(
                    "Absolute audio file path (up to \(AutomationLimits.maxPathLength) characters). "
                        + "The app accepts up to \(AutomationLimits.maxAudioFileBytes) bytes; "
                        + "providers may allow less."
                )
            ],
            "timeout_seconds": Self.cappedTimeout
        ],
        "required": ["path"]
    ]

    private static let historySchema: MCPJSONValue = [
        "type": "object",
        "properties": [
            "limit": [
                "type": "integer",
                "minimum": 1,
                "maximum": .integer(Int64(AutomationLimits.maxHistoryLimit)),
                "description": .string("How many entries to return (default \(AutomationLimits.defaultHistoryLimit)).")
            ]
        ]
    ]

    static let toolDefinitions: [MCPToolDefinition] = [
        MCPToolDefinition(
            name: AutomationCommand.awaitTranscript.rawValue,
            description: "Await an identified active local Mac capture. No recording start or phone/Watch sync.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "capture_id": ["type": "string", "format": "uuid"],
                    "since_id": ["type": "string", "format": "uuid"],
                    "timeout_seconds": [
                        "type": "number", "exclusiveMinimum": 0, "maximum": .double(AutomationLimits.maxAwaitTimeout)
                    ]
                ],
                "required": ["capture_id"]
            ]
        ),
        MCPToolDefinition(
            name: AutomationCommand.status.rawValue,
            description: "Report app status and the active local capture identity, when present.",
            inputSchema: ["type": "object", "properties": [:]]
        ),
        MCPToolDefinition(
            name: AutomationCommand.transcribeFile.rawValue,
            description: "Transcribe a local audio file using the user's configured provider.",
            inputSchema: Self.fileSchema
        ),
        MCPToolDefinition(
            name: AutomationCommand.getHistoryToolName,
            description: "Return the most recent transcriptions, newest first.",
            inputSchema: Self.historySchema
        ),
        MCPToolDefinition(
            name: AutomationCommand.startDictation.rawValue,
            description: "Start a dictation session in the app. Idempotent per call id.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "source": [
                        "type": "string",
                        "enum": .array(AudioCaptureSource.allCases.map { .string($0.rawValue) }),
                        "description": .string(
                            "Audio source: mic (default), system, or both. "
                                + "System and mixed capture require macOS 14.2+, Windows or Linux."
                        )
                    ]
                ]
            ]
        ),
        MCPToolDefinition(
            name: AutomationCommand.stopDictation.rawValue,
            description: "Stop dictation. Pass capture_id from start_dictation to protect a replacement.",
            inputSchema: ["type": "object", "properties": ["capture_id": ["type": "string", "format": "uuid"]]]
        ),
        MCPToolDefinition(
            name: AutomationCommand.speakText.rawValue,
            description: "Speak text aloud with the app's voices, or save it as an audio file. "
                + "Returns once playback finishes and the file is complete.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "text": [
                        "type": "string", "maxLength": .integer(Int64(AutomationLimits.maxSpeechCharacters)),
                        "description": "The text to speak."
                    ],
                    "voice": [
                        "type": "string",
                        "description": .string(
                            "Voice ID or name from list_voices. Omit for the app's selected voice. "
                                + "The \"system\" voice and fallback when unconfigured require an on-device voice."
                        )
                    ],
                    "provider": ["type": "string", "description": "Provider ID or name from list_voices."],
                    "model": ["type": "string", "description": "Model ID from list_voices."],
                    "speed": [
                        "type": "number", "minimum": .double(VoiceSynthesisOptions.speedRange.lowerBound),
                        "maximum": .double(VoiceSynthesisOptions.speedRange.upperBound),
                        "description": "Speaking rate; 1 is normal. Checked against the voice."
                    ],
                    "pitch": [
                        "type": "integer", "minimum": .integer(Int64(VoiceSynthesisOptions.pitchRange.lowerBound)),
                        "maximum": .integer(Int64(VoiceSynthesisOptions.pitchRange.upperBound)),
                        "description": "Semitones; only voices with pitch control accept it."
                    ],
                    "quality": [
                        "type": "string", "enum": .array(VoiceSynthesisQuality.allCases.map { .string($0.rawValue) })
                    ],
                    "language": ["type": "string", "description": "automatic or a voice language ID, e.g. en-US."],
                    "path": ["type": "string", "description": "Audio file to write (.wav, .mp3 or .m4a)."],
                    "play": ["type": "boolean", "description": "Play aloud. Defaults to true without a path."],
                    "timeout_seconds": Self.cappedTimeout
                ],
                "required": ["text"]
            ]
        ),
        MCPToolDefinition(
            name: AutomationCommand.listVoices.rawValue,
            description: "List the providers, voices and models speak_text can use: the app's selected "
                + "voice, configured cloud voices and on-device voices.",
            inputSchema: [
                "type": "object",
                "properties": ["provider": ["type": "string", "description": "Only this provider's voices."]]
            ]
        ),
        MCPToolDefinition(
            name: AutomationCommand.getConfiguration.rawValue,
            description: "Read the app's settings with their schema (type, default, allowed values, range, "
                + "platforms). API keys report only whether they are set; secrets are never returned. "
                + "Needs automation turned on in the app.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "keys": [
                        "type": "array", "items": ["type": "string"],
                        "maxItems": .integer(Int64(AutomationLimits.maxConfigurationKeys)),
                        "description": "Only these setting keys."
                    ],
                    "prefix": ["type": "string", "description": "Only setting keys starting with this prefix."]
                ]
            ]
        ),
        MCPToolDefinition(
            name: AutomationCommand.setConfiguration.rawValue,
            description: "Change one or more settings at once. Every change is validated against the schema "
                + "and applied all together or not at all. dry_run only validates. Writes also need "
                + "\"Allow automation to change settings\" turned on in the app.",
            inputSchema: [
                "type": "object",
                "properties": [
                    "changes": [
                        "type": "object",
                        "description": .string(
                            "Setting key to new value, e.g. {\"ttsSpeed\": 1.2}. "
                                + "Use get_configuration for keys and allowed values."
                        )
                    ],
                    "dry_run": ["type": "boolean", "description": "Validate without changing anything."]
                ],
                "required": ["changes"]
            ]
        ),
        MCPToolDefinition(
            name: AutomationCommand.capabilities.rawValue,
            description: "List the running app's supported commands, capture sources, grants and limits.",
            inputSchema: ["type": "object", "properties": [:]]
        ),
        MCPToolDefinition(
            name: AutomationCommand.stopCapture.rawValue,
            description: "Stop only the named active capture and return its transcript.",
            inputSchema: [
                "type": "object", "properties": ["capture_id": ["type": "string", "format": "uuid"]],
                "required": ["capture_id"]
            ]
        ),
        MCPToolDefinition(
            name: AutomationCommand.historyMetadata.rawValue,
            description: "Return recent History IDs, dates, statuses, durations and models without text.",
            inputSchema: Self.historySchema
        ),
        MCPToolDefinition(
            name: AutomationCommand.previewTranscription.rawValue,
            description: "Check file, route, setup and limits locally. No upload, History write or service guarantee.",
            inputSchema: Self.fileSchema
        )
    ]
}
