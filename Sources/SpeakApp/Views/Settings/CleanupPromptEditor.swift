import SwiftUI

/// A single saved prompt applies across cleanup models, even when the model
/// chooser is hidden. Keep it editable when rules are selected, too.
struct CleanupPromptEditor: View {
    @Binding var prompt: String
    let model: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Custom cleanup prompt")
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
    }

    private var helpText: String {
        if PostProcessingManager.isBuiltInLocalPostProcessingModel(model) {
            return "Built-in rules ignore prompts. Your instructions are saved for AI cleanup models."
        }
        return "Leave blank to use the built-in instructions. A profile’s custom prompt takes precedence."
    }
}
