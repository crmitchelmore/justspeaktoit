#if os(iOS)
import SpeakCore
import SwiftUI

/// Setup requests show instructions only. The user starts the microphone
/// here and returns to the original field to dictate.
public struct KeyboardConnectSheet: View {
    @ObservedObject private var instantDictation = KeyboardInstantDictationCoordinator.shared
    @Environment(\.dismiss) private var dismiss

    public init() {}

    public var body: some View {
        NavigationStack {
            ScrollView {
                connectionDetails
            }
            .scrollBounceBehavior(.basedOnSize)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("keyboardConnectDoneButton")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear {
            // A pending setup request can outlive setup in a second pane.
            if isConnected { dismiss() }
        }
    }

    private var connectionDetails: some View {
        VStack(spacing: 20) {
            Image(systemName: symbol)
                .font(.system(size: 52, weight: .semibold))
                .foregroundStyle(isConnected ? Color.green : Color.accentColor)
                .accessibilityHidden(true)
            Text(title)
                .font(.title2.bold())
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            Text(detail)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if !isConnected && instantDictation.session?.isRecovering != true {
                Button {
                    Task { await instantDictation.startSession() }
                } label: {
                    Label("Start Keyboard Session", systemImage: "mic")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("keyboardConnectStartButton")
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
    }

    private var isConnected: Bool {
        instantDictation.isReady || instantDictation.isRecording
    }

    private var symbol: String {
        if isConnected { return "checkmark.circle.fill" }
        return instantDictation.errorMessage == nil ? "keyboard.badge.ellipsis" : "exclamationmark.triangle.fill"
    }

    private var title: String {
        if isConnected { return "Keyboard connected" }
        return "Keyboard session"
    }

    private var detail: String {
        if isConnected {
            return "Return to your text field and tap the mic. You can dictate again while the mic is ready."
        }
        if instantDictation.session?.isRecovering == true { return "The microphone is reconnecting." }
        if let error = instantDictation.errorMessage { return error }
        let profile = KeyboardDictationPreferencesStore.shared.profileSelection().selectedProfile
        return "\(profile.keyboardName) · \(profile.transcriptionSummary)\n\n"
            + "iOS requires Just Speak to start the microphone, even for on-device transcription. "
            + "The mic stays ready for five minutes. Idle audio is discarded."
    }
}
#endif
