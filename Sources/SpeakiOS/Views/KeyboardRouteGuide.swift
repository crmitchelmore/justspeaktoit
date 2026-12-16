#if os(iOS)
import AVFoundation
import SpeakCore
import SwiftUI

/// The app can explain model compatibility. The live keyboard owns the
/// final decision because only that process knows its memory allowance.
struct KeyboardRouteGuide: View {
    @Environment(\.scenePhase) private var phase
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var downloads = IOSLocalModelManager.shared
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
            if automatic, let model = KeyboardLocalDictation.Model(profile: profile), model != .apple {
                finalModelDownload(model == .parakeetV2 ? FluidAudioLocalModels.parakeetTDTv2
                    : FluidAudioLocalModels.parakeetTDTv3)
            }
            NavigationLink("Choose a transcription model") {
                List { TranscriptionSettingsPage() }
                    .navigationTitle("Transcription")
            }
            .accessibilityIdentifier("keyboardChooseTranscriptionModel")
            if automatic {
                Text("Parakeet records until you tap Stop, even for longer messages. Apple Speech shows live words "
                    + "and can finish if Parakeet isn’t ready. Apple-only takes last up to two minutes. "
                    + "Cohere, Whisper and cloud models use a session.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text("Session-free takes go straight into the current field without saving to History. "
                    + "Tap a word to edit it. Send or Insert finishes one part and keeps listening. "
                    + "Switching fields or closing the keyboard cancels the take.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if #available(iOS 26, *) {
                    AppleSpeechPreparationView(
                        modelID: AppleLocalModels.isSpeechAnalyzerModel(profile.transcriptionModelIdentifier)
                            ? profile.transcriptionModelIdentifier : AppleLocalModels.dictationTranscriberModelID,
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
        let realtime = profile.transcriptionModelIdentifier == FluidAudioLocalModels.parakeetEOUID
        let source = realtime ? "Realtime stays selected for app recordings. " : ""
        guard IOSLocalTranscriptionModels.isReady(model.identifier) else {
            return source + "The keyboard uses Apple Speech until you download \(model.displayName) for final text."
        }
        guard published.contains(model) else {
            return source + "Apple Speech is the fallback while Just Speak prepares \(model.displayName)."
        }
        return source + "Apple shows live words. \(model.displayName) produces the final text when ready. "
            + "The first load can take a minute. You can dictate while it loads."
    }

    @ViewBuilder
    private func finalModelDownload(_ model: LocalTranscriptionModel) -> some View {
        switch downloads.state(for: model) {
        case .installed:
            EmptyView()
        case .downloading(let fraction):
            ProgressView("Downloading \(model.displayName)", value: fraction)
                .accessibilityIdentifier("keyboardFinalDownloadProgress")
            Button("Cancel download") { downloads.cancelDownload(model) }
                .accessibilityIdentifier("keyboardCancelFinalDownload")
        case .notInstalled, .failed:
            if case let .failed(reason) = downloads.state(for: model) {
                Text(reason).font(.footnote).foregroundStyle(.red)
            }
            Button("Download \(model.displayName) · about \(model.approximateSizeMB) MB") {
                downloads.download(model)
            }
            .accessibilityIdentifier("keyboardDownloadFinalModel")
        }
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
