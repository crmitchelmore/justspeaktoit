#if os(iOS)
import Foundation
import SpeakCore
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Optional zero-cost on-device transcript cleanup backed by Apple's
/// iOS 26 `FoundationModels` (`SystemLanguageModel`) when Apple Intelligence
/// is available on the device. Never fabricates text for empty input and falls
/// back to the original transcript on any error or unavailability.
public enum AppleFoundationCleanupService {
    public static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            if case .available = SystemLanguageModel.default.availability {
                return true
            }
        }
        #endif
        return false
    }

    public static func clean(
        _ transcript: String,
        stylePreset: DictationStylePreset = .polished
    ) async -> String {
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *),
           case .available = SystemLanguageModel.default.availability {
            let instructions = """
            Clean up this dictated transcript in \(stylePreset.displayName) style.
            Fix punctuation, capitalization, and obvious speech-recognition errors while
            preserving the speaker's exact meaning and tone. Return only the cleaned text
            with no preamble or quotes.
            """
            let session = LanguageModelSession(instructions: instructions)
            if let response = try? await session.respond(to: trimmed) {
                let cleaned = response.content.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty {
                    return cleaned
                }
            }
        }
        #endif
        return trimmed
    }
}
#endif
