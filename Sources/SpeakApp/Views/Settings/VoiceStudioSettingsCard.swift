import SpeakCore
import SwiftUI

/// Settings card for connecting a local Voicebox, VoiceStudio, or GPT-SoVITS backend.
struct VoiceStudioSettingsCard: View, AppSettingsBindingProviding {
  @EnvironmentObject var environment: AppEnvironment
  @EnvironmentObject var settings: AppSettings
  let onVoicesChanged: () -> Void

  @State private var apiKeyDraft = ""
  @State private var draftIdentifier: String?
  @State private var keyStatus: (identifier: String, present: Bool)?
  @State private var isTestingConnection = false
  @State private var statusMessage: String?
  @State private var statusIsError = false

  private var credentialIdentifier: String? { try? settings.voiceStudioConfiguration.apiKeyCredentialIdentifier }
  private var hasStoredAPIKey: Bool { keyStatus?.identifier == credentialIdentifier && keyStatus?.present == true }

  private var draftBinding: Binding<String> {
    Binding(
      get: { draftIdentifier == credentialIdentifier ? apiKeyDraft : "" },
      set: {
        draftIdentifier = credentialIdentifier
        apiKeyDraft = $0
        statusMessage = nil
      }
    )
  }

  private var testDraft: String {
    draftBinding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  @ViewBuilder
  private var endpointStatus: some View {
    let validation = Result {
      try VoiceStudioEndpointPolicy.validate(
        baseURLString: settings.voiceStudioConfiguration.resolvedBaseURLString,
        apiKey: hasStoredAPIKey || !testDraft.isEmpty ? "configured" : nil
      )
    }
    switch validation {
    case .success(let endpoint):
      Text(endpoint.isLoopback ? "This Mac" : "Remote HTTPS")
        .font(.caption)
        .accessibilityIdentifier("settings.voiceStudio.destination")
    case .failure(let error):
      Text(error.localizedDescription)
        .font(.caption)
        .foregroundStyle(.orange)
        .accessibilityIdentifier("settings.voiceStudio.securityWarning")
    }
  }

  var body: some View {
    SettingsCard(title: "Local Voice Studio", systemImage: "waveform.and.mic", tint: Color.teal) {
      VStack(alignment: .leading, spacing: 12) {
        Toggle("Enable Local Voice Studio", isOn: settingsBinding(\AppSettings.voiceStudioEnabled))
          .accessibilityLabel("Enable Local Voice Studio")
          .accessibilityIdentifier("settings.voiceStudio.enabled")
          .onChange(of: settings.voiceStudioEnabled) { _, _ in
            onVoicesChanged()
          }

        Picker("Studio", selection: settingsBinding(\AppSettings.voiceStudioKind)) {
          ForEach(VoiceStudioKind.allCases) { kind in
            Text(kind.displayName).tag(kind)
          }
        }
        .pickerStyle(.menu)
        .accessibilityLabel("Local Voice Studio Backend")
        .accessibilityIdentifier("settings.voiceStudio.kind")

        VStack(alignment: .leading, spacing: 4) {
          TextField(
            "Server URL",
            text: settingsBinding(\AppSettings.voiceStudioBaseURL),
            prompt: Text(settings.voiceStudioKind.defaultBaseURLString)
          )
          .textFieldStyle(.roundedBorder)
          .accessibilityLabel("Voice Studio Server URL")
          .accessibilityIdentifier("settings.voiceStudio.baseURL")
          endpointStatus

          Text(
            "Loopback default: \(settings.voiceStudioKind.defaultBaseURLString) · "
              + "\(settings.voiceStudioKind.voiceListEndpointSummary) · "
              + "\(settings.voiceStudioKind.speechEndpointSummary)"
          )
          .font(.caption)
          .foregroundStyle(.secondary)
        }

        VStack(alignment: .leading, spacing: 6) {
          HStack(spacing: 8) {
            SecureField(
              "API Key (optional on localhost, required for remote HTTPS)",
              text: draftBinding
            )
            .textFieldStyle(.roundedBorder)
            .accessibilityLabel("Voice Studio API Key")
            .accessibilityIdentifier("settings.voiceStudio.apiKey")

            Button("Save Key") {
              Task { await saveAPIKey() }
            }
            .disabled(credentialIdentifier == nil || testDraft.isEmpty)
            .accessibilityLabel("Save Voice Studio API Key")
            .accessibilityIdentifier("settings.voiceStudio.saveKey")

            if hasStoredAPIKey {
              Button("Remove Key") {
                Task { await removeAPIKey() }
              }
              .accessibilityLabel("Remove Voice Studio API Key")
              .accessibilityIdentifier("settings.voiceStudio.removeKey")
            }
          }

          Text(
            hasStoredAPIKey
              ? "An API key for \(settings.voiceStudioKind.displayName) is saved in Keychain."
              : "No API key stored in Keychain for \(settings.voiceStudioKind.displayName)."
          )
          .font(.caption)
          .foregroundStyle(.secondary)
        }

        if settings.voiceStudioKind == .gptSoVITS {
          gptSoVITSFields
        }

        HStack(spacing: 8) {
          testButton

          if settings.voiceStudioKind.supportsVoiceDiscovery {
            Button("Refresh Voices") {
              onVoicesChanged()
            }
            .disabled(!settings.voiceStudioEnabled)
            .accessibilityLabel("Refresh Voice Studio Voices")
            .accessibilityIdentifier("settings.voiceStudio.refreshVoices")
          }
        }

        if let statusMessage {
          Text(statusMessage)
            .font(.caption)
            .foregroundStyle(statusIsError ? Color.orange : Color.secondary)
            .accessibilityIdentifier("settings.voiceStudio.status")
        }
      }
    }
    .speakTooltip("Connect Voicebox, VoiceStudio, or GPT-SoVITS over HTTP(S) as a Read Aloud voice source.")
    .onChange(of: credentialIdentifier) { _, _ in
      apiKeyDraft = ""
      draftIdentifier = nil
      statusMessage = nil
    }
    .task(id: credentialIdentifier) {
      guard let identifier = credentialIdentifier else { return }
      let present = await environment.secureStorage.hasSecret(identifier: identifier)
      guard !Task.isCancelled, credentialIdentifier == identifier else { return }
      keyStatus = (identifier, present)
    }
  }

  private var testButton: some View {
    let config = settings.voiceStudioConfiguration
    let draft = testDraft
    let target = APIKeyTestTarget(typed: draft, studio: config, hasSavedKey: hasStoredAPIKey)
    let title = isTestingConnection ? "Testing…" : target.title
    return Button(title) {
      Task { await testConnection(config, target: target, draft: draft) }
    }
    .disabled(isTestingConnection || credentialIdentifier == nil || keyStatus?.identifier != credentialIdentifier
      || (target == .saved && !hasStoredAPIKey))
    .accessibilityLabel("\(title), Voice Studio")
    .accessibilityIdentifier("settings.voiceStudio.testConnection")
  }

  @ViewBuilder
  private var gptSoVITSFields: some View {
    VStack(alignment: .leading, spacing: 8) {
      TextField(
        "Reference Audio Clip Path",
        text: settingsBinding(\AppSettings.voiceStudioGPTSoVITSReferenceAudioPath),
        prompt: Text("/path/to/reference.wav")
      )
      .textFieldStyle(.roundedBorder)
      .accessibilityLabel("GPT-SoVITS Reference Audio Clip Path")
      .accessibilityIdentifier("settings.voiceStudio.gptSoVITS.referenceAudioPath")

      TextField(
        "Reference Prompt Text",
        text: settingsBinding(\AppSettings.voiceStudioGPTSoVITSReferencePromptText),
        prompt: Text("Transcript spoken in the reference clip")
      )
      .textFieldStyle(.roundedBorder)
      .accessibilityLabel("GPT-SoVITS Reference Prompt Text")
      .accessibilityIdentifier("settings.voiceStudio.gptSoVITS.referencePromptText")

      HStack(spacing: 12) {
        Picker(
          "Prompt Language",
          selection: settingsBinding(\AppSettings.voiceStudioGPTSoVITSPromptLanguage)
        ) {
          ForEach(VoiceStudioPreference.gptSoVITSSupportedLanguages, id: \.code) { language in
            Text(language.label).tag(language.code)
          }
        }
        .pickerStyle(.menu)
        .accessibilityLabel("GPT-SoVITS Reference Prompt Language")
        .accessibilityIdentifier("settings.voiceStudio.gptSoVITS.promptLanguage")

        Picker("Output Language", selection: settingsBinding(\AppSettings.voiceStudioGPTSoVITSTextLanguage)) {
          ForEach(VoiceStudioPreference.gptSoVITSSupportedLanguages, id: \.code) { language in
            Text(language.label).tag(language.code)
          }
        }
        .pickerStyle(.menu)
        .accessibilityLabel("GPT-SoVITS Output Language")
        .accessibilityIdentifier("settings.voiceStudio.gptSoVITS.textLanguage")
      }
    }
  }

}

extension VoiceStudioSettingsCard {
  private func saveAPIKey() async {
    guard let identifier = credentialIdentifier, draftIdentifier == identifier else { return }
    let cleaned = apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !cleaned.isEmpty else { return }
    do {
      try await environment.secureStorage.storeSecret(
        cleaned,
        identifier: identifier
      )
      guard credentialIdentifier == identifier else { return }
      apiKeyDraft = ""
      keyStatus = (identifier, true)
      statusIsError = false
      statusMessage = "Saved API key in Keychain for \(settings.voiceStudioKind.displayName)."
      onVoicesChanged()
    } catch {
      statusIsError = true
      statusMessage = "Failed to save Keychain API key: \(error.localizedDescription)"
    }
  }

  private func removeAPIKey() async {
    guard let identifier = credentialIdentifier else { return }
    do {
      try await environment.secureStorage.removeSecret(
        identifier: identifier
      )
      guard credentialIdentifier == identifier else { return }
      keyStatus = (identifier, false)
      statusIsError = false
      statusMessage = "Removed Keychain API key for \(settings.voiceStudioKind.displayName). "
        + APIKeyGuidance.removalAdvice
      onVoicesChanged()
    } catch {
      statusIsError = true
      statusMessage = "Failed to remove Keychain API key: \(error.localizedDescription)"
    }
  }

  private func testConnection(_ config: VoiceStudioConfiguration, target: APIKeyTestTarget, draft: String) async {
    guard config == settings.voiceStudioConfiguration else { return }
    isTestingConnection = true
    defer { isTestingConnection = false }

    do {
      let effectiveKey: String?
      switch target {
      case .entered: effectiveKey = draft
      case .saved:
        effectiveKey = try await environment.secureStorage.secret(identifier: config.apiKeyCredentialIdentifier)
      case .connection: effectiveKey = nil
      }
      guard config == settings.voiceStudioConfiguration, draft == testDraft else { return }
      let result = try await VoiceStudioAPI.testConnection(configuration: config, apiKey: effectiveKey)
      guard config == settings.voiceStudioConfiguration, draft == testDraft else { return }
      statusIsError = false
      statusMessage = target.result(result.detailMessage)
      onVoicesChanged()
    } catch {
      guard config == settings.voiceStudioConfiguration, draft == testDraft else { return }
      statusIsError = true
      statusMessage = target.result(error.localizedDescription)
    }
  }
}
