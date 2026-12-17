#if os(iOS)
import SpeakCore
import SwiftUI

// MARK: - Post-Processing Settings View

struct PostProcessingSettingsView: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        Form {
            Section {
                PostProcessingModelPickerRows(settings: settings)
            } header: {
                Text("Model")
            } footer: {
                Text("Native models use that provider's own key. OpenRouter offers many more models with one key.")
            }

            if !IOSLocalCleanupModelManager.shared.models.isEmpty {
                SearchableSettingsSection("On-Device Cleanup Models") {
                    IOSDownloadedCleanupModelsList(settings: settings)
                }
            }

            CleanupPromptSection(prompt: $settings.postProcessingSystemPrompt)
        }
        .navigationTitle("Post-Processing")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The editable cleanup prompt, directly above the read-only final prompt it produces.
struct CleanupPromptSection: View {
    @Binding var prompt: String

    var body: some View {
        Section {
            TextEditor(text: $prompt)
                .font(.body.monospaced())
                .frame(minHeight: 140)
                .accessibilityLabel("Custom cleanup prompt")
                .accessibilityIdentifier("postProcessingSystemPrompt")
            if !prompt.isEmpty {
                Button("Use Built-in Instructions", role: .destructive) { prompt = "" }
                    .accessibilityIdentifier("postProcessingSystemPromptReset")
            }
        } header: {
            Text("Custom Cleanup Prompt (editable)")
        } footer: {
            Text("Leave blank to use the built-in instructions. Applies to every cleanup model.")
        }

        Section {
            Text(Self.preview(for: prompt))
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .accessibilityIdentifier("postProcessingPromptPreview")
        } header: {
            Text(TranscriptCleanupPolicy.previewTitle)
        } footer: {
            Text(TranscriptCleanupPolicy.previewExplanation)
        }
    }

    static func preview(for prompt: String) -> String {
        iOSPostProcessingManager.effectiveSystemPrompt(customPrompt: prompt)
    }
}
#endif
