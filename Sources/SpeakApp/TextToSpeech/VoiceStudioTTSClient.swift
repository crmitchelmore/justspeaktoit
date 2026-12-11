import Foundation
import SpeakCore

/// Text-to-speech client for desktop local voice studios (Voicebox, VoiceStudio, GPT-SoVITS).
actor VoiceStudioTTSClient: TextToSpeechClient {
  let provider: TTSProvider = .voiceStudio
  private let appSettings: AppSettings
  private let secureStorage: SecureAppStorage
  private let session: URLSession

  init(
    appSettings: AppSettings,
    secureStorage: SecureAppStorage,
    session: URLSession = .shared
  ) {
    self.appSettings = appSettings
    self.secureStorage = secureStorage
    self.session = session
  }

  func synthesize(text: String, voice: String, settings: TTSSettings) async throws -> TTSResult {
    let config = await MainActor.run { appSettings.voiceStudioConfiguration }
    let studioVoice = try VoiceStudioVoice.resolved(canonicalID: voice, configuration: config)
    let apiKey = try await studioKey(for: config)
    let wav = try await VoiceStudioAPI.synthesizeReading(
      text: text,
      voice: studioVoice,
      configuration: config,
      apiKey: apiKey,
      language: Self.normalizedLanguage(from: settings),
      session: session
    )
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("tts_\(UUID().uuidString).wav")
    try wav.write(to: url, options: .atomic)
    let frames = max(0, (wav.count - 44) / 2)
    return TTSResult(
      audioURL: url,
      provider: provider,
      voice: voice,
      duration: Double(frames) / Double(VoiceStudioWAV.canonicalSampleRate),
      characterCount: text.count,
      cost: nil
    )
  }

  func listVoices() async throws -> [TTSVoice] {
    let config = await MainActor.run { appSettings.voiceStudioConfiguration }
    guard config.enabled else { return [] }
    let apiKey = try await studioKey(for: config)
    let inventory = try await VoiceStudioAPI.listVoices(
      configuration: config,
      apiKey: apiKey,
      session: session
    )
    return inventory.voices.map { voice in
      TTSVoice(
        id: voice.id,
        name: "\(voice.name) (\(voice.studioKind.displayName))",
        provider: .voiceStudio,
        traits: [],
        previewURL: nil
      )
    }
  }

  func validateAPIKey(_ key: String) async -> APIKeyValidationResult {
    .failure(message: "Use Test Connection in Voice Output settings to verify your local voice studio.")
  }

  private func studioKey(for config: VoiceStudioConfiguration) async throws -> String? {
    let identifier = try config.apiKeyCredentialIdentifier
    do {
      let key = try await secureStorage.secret(identifier: identifier)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      return key.isEmpty ? nil : key
    } catch SecureAppStorageError.valueNotFound {
      return nil
    } catch {
      throw VoiceStudioError.invalidResponse(kind: config.kind, detail: error.localizedDescription)
    }
  }

  private static func normalizedLanguage(from settings: TTSSettings) -> String? {
    guard let lang = settings.language?.trimmingCharacters(in: .whitespacesAndNewlines),
      !lang.isEmpty,
      lang != VoiceOutputLanguageCatalog.automaticIdentifier else {
      return nil
    }
    return lang
  }
}
