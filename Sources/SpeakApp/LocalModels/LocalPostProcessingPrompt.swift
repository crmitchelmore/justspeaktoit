import Foundation
import SpeakCore

/// The prompts a downloaded local model receives and the cleanup of what it
/// returns. Delegates to the shared `LocalCleanupPrompt`, which iOS uses too.
enum LocalPostProcessingPrompt {
  static func userPrompt(rawText: String) -> String {
    LocalCleanupPrompt.userMessage(transcript: rawText)
  }

  /// The app already built this policy from the user's settings. A custom base
  /// replaces the stock prefix, so checking for that prefix would discard it.
  static func systemPrompt(_ cleanupPolicy: String = "") -> String {
    guard !cleanupPolicy.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return LocalCleanupPrompt.systemPrompt()
    }
    return LocalCleanupPrompt.explicitSystemPrompt(cleanupPolicy)
  }

  /// System prompt for the explicit-prompt path: the caller's prompt verbatim,
  /// with only the local-engine constraint appended.
  static func explicitSystemPrompt(_ systemPrompt: String) -> String {
    LocalCleanupPrompt.explicitSystemPrompt(systemPrompt)
  }

  /// The model's answer without any `<think>` block, closed or not.
  static func sanitizedModelOutput(_ output: String) -> String {
    LocalCleanupPrompt.strippingThinking(output)
  }
}
