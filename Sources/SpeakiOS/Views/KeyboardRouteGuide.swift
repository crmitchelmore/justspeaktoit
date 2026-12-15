#if os(iOS)
import AVFoundation
import SpeakCore
import SwiftUI

/// The app can explain model compatibility. The live keyboard owns the
/// final decision because only that process knows its memory allowance.
struct KeyboardRouteGuide: View {
    @Environment(\.scenePhase) private var phase
    @ObservedObject private var settings = AppSettings.shared
    @State private var observation: KeyboardHandoffSignalObservation?
    @State private var published = Set<KeyboardLocalDictation.Model>()
    @State private var automatic = !KeyboardLocalDictation.sessionsOnly
    @State private var skipPolish = KeyboardLocalDictation.skipPolish
    @State private var permission = AVAudioApplication.shared.recordPermission

    private var profile: KeyboardDictationProfileOption {
        KeyboardDictationProfileCatalog.selection(for: settings.keyboardProfileConfiguration).selectedProfile
    }

    var body: some View {
        SearchableSettingsSection("Keyboard dictation") {
            Toggle("Dictate without a session when possible", isOn: $automatic)
                .accessibilityIdentifier("keyboardAutomaticCapture")
                .onChange(of: automatic) { _, enabled in
                    KeyboardLocalDictation.sessionsOnly = !enabled
                    KeyboardHandoffSignal.postStatusChanged()
                }
            Toggle("Skip polish for session-free dictation", isOn: $skipPolish)
                .onChange(of: skipPolish) { _, enabled in
                    KeyboardLocalDictation.skipPolish = enabled
                    KeyboardHandoffSignal.postStatusChanged()
                }
                .disabled(!automatic)
                .accessibilityIdentifier("keyboardSkipPolish")
            if automatic { microphone }
            VStack(alignment: .leading, spacing: 5) {
                Label(profile.keyboardName, systemImage: "waveform")
                Text(guidance)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("keyboardRouteAdvice")
            NavigationLink("Choose a transcription model") {
                List { TranscriptionSettingsPage() }
                    .navigationTitle("Transcription")
            }
            .accessibilityIdentifier("keyboardChooseTranscriptionModel")
            if automatic {
                Text("For up to two minutes of live text, choose Apple Speech only in the keyboard. "
                    + "For text after Stop, choose Local › Batch › Parakeet TDT. "
                    + "Use a session for Parakeet Realtime, Cohere, Whisper or cloud models.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text("Session-free takes go straight into the current field without saving to History. "
                    + "Switching fields or closing the keyboard cancels the take. Use a session for longer recordings.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if #available(iOS 26, *) {
                    AppleSpeechPreparationView(
                        modelID: AppleLocalModels.dictationTranscriberModelID,
                        localeIdentifier: settings.preferredModelLanguage ?? Locale.current.identifier
                    )
                }
            }
        }
        .onAppear {
            observation = KeyboardHandoffSignal.observeStatusChanges {
                MainActor.assumeIsolated { refreshPublishedModels() }
            }
            refreshPublishedModels()
            refreshPermission()
        }
        .onDisappear {
            observation?.invalidate()
            observation = nil
        }
        .onChange(of: phase) { _, phase in if phase == .active { refreshPermission() } }
    }

    private var guidance: String {
        guard automatic else { return "Start a session below before dictating with any model." }
        guard let model = KeyboardLocalDictation.Model(profile: profile) else {
            return "Start a session for this model. To dictate without opening Just Speak, choose Apple Speech only."
        }
        if profile.polishes && !skipPolish {
            return "Polish uses a session. Skip polish above to let the keyboard run this model on its own."
        }
        if permission != .granted { return "Allow the microphone in Just Speak to use session-free dictation." }
        if model == .apple {
            return "Prepare the selected language in Transcription. Tap Speak in the keyboard for live text."
        }
        guard IOSLocalTranscriptionModels.isReady(model.identifier) else {
            return "Download this model in Local › Batch, then tap Use to prepare it for the keyboard."
        }
        guard published.contains(model) else {
            return "The app has this download. Reopen Just Speak to finish preparing the keyboard copy, "
                + "or start a session now."
        }
        return "Ready to try in the keyboard. Tap Speak and wait for Listening. The first load can take a minute. "
            + "Speak for up to 60 seconds. If memory is low, start a session."
    }

    @ViewBuilder
    private var microphone: some View {
        if permission == .undetermined {
            Button("Allow microphone access") {
                Task {
                    _ = await AVAudioApplication.requestRecordPermission()
                    refreshPermission()
                }
            }
            .accessibilityIdentifier("keyboardMicrophonePermission")
        } else if permission != .granted {
            Label("Allow microphone access in iOS Settings for Just Speak.", systemImage: "mic.slash")
                .foregroundStyle(.secondary)
        }
    }

    private func refreshPublishedModels() {
        let available = Set(KeyboardLocalDictation.Model.allCases.filter(KeyboardLocalDictation.isPublished))
        if available != published { published = available }
    }

    private func refreshPermission() {
        permission = AVAudioApplication.shared.recordPermission
        KeyboardLocalDictation.microphoneGranted = permission == .granted
        KeyboardHandoffSignal.postStatusChanged()
    }
}
#endif
