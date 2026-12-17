import SpeakCore
import SwiftUI

/// A single saved prompt applies across cleanup models, even when the model
/// chooser is hidden. Keep it editable when rules are selected, too. The
/// read-only final prompt sits directly below so the two are never confused.
struct CleanupPromptEditor: View {
    @Binding var prompt: String
    let model: String
    let preview: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Custom cleanup prompt (editable)")
                    .font(.subheadline.weight(.semibold))
                TextEditor(text: $prompt)
                    .accessibilityLabel("Custom cleanup prompt")
                    .accessibilityIdentifier("postProcessingSystemPrompt")
                    .font(.body.monospaced())
                    .frame(minHeight: 120)
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.secondary.opacity(0.3))
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                Text(helpText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(TranscriptCleanupPolicy.previewTitle)
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Text(TranscriptCleanupPolicy.previewExplanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    Text(preview)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                }
                .scrollIndicators(.visible)
                .frame(minHeight: 120, maxHeight: 260)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.secondary.opacity(0.06))
                )
                .accessibilityElement(children: .combine)
                .accessibilityLabel(TranscriptCleanupPolicy.previewTitle)
                .accessibilityIdentifier("postProcessingPromptPreview")
            }
        }
    }

    private var helpText: String {
        if PostProcessingManager.isBuiltInLocalPostProcessingModel(model) {
            return "Built-in rules ignore prompts. Your instructions are saved for AI cleanup models."
        }
        return "Leave blank to use the built-in instructions. A profile’s custom prompt takes precedence."
    }
}
