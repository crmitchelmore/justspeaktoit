import Foundation

/// The published Azure Speech and MAI setup guide (`landing-page/mai.html`).
/// Every platform's transcription model picker links to it while an Azure
/// model is selected; Docs/azure-speech.md is the source of truth for its content.
public enum AzureSpeechSetupGuide {
    public static let url = URL(string: "https://just-speak-to-it.thinkplay.chatgpt.site/mai")!
    public static let linkTitle = "How to set up Azure and MAI"
    public static let summary = "Paste your Azure resource key and region. If your subscription disables keys, "
        + "a Mac can sign in with Entra through a local proxy. The guide includes commands and a coding-agent prompt."

    /// Whether `modelID` is an Azure transcription model, batch or live.
    public static func applies(to modelID: String) -> Bool {
        let id = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        return AzureTranscriptionModels.batchIDs.contains(id)
            || AzureTranscriptionModels.liveOptions.contains { $0.id == id }
    }
}
