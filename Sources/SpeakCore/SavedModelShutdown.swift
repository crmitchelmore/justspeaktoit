import Foundation

/// Read-only projection of the shutdown schedule onto saved, executable choices.
/// Keep affected settings separate even when they use the same model.
public struct SavedModelShutdown: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let profileID: UUID?
    public let retirement: ModelRetirement

    public var guidance: String {
        let action = retirement.successorID == nil ? "Choose a replacement" : "Automatic change"
        let model = retirement.mode == .speech ? "OpenAI speech API" : retirement.id
        return "\(action) · \(model): \(retirement.migrationNote)"
    }

    public static func groups(
        transcription: String, profiles: [DictationProfile] = [],
        defaultVoice: String? = nil, favoriteVoices: [String] = [], at date: Date = Date()
    ) -> [[SavedModelShutdown]] {
        var choices: [SavedModelShutdown] = []
        if let item = transcriptionNotice(transcription, at: date) { choices.append(item) }
        for profile in profiles {
            guard profile.unsupportedTranscriptionRouting == nil, let model = profile.transcriptionModelID,
                  let item = transcriptionNotice(model, at: date),
                  profile.transcriptionRouting == nil ||
                    profile.transcriptionRouting == (item.retirement.mode == .live ? .remoteStreaming : .remoteBatch)
            else { continue }
            choices.append(Self(
                id: "profile.\(profile.id)", title: "Profile: \(profile.name)",
                profileID: profile.id, retirement: item.retirement
            ))
        }
        if let defaultVoice, let choice = voiceNotice(defaultVoice, favorite: false, at: date) {
            choices.append(choice)
        }
        for voice in Set(favoriteVoices).sorted() {
            if let choice = voiceNotice(voice, favorite: true, at: date) { choices.append(choice) }
        }
        return Dictionary(grouping: choices, by: \.retirement.shutdownDay)
            .sorted { $0.key < $1.key }.map(\.value)
    }

    private static func transcriptionNotice(_ identifier: String, at date: Date) -> Self? {
        let model = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let retirement = ModelRetirements.retirement(for: model),
              retirement.mode == .live || retirement.mode == .batch,
              !(retirement.isRetired(at: date) && retirement.successorID != nil) else { return nil }
        let live = retirement.mode == .live
        return Self(
            id: live ? "transcription.remoteStreamingModel" : "transcription.remoteBatchModel",
            title: live ? "Remote Streaming model" : "Remote Batch model", profileID: nil, retirement: retirement
        )
    }

    private static func voiceNotice(_ identifier: String, favorite: Bool, at date: Date) -> Self? {
        // Only the speech API retires. Realtime voice identifiers also begin with openai/.
        guard identifier.hasPrefix(OpenAITTSCatalog.voiceIDPrefix),
              let voice = OpenAITTSCatalog.voice(forID: identifier),
              let retirement = OpenAITTSModel.mini.retirement,
              !(retirement.isRetired(at: date) && retirement.successorID != nil) else { return nil }
        return Self(
            id: favorite ? "voiceOutput.favorites.\(identifier)" : "voiceOutput.defaultVoice",
            title: (favorite ? "Favorite voice: " : "Default voice: ") + voice.name,
            profileID: nil, retirement: retirement
        )
    }
}
