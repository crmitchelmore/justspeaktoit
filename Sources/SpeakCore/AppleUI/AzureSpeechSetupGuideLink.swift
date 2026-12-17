import SwiftUI

/// Shown under a transcription model picker while an Azure model is selected.
public struct AzureSpeechSetupGuideLink: View {
    private let modelID: String

    public init(modelID: String) {
        self.modelID = modelID
    }

    public var body: some View {
        if AzureSpeechSetupGuide.applies(to: modelID) {
            VStack(alignment: .leading, spacing: 4) {
                Link(destination: AzureSpeechSetupGuide.url) {
                    Label(AzureSpeechSetupGuide.linkTitle, systemImage: "questionmark.circle")
                }
                .accessibilityLabel(AzureSpeechSetupGuide.linkTitle)
                .accessibilityHint("Opens the setup guide in your browser")
                .accessibilityIdentifier("azure-speech-setup-guide-link")
                Text(AzureSpeechSetupGuide.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
