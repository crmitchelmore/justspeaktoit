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
                    session.session == nil ? "Start Keyboard Session" : "End Keyboard Session",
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
            let choice = KeyboardDictationProfileCatalog.selection(for: profile).selectedProfile
            if KeyboardLocalDictation.Model(profile: choice) != nil,
               !choice.polishes || KeyboardLocalDictation.skipPolish {
                return "\(name) · \(mode). Try Speak in the keyboard first. Start a session here if prompted."
            }
            return "\(name) · \(mode). Start a session for these settings or choose Apple Speech only in the keyboard."
        }
        return "\(name) · \(mode). Start here to keep the mic ready for five minutes. Idle audio is discarded."
    }
}
#endif
