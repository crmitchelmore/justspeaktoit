import Foundation

/// All identifiers backed by the same file, e.g. batch and streaming aliases,
/// or several cleanup repositories pinning the same digest.
public struct DownloadReferences: Sendable {
    private let identifiers: Set<String>

    public init(identifiers: [String]) {
        self.identifiers = Set(identifiers)
    }

    public func summary(
        batch: String? = nil, streaming: String? = nil, cleanup: String? = nil,
        keyboard: String? = nil, profiles: [DictationProfile] = []
    ) -> String? {
        var references: [String] = []
        if contains(batch) { references.append("Batch") }
        if contains(streaming) { references.append("Streaming") }
        if contains(cleanup) { references.append("Cleanup") }
        if contains(keyboard) { references.append("Keyboard") }
        for profile in profiles {
            let transcription = contains(profile.transcriptionModelID)
            let polish = contains(profile.polishModelID)
            guard transcription || polish else { continue }
            let purpose = transcription && polish ? "transcription and cleanup" : (polish ? "cleanup" : "transcription")
            references.append("\(profile.name) (\(purpose))")
        }
        guard !references.isEmpty else { return nil }
        return "Saved choices: \(references.joined(separator: ", ")). Choose replacements before removal."
    }

    private func contains(_ identifier: String?) -> Bool {
        guard let identifier else { return false }
        return identifiers.contains(identifier.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
