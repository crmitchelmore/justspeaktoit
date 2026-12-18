import Foundation

/// The app-side operations behind the automation verbs.
///
/// Each platform's app implements this once, over the same managers its UI
/// drives. `AutomationCommandDispatcher` owns everything that must behave the
/// same on every platform — options no build applies yet, file arguments, and
/// how failures map onto the wire's error codes — so a new automation verb is a
/// new requirement here, and no platform compiles until it answers it.
///
/// Requirements are `async` so a main-actor (macOS) or actor-isolated (Windows)
/// host can satisfy them directly; the dispatcher hops to the host's isolation.
public protocol AutomationCommandHost: AnyObject, Sendable {
    /// `sessionActive` and `appVersion` for `status`.
    func automationStatus() async -> AutomationResult
    /// At most `limit` persisted history entries, newest first. Reads the whole
    /// history rather than a UI page, and waits for an initial load.
    func automationHistory(limit: Int) async -> [AutomationHistoryEntry]
    /// Transcribes an existing local file that has already passed
    /// `AutomationRequestPolicy.audioFile(for:)`. Provider failures are thrown as
    /// `transcription_failed`; the file is only ever read.
    func automationTranscribeFile(at url: URL) async throws -> AutomationResult
    /// Starts the same dictation pipeline as the hotkey and returns once the
    /// session is live. Throws `AutomationError.dictationAlreadyRunning` when busy.
    func automationStartDictation() async throws -> AutomationResult
    /// Stops the active session and returns its transcript. Throws
    /// `AutomationError.noDictationRunning` when nothing is recording.
    func automationStopDictation() async throws -> AutomationResult
}

/// Text to speech for `speak say`. Separate from `AutomationCommandHost` so a
/// host opts in; the dispatcher reports `unsupported_command` for one that
/// does not.
public protocol AutomationSpeechHost: AutomationCommandHost {
    /// Speaks text that has passed `AutomationRequestPolicy.speech(for:)`, with
    /// the app's own voices and credentials: aloud, to the output file, or both.
    /// Returns once playback has finished and the file is complete. A host
    /// without the requested voice or format throws rather than substituting.
    func automationSpeak(_ speech: AutomationSpeechRequest) async throws -> AutomationResult
    /// Every voice `automationSpeak` can use right now, from the app's own
    /// settings and saved keys: the selected voice, configured cloud voices
    /// and any on-device voices.
    func automationVoices() async throws -> [AutomationVoice]
}

/// System-audio and mixed capture for `speak listen --source system|both`.
/// Separate from `AutomationCommandHost` so platforms opt in; hosts that do not
/// conform still handle default/mic starts and reject system audio with
/// `unsupported_command`.
public protocol AutomationCaptureSourceHost: AutomationCommandHost {
    func automationStartDictation(source: AudioCaptureSource) async throws -> AutomationResult
}

/// Maps one validated automation request onto an `AutomationCommandHost`.
public enum AutomationCommandDispatcher {
    private static func speechHost(_ host: some AutomationCommandHost) throws -> any AutomationSpeechHost {
        guard let speech = host as? any AutomationSpeechHost else {
            throw AutomationError(code: .unsupportedCommand, message: "This app cannot speak text.")
        }
        return speech
    }

    private static func configurationHost(
        _ host: some AutomationCommandHost
    ) throws -> any AutomationConfigurationHost {
        guard let configuration = host as? any AutomationConfigurationHost else {
            throw AutomationError(code: .unsupportedCommand, message: "This app cannot read or change its settings.")
        }
        return configuration
    }

    private static func speechResult(
        for request: AutomationRequest,
        host: any AutomationSpeechHost
    ) async throws -> AutomationResult {
        if request.command == .speakText {
            return try await host.automationSpeak(AutomationRequestPolicy.speech(for: request))
        }
        var listed = AutomationResult()
        listed.voices = try await host.automationVoices().filter { voice in
            request.provider.map {
                voice.provider.caseInsensitiveCompare($0) == .orderedSame
                    || voice.providerName.caseInsensitiveCompare($0) == .orderedSame
            } ?? true
        }
        return listed
    }

    private static func configurationResult(
        for request: AutomationRequest,
        host: any AutomationConfigurationHost
    ) async throws -> AutomationResult {
        if request.command == .getConfiguration {
            return try await host.automationConfiguration(keys: request.keys, prefix: request.prefix)
        }
        return try await host.automationSetConfiguration(
            (request.changes ?? [:]).mapValues(\.storage), dryRun: request.dryRun ?? false)
    }

    private static func startDictationResult(
        for request: AutomationRequest,
        host: some AutomationCommandHost
    ) async throws -> AutomationResult {
        guard let rawSource = request.source else {
            return try await host.automationStartDictation()
        }
        guard let source = AudioCaptureSource(rawValue: rawSource.lowercased()) else {
            let valid = AudioCaptureSource.allCases.map(\.rawValue).joined(separator: ", ")
            throw AutomationError(
                code: .invalidArgument,
                message: "Unknown audio source \"\(rawSource)\". Use one of: \(valid)."
            )
        }
        if let sourceHost = host as? any AutomationCaptureSourceHost {
            return try await sourceHost.automationStartDictation(source: source)
        }
        if source == .mic {
            return try await host.automationStartDictation()
        }
        throw AutomationError(
            code: .unsupportedCommand,
            message: "System audio capture is not supported on this platform."
        )
    }

    private static func result(
        to request: AutomationRequest,
        host: some AutomationCommandHost
    ) async throws -> AutomationResult {
        try AutomationRequestPolicy.rejectUnappliedOptions(in: request)
        switch request.command {
        case .awaitTranscript:
            throw AutomationError(code: .unsupportedCommand,
                                  message: "Named capture await requires a compatible Mac app. "
                                    + "Update the app and CLI.")
        case .status:
            return await host.automationStatus()
        case .history:
            return AutomationResult(entries: await host.automationHistory(limit: request.resolvedLimit))
        case .transcribeFile:
            return try await host.automationTranscribeFile(at: AutomationRequestPolicy.audioFile(for: request))
        case .startDictation:
            return try await Self.startDictationResult(for: request, host: host)
        case .stopDictation:
            return try await host.automationStopDictation()
        case .speakText, .listVoices:
            return try await Self.speechResult(for: request, host: Self.speechHost(host))
        case .getConfiguration, .setConfiguration:
            return try await Self.configurationResult(for: request, host: Self.configurationHost(host))
        case .capabilities, .historyMetadata, .previewTranscription, .stopCapture:
            return try await Self.inspectionResult(for: request, host: host)
        }
    }

    public static func response(
        to request: AutomationRequest,
        host: some AutomationCommandHost
    ) async -> AutomationResponse {
        do {
            let result = try await Self.result(to: request, host: host)
            return .success(id: request.id, command: request.command, result: result)
        } catch let error as AutomationError {
            return .failure(id: request.id, command: request.command, error: error)
        } catch {
            // Provider errors carry URLs and occasionally request context; surface
            // the localized description only, never the underlying payload.
            return .failure(
                id: request.id,
                command: request.command,
                error: AutomationError(code: .internalError, message: error.localizedDescription)
            )
        }
    }
}

/// Request rules every app host applies before running a command.
public enum AutomationRequestPolicy {
    /// Fails loudly for wire fields no build can honour yet.
    ///
    /// `provider` and `profile` are part of the schema so a later app version can
    /// apply them without a breaking change, but accepting them silently would
    /// report success for an override that never took effect. Shared so every
    /// platform keeps rejecting them until all of them apply them.
    public static func rejectUnappliedOptions(in request: AutomationRequest) throws {
        if request.provider != nil, request.command != .speakText, request.command != .listVoices {
            throw AutomationError(
                code: .invalidArgument,
                message: "This app version cannot override the transcription provider per request. "
                    + "Change the provider in Settings."
            )
        }
        if request.profile != nil {
            throw AutomationError(
                code: .invalidArgument,
                message: "This app version cannot select a dictation profile per request. "
                    + "Choose the profile in the app."
            )
        }
    }

    /// The file a `transcribe_file` request names, once it exists, is not a
    /// directory and is within the automation size cap.
    ///
    /// Hosts may apply stricter provider limits of their own, but never looser.
    public static func audioFile(
        for request: AutomationRequest,
        fileManager: FileManager = .default
    ) throws -> URL {
        guard let path = request.path else {
            throw AutomationError(code: .invalidArgument, message: "transcribe_file requires a file path.")
        }
        let url = URL(fileURLWithPath: path)
        #if os(Windows)
        // Foundation renders a drive path's URL as "/C:/…"; hand the file system
        // the native path exactly as the client resolved it.
        let fileSystemPath = path
        #else
        let fileSystemPath = url.path
        #endif
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: fileSystemPath, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw AutomationError(code: .fileNotFound, message: "No audio file at \(url.lastPathComponent).")
        }
        guard let size = try? fileManager.attributesOfItem(atPath: fileSystemPath)[.size] as? Int else {
            throw AutomationError(
                code: .invalidArgument,
                message: "Could not read the size of \(url.lastPathComponent). Check file permissions and try again."
            )
        }
        guard size <= AutomationLimits.maxAudioFileBytes else {
            throw AutomationError(
                code: .fileTooLarge,
                message: "\(url.lastPathComponent) is larger than the "
                    + "\(AutomationLimits.maxAudioFileBytes / (1024 * 1024)) MB automation limit."
            )
        }
        return url
    }
}

extension AutomationError {
    /// `start_dictation` while a session is recording or still finishing.
    public static let dictationAlreadyRunning = AutomationError(
        code: .alreadyRecording,
        message: "A dictation session is already running. Stop it before starting another."
    )

    /// `stop_dictation` with nothing recording.
    public static let noDictationRunning = AutomationError(
        code: .notRecording,
        message: "No dictation session is running."
    )
}

extension AutomationHistoryEntry {
    /// The word count every platform reports for an entry's text.
    public static func wordCount(of text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count
    }
}
