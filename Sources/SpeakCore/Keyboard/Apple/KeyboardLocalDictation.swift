import Foundation

/// The app and keyboard share only the route preference and the last observed
/// microphone grant. iOS remains the authority for every capture.
public enum KeyboardLocalDictation {
    public enum Model: String, CaseIterable, Sendable {
        case apple, parakeetV2, parakeetV3

        public var identifier: String {
            switch self {
            case .apple: return AppleLocalModels.dictationTranscriberModelID
            case .parakeetV2: return FluidAudioLocalModels.parakeetTDTv2ID
            case .parakeetV3: return FluidAudioLocalModels.parakeetTDTv3ID
            }
        }

        /// The Realtime app model is English. Its keyboard uses the compact
        /// TDT v2 final pass when that separate download is installed.
        public var displayName: String {
            switch self {
            case .apple: return "Apple Speech"
            case .parakeetV2: return "Parakeet TDT v2"
            case .parakeetV3: return "Parakeet TDT v3"
            }
        }

        public init?(profile: KeyboardDictationProfileOption) {
            switch (profile.transcriptionMode, profile.transcriptionModelIdentifier) {
            case (.batch, FluidAudioLocalModels.parakeetTDTv2ID),
                 (.streaming, FluidAudioLocalModels.parakeetEOUID): self = .parakeetV2
            case (.batch, FluidAudioLocalModels.parakeetTDTv3ID): self = .parakeetV3
            case (.streaming, let id) where AppleLocalModels.isSpeechAnalyzerModel(id)
                || profile.route == .directAppleSpeech:
                self = .apple
            default: return nil
            }
        }
    }

    public enum Decision: Equatable, Sendable {
        case keyboard(Model)
        case session, sessionOnly, microphone, unavailable, polish, unsupported, memory, preparing
        case captureFailed, recognitionFailed

        public var instruction: String {
            switch self {
            case .keyboard(.apple): return "Tap Speak for live Apple Speech. No session needed."
            case .keyboard(let model): return "Apple live words · \(model.displayName) final when ready."
            case .session: return "Your keyboard session is active."
            case .sessionOnly: return "Session mode is on. Start a session in Just Speak."
            case .microphone: return "Allow microphone access in Just Speak to dictate."
            case .unavailable: return "Check the selected model in Just Speak or choose Apple here."
            case .polish: return "Start a session for polish, or skip it while this keyboard is open."
            case .unsupported: return "This model needs a session. Choose Apple here to dictate locally."
            case .memory: return "Low keyboard memory. Start a session in Just Speak."
            case .preparing: return "Open Just Speak to prepare Parakeet or choose Apple here."
            case .captureFailed: return "Keyboard mic unavailable. Start a session in Just Speak."
            case .recognitionFailed: return "Model unavailable here. Start a session or check your downloads."
            }
        }
    }

    public struct Preferences: Equatable, Sendable {
        public let sessionsOnly: Bool
        public let microphoneGranted: Bool
        public let skipPolish: Bool

        public init(sessionsOnly: Bool, microphoneGranted: Bool, skipPolish: Bool) {
            self.sessionsOnly = sessionsOnly
            self.microphoneGranted = microphoneGranted
            self.skipPolish = skipPolish
        }

        /// A one-appearance choice is never written to the shared preferences.
        public func allowingSkip(_ temporary: Bool) -> Self {
            Self(sessionsOnly: sessionsOnly, microphoneGranted: microphoneGranted, skipPolish: skipPolish || temporary)
        }
    }

    public static var currentPreferences: Preferences {
        Preferences(sessionsOnly: sessionsOnly, microphoneGranted: microphoneGranted, skipPolish: skipPolish)
    }

    public static func decide(
        profile: KeyboardDictationProfileOption, preferences: Preferences,
        hasSession: Bool, hasMemory: Bool, modelInstalled: Bool
    ) -> Decision {
        if hasSession { return .session }
        if preferences.sessionsOnly { return .sessionOnly }
        guard let model = Model(profile: profile) else { return .unsupported }
        guard !profile.polishes || preferences.skipPolish else { return .polish }
        let skipsPolish = profile.polishes && preferences.skipPolish
        let canTranscribe = profile.transcriptionAvailability?.isAvailable ?? profile.isAvailable
        guard preferences.microphoneGranted else { return .microphone }
        guard hasMemory else { return .memory }
        if model != .apple && !modelInstalled { return .keyboard(.apple) }
        // The app's Realtime availability describes EOU weights. The keyboard
        // instead needs the separately published TDT v2 download checked above.
        if profile.transcriptionModelIdentifier == FluidAudioLocalModels.parakeetEOUID {
            return .keyboard(model)
        }
        guard skipsPolish ? canTranscribe : profile.isAvailable else { return .unavailable }
        return .keyboard(model)
    }

    private static let sessionKey = "keyboard.sessionOnly.v1"
    private static let micKey = "keyboard.appMicrophoneGranted.v1"
    private static let skipKey = "keyboard.localSkipPolish.v1"
    // UserDefaults serializes its access across threads. Avoid a container
    // entitlement probe on every PCM buffer while still reading current values.
    private final class SharedPreferences: @unchecked Sendable {
        let defaults = AppGroupAvailability.verifiedDefaults()
    }
    private static let preferences = SharedPreferences()
    private static var defaults: UserDefaults? { preferences.defaults }

    public static var sessionsOnly: Bool {
        get { defaults?.bool(forKey: sessionKey) ?? true }
        set { defaults?.set(newValue, forKey: sessionKey) }
    }

    public static var microphoneGranted: Bool {
        get { defaults?.bool(forKey: micKey) ?? false }
        set { defaults?.set(newValue, forKey: micKey) }
    }

    public static var skipPolish: Bool {
        get { defaults?.bool(forKey: skipKey) ?? false }
        set { defaults?.set(newValue, forKey: skipKey) }
    }

    /// Only the containing app publishes or removes these directories. The
    /// keyboard never fetches weights and never reads an incomplete download.
    public static func directory(for model: Model) -> URL? {
        guard model != .apple else { return nil }
        return FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: KeyboardHandoffStore.appGroupIdentifier
        )?.appendingPathComponent("KeyboardModels", isDirectory: true)
            .appendingPathComponent(model.rawValue, isDirectory: true)
    }

    public static func isPublished(_ model: Model) -> Bool {
        guard let directory = directory(for: model) else { return false }
        let marker = directory.appendingPathComponent("installed.id")
        return (try? Data(contentsOf: marker)) == Data(model.identifier.utf8)
    }
}
