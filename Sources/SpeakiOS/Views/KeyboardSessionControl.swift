#if os(iOS)
import SpeakCore
import SwiftUI

/// Keep app-owned sessions available for any model.
struct KeyboardSessionControl: View {
    @Environment(\.iOSKeyboardDirectCaptureEnabled) private var directEnabled
    @ObservedObject private var session = KeyboardInstantDictationCoordinator.shared
    @ObservedObject private var settings = AppSettings.shared
    @State private var starting = false

    var body: some View {
        VStack(spacing: 6) {
            Button {
                if session.session != nil {
                    session.endSession()
                } else {
                    starting = true
                    Task { @MainActor in
                        defer { starting = false }
                        await session.startSession()
                    }
                }
            } label: {
                Label(
                    buttonTitle,
                    systemImage: session.session == nil ? "keyboard" : "stop.circle"
                )
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.bordered)
            .disabled(starting || session.isRecording)
            .accessibilityIdentifier("recorderKeyboardSession")
            Text(status)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("recorderKeyboardStatus")
        }
    }

    private var directModel: KeyboardLocalDictation.Model? {
        guard directEnabled, !KeyboardLocalDictation.sessionsOnly else { return nil }
        let config = settings.keyboardProfileConfiguration
        let profile = KeyboardDictationProfileCatalog.selection(for: config).selectedProfile
        guard !profile.polishes || KeyboardLocalDictation.skipPolish else { return nil }
        return KeyboardLocalDictation.Model(profile: profile)
    }

    private var buttonTitle: String {
        if session.session != nil { return "End Keyboard Session" }
        return directModel == nil ? "Start Keyboard Session" : "Use an App Session Instead"
    }

    private var status: String {
        if starting { return "Starting the microphone…" }
        if let error = session.errorMessage { return error }
        if session.session?.isRecovering == true { return "Reconnecting the microphone…" }
        let profile = settings.keyboardProfileConfiguration
        let name = ModelCatalog.iOSTranscriptionDisplayName(
            for: profile.transcriptionModelIdentifier, isBatch: profile.transcriptionMode == .batch
        )
        let mode = settings.transcriptionMode.displayName
        if session.isReady { return "Keyboard ready · \(name) · \(mode). Tap Speak in your keyboard." }
        if directEnabled, !KeyboardLocalDictation.sessionsOnly {
            if let model = directModel {
                guard KeyboardLocalDictation.microphoneGranted else {
                    return "Allow microphone access in Set Up Keyboard to dictate without a session."
                }
                if model == .apple { return "Tap Speak in the keyboard for live Apple Speech." }
                if KeyboardLocalDictation.isPublished(model) {
                    return "Keyboard · Apple live · \(model.displayName) final when ready. Apple finishes otherwise."
                }
                return "Keyboard · Apple Speech. Download \(model.displayName) in Set Up Keyboard for final text."
            }
            return "\(name) · \(mode). Start a session for these settings or choose Apple Speech only in the keyboard."
        }
        return "\(name) · \(mode). Start here to keep the mic ready for five minutes. Idle audio is discarded."
    }
}
#endif
