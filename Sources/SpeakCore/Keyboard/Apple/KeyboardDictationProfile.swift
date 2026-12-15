import Foundation

/// Where a keyboard profile executes. The extension never resolves credentials:
/// app-owned models and post-processing always run through the containing app.
public enum KeyboardDictationProfileRoute: String, Codable, Equatable, Sendable {
    case directAppleSpeech
    case appHandoff

    public var displayName: String {
        switch self {
        case .directAppleSpeech: return "Apple"
        case .appHandoff: return "Model"
        }
    }
}

/// Transcription mode snapshotted from the containing app without importing an
/// iOS-only settings type into SpeakCore.
public enum KeyboardDictationTranscriptionMode: String, Codable, Equatable, Sendable {
    case streaming
    case batch
}

/// One extension-safe profile projection. It deliberately contains identifiers
/// and display metadata only: credentials remain in the containing app's
/// Keychain and prompts remain in their owning process.
public struct KeyboardDictationProfileOption: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let chipLabel: String
    public let route: KeyboardDictationProfileRoute
    public let transcriptionMode: KeyboardDictationTranscriptionMode
    public let transcriptionModelIdentifier: String
    public let languageIdentifier: String
    public let postProcessingEnabled: Bool
    public let postProcessingModelIdentifier: String?
    /// Whether the app can run this profile, published by the app because the
    /// extension cannot read credentials. `nil` (older payloads, the Apple
    /// profile) means nothing unavailable was reported.
    public var availability: TranscriptionModelAvailability?
    /// A user may skip polish on the local path. Older snapshots use the
    /// combined status until the app publishes a new projection.
    public var transcriptionAvailability: TranscriptionModelAvailability?

    public init(
        id: String,
        displayName: String,
        chipLabel: String,
        route: KeyboardDictationProfileRoute,
        transcriptionMode: KeyboardDictationTranscriptionMode,
        transcriptionModelIdentifier: String,
        languageIdentifier: String,
        postProcessingEnabled: Bool,
        postProcessingModelIdentifier: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.chipLabel = chipLabel
        self.route = route
        self.transcriptionMode = transcriptionMode
        self.transcriptionModelIdentifier = transcriptionModelIdentifier
        self.languageIdentifier = TranscriptionLanguageCatalog.normalizedIdentifier(languageIdentifier)
        self.postProcessingEnabled = postProcessingEnabled
        self.postProcessingModelIdentifier = postProcessingEnabled
            ? postProcessingModelIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
    }

    public var polishes: Bool {
        postProcessingEnabled && postProcessingModelIdentifier?.isEmpty == false
    }

    /// Microphone ownership and transcription location are separate. The app
    /// owns the microphone even when a downloaded model runs on this device.
    public var transcribesOnDevice: Bool {
        switch ModelRouting.family(for: transcriptionModelIdentifier) {
        case .downloadedLocal: return true
        case .appleSpeech:
            return transcriptionMode == .streaming
                || AppleLocalModels.isSpeechAnalyzerModel(transcriptionModelIdentifier)
        default: return false
        }
    }

    public var transcriptionSummary: String {
        let location = transcribesOnDevice ? "On device" : "Cloud"
        let mode = transcriptionMode == .batch ? "Batch" : "Streaming"
        let summary = "\(location) · \(mode)"
        guard polishes, let postProcessingModelIdentifier,
              ModelCredentialResolver.requirement(for: postProcessingModelIdentifier, purpose: .postProcessing)
                  != .notRequired else { return summary }
        return summary + " · Cloud polish"
    }

    /// A keyboard may still have the previous release's display metadata
    /// before the first app launch. Never change the saved route or model ID.
    public var keyboardName: String {
        if id == KeyboardDictationProfileCatalog.directIdentifier { return "Apple Speech only" }
        if id == KeyboardDictationProfileCatalog.appIdentifier, chipLabel == "App" {
            return ModelCatalog.iOSTranscriptionDisplayName(
                for: transcriptionModelIdentifier, isBatch: transcriptionMode == .batch
            )
        }
        return displayName
    }

    public var isAvailable: Bool { availability?.isAvailable ?? true }

    /// The reason this profile cannot run, for menus and accessibility.
    public var unavailableNote: String? { isAvailable ? nil : availability?.note }
}

/// Non-secret app settings used to publish the app-owned keyboard projection.
public struct KeyboardAppProfileConfiguration: Equatable, Sendable {
    public let transcriptionMode: KeyboardDictationTranscriptionMode
    public let transcriptionModelIdentifier: String
    public let languageIdentifier: String
    public let postProcessingEnabled: Bool
    public let postProcessingModelIdentifier: String?
    /// Whether the app can run this configuration with the credentials and
    /// routes it has now. The keyboard shows it; the app still re-checks at start.
    public var availability: TranscriptionModelAvailability = .available
    public var transcriptionAvailability: TranscriptionModelAvailability?

    public init(
        transcriptionMode: KeyboardDictationTranscriptionMode,
        transcriptionModelIdentifier: String,
        languageIdentifier: String,
        postProcessingEnabled: Bool,
        postProcessingModelIdentifier: String?
    ) {
        self.transcriptionMode = transcriptionMode
        self.transcriptionModelIdentifier = transcriptionModelIdentifier
        self.languageIdentifier = languageIdentifier
        self.postProcessingEnabled = postProcessingEnabled
        self.postProcessingModelIdentifier = postProcessingModelIdentifier
    }
}

/// Canonical keyboard-mode catalogue shared by the app and extension.
///
/// Apple overrides transcription with Apple Speech and skips polish. Model
/// follows the exact model, mode, language and polish settings in Just Speak.
/// Stable identifiers preserve existing selections across the label change.
public enum KeyboardDictationProfileCatalog {
    public static let maxChipLabelLength = 5
    public static let maxCycleTaps = 2

    public static let directIdentifier = "direct-apple-speech"
    public static let appIdentifier = "app-current-mode"

    public static func selection(
        for configuration: KeyboardAppProfileConfiguration,
        selectedIdentifier: String? = nil,
        revision: UInt64 = 0,
        modifiedAt: Date = Date()
    ) -> KeyboardProfileSelection {
        let language = TranscriptionLanguageCatalog.normalizedIdentifier(configuration.languageIdentifier)
        let direct = KeyboardDictationProfileOption(
            id: directIdentifier,
            displayName: "Apple Speech only",
            chipLabel: KeyboardDictationProfileRoute.directAppleSpeech.displayName,
            route: .directAppleSpeech,
            transcriptionMode: .streaming,
            transcriptionModelIdentifier: AppleLocalModels.legacySpeechModelID,
            languageIdentifier: language,
            postProcessingEnabled: false
        )
        let isBatch = configuration.transcriptionMode == .batch
        let appModelName = ModelCatalog.iOSTranscriptionDisplayName(
            for: configuration.transcriptionModelIdentifier,
            isBatch: isBatch
        )
        var app = KeyboardDictationProfileOption(
            id: appIdentifier,
            displayName: appModelName,
            chipLabel: KeyboardDictationProfileRoute.appHandoff.displayName,
            route: .appHandoff,
            transcriptionMode: configuration.transcriptionMode,
            transcriptionModelIdentifier: configuration.transcriptionModelIdentifier,
            languageIdentifier: language,
            postProcessingEnabled: configuration.postProcessingEnabled,
            postProcessingModelIdentifier: configuration.postProcessingModelIdentifier
        )
        app.availability = configuration.availability
        app.transcriptionAvailability = configuration.transcriptionAvailability
        return KeyboardProfileSelection(
            selectedIdentifier: selectedIdentifier ?? appIdentifier,
            availableProfiles: [direct, app],
            defaultIdentifier: appIdentifier,
            catalogueRevision: revision,
            catalogueModifiedAt: modifiedAt
        )
    }
}

/// App-owned catalogue plus a selected stable identifier. The store persists
/// the catalogue and keyboard selection under separate keys, so concurrent app
/// refreshes cannot overwrite a keyboard-side choice and readers never mix
/// model, language, route, or post-processing fields from different revisions.
public struct KeyboardProfileSelection: Codable, Equatable, Sendable {
    public static let schemaVersion = 2

    public let schemaVersion: Int
    public let selectedIdentifier: String
    public let availableProfiles: [KeyboardDictationProfileOption]
    public let defaultIdentifier: String
    public let catalogueRevision: UInt64
    public let catalogueModifiedAt: Date

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case selectedIdentifier
        case availableProfiles
        case defaultIdentifier
        case catalogueRevision
        case catalogueModifiedAt
    }

    public init(
        schemaVersion: Int = Self.schemaVersion,
        selectedIdentifier: String?,
        availableProfiles: [KeyboardDictationProfileOption],
        defaultIdentifier: String,
        catalogueRevision: UInt64,
        catalogueModifiedAt: Date
    ) {
        self.schemaVersion = schemaVersion
        var seen = Set<String>()
        let normalizedProfiles = availableProfiles.filter {
            !$0.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && seen.insert($0.id).inserted
        }
        self.availableProfiles = normalizedProfiles
        let fallback = normalizedProfiles.contains { $0.id == defaultIdentifier }
            ? defaultIdentifier
            : normalizedProfiles.first?.id ?? KeyboardDictationProfileCatalog.directIdentifier
        self.defaultIdentifier = fallback
        let requested = selectedIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.selectedIdentifier = normalizedProfiles.contains { $0.id == requested } ? requested ?? fallback : fallback
        self.catalogueRevision = catalogueRevision
        self.catalogueModifiedAt = catalogueModifiedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            schemaVersion: try container.decode(Int.self, forKey: .schemaVersion),
            selectedIdentifier: try container.decodeIfPresent(String.self, forKey: .selectedIdentifier),
            availableProfiles: try container.decode([KeyboardDictationProfileOption].self, forKey: .availableProfiles),
            defaultIdentifier: try container.decode(String.self, forKey: .defaultIdentifier),
            catalogueRevision: try container.decode(UInt64.self, forKey: .catalogueRevision),
            catalogueModifiedAt: try container.decode(Date.self, forKey: .catalogueModifiedAt)
        )
    }

    public static let directOnly: KeyboardProfileSelection = {
        let configuration = KeyboardAppProfileConfiguration(
            transcriptionMode: .streaming,
            transcriptionModelIdentifier: AppleLocalModels.legacySpeechModelID,
            languageIdentifier: TranscriptionLanguageCatalog.automaticIdentifier,
            postProcessingEnabled: false,
            postProcessingModelIdentifier: nil
        )
        let projected = KeyboardDictationProfileCatalog.selection(for: configuration)
        return KeyboardProfileSelection(
            selectedIdentifier: KeyboardDictationProfileCatalog.directIdentifier,
            availableProfiles: [projected.availableProfiles[0]],
            defaultIdentifier: KeyboardDictationProfileCatalog.directIdentifier,
            catalogueRevision: 0,
            catalogueModifiedAt: .distantPast
        )
    }()

    public var selectedProfile: KeyboardDictationProfileOption {
        availableProfiles.first { $0.id == selectedIdentifier }
            ?? availableProfiles.first
            ?? Self.directOnly.availableProfiles[0]
    }

    public var nextQuickIdentifier: String? {
        guard availableProfiles.count > 1,
              let index = availableProfiles.firstIndex(where: { $0.id == selectedIdentifier }) else {
            return nil
        }
        return availableProfiles[(index + 1) % availableProfiles.count].id
    }

    public func selecting(_ identifier: String?) -> KeyboardProfileSelection {
        KeyboardProfileSelection(
            schemaVersion: schemaVersion,
            selectedIdentifier: identifier,
            availableProfiles: availableProfiles,
            defaultIdentifier: defaultIdentifier,
            catalogueRevision: catalogueRevision,
            catalogueModifiedAt: catalogueModifiedAt
        )
    }

    public var chipLabel: String { selectedProfile.route.displayName }
    public var displayName: String { selectedProfile.keyboardName }
    public var route: KeyboardDictationProfileRoute { selectedProfile.route }
}
