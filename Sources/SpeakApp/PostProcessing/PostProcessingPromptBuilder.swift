import SpeakCore
import Foundation

/// Builds the cleanup system prompt from the user's settings, the active
/// profile's prompt override and the personal lexicon.
@MainActor
struct PostProcessingPromptBuilder {
  let settings: AppSettings
  let personalLexicon: PersonalLexiconService

  private func customPrompt(override: String?) -> String? {
    for candidate in [override, settings.postProcessingSystemPrompt] {
      if let text = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
        return text
      }
    }
    return nil
  }

  /// The prompt with no lexicon context: the configured base prompt (or the
  /// profile override) and the output language.
  func basePrompt(override: String?) -> String {
    TranscriptCleanupPolicy.systemPrompt(
      customBasePrompt: customPrompt(override: override),
      outputLanguage: Self.outputLanguage(settings.postProcessingOutputLanguage)
    )
  }

  /// The session prompt, adding the lexicon directives and context tags the
  /// user has enabled for the destination app.
  func sessionPrompt(
    override: String?,
    context: PersonalLexiconContext,
    corrections: PersonalLexiconHistorySummary?
  ) -> (custom: String?, system: String) {
    let custom = customPrompt(override: override)
    let directives = PersonalLexiconDirectives.build(
      rules: personalLexicon.rules, context: context, corrections: corrections
    )
    let system = TranscriptCleanupPolicy.systemPrompt(
      customBasePrompt: custom,
      outputLanguage: Self.outputLanguage(settings.postProcessingOutputLanguage),
      lexiconDirectives: settings.postProcessingIncludeLexiconDirectives ? directives : [],
      lexiconContextTags: settings.postProcessingIncludeContextTags ? Array(context.tags) : []
    )
    return (custom, system)
  }

  /// The output language the prompt names, or nil when none is configured.
  /// Accepts the legacy `ENGB` / `en_gb` aliases for British English.
  nonisolated static func outputLanguage(_ setting: String) -> String? {
    let language = setting.trimmingCharacters(in: .whitespacesAndNewlines)
    if language.uppercased() == "ENGB" || language.lowercased() == "en_gb" {
      return "British English"
    }
    return language.isEmpty ? nil : language
  }
}
