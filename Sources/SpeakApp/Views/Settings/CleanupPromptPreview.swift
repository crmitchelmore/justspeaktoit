import SpeakCore
import Foundation

/// The prompt text shown by the Cleanup Context preview.
@MainActor
enum CleanupPromptPreview {
  /// Renders the Cleanup Context prompt preview.
  ///
  /// Pure so the preview can be exercised in tests: in particular the
  /// downloaded-local branch consumes `outputLanguage` exactly like the remote
  /// branch does, which is why the Output Language picker has to be reachable for
  /// both post-processing locations (issue #852).
  static func text(
    model: String,
    customPrompt: String = "",
    outputLanguage: String,
    lexiconRuleCount: Int,
    includeLexiconDirectives: Bool,
    includeContextTags: Bool
  ) -> String {
    if PostProcessingManager.isBuiltInLocalPostProcessingModel(model) {
      return TranscriptCleanupPolicy.builtInRulesPreview
    }

    let effectiveSystemPrompt = TranscriptCleanupPolicy.previewSystemPrompt(
      customBasePrompt: customPrompt,
      outputLanguage: PostProcessingPromptBuilder.outputLanguage(outputLanguage),
      lexiconRuleCount: lexiconRuleCount,
      includeLexiconDirectives: includeLexiconDirectives,
      includeContextTags: includeContextTags
    )

    if PostProcessingManager.isDownloadedLocalPostProcessingModel(model) {
      let localUserPrompt = LocalPostProcessingPrompt.userPrompt(rawText: "{{RAW_TRANSCRIPT}}")
      return """
      System prompt sent to the local model:

      \(LocalPostProcessingPrompt.systemPrompt(effectiveSystemPrompt))

      User prompt sent to the local model:

      \(localUserPrompt)
      """
    }

    return TranscriptCleanupPolicy.previewMessages(systemPrompt: effectiveSystemPrompt)
  }
}
