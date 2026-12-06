#if os(iOS)
import SpeakCore
import SwiftUI

/// Shown when the keyboard opened the app to connect Instant Dictation.
///
/// The app cannot send the user back to the app they were typing in (iOS has
/// no API for that), so the sheet confirms the connection and says how to go
/// back. Recording starts by itself when the keyboard reappears.
public struct KeyboardConnectSheet: View {
    @ObservedObject private var instantDictation = KeyboardInstantDictationCoordinator.shared
    @Environment(\.dismiss) private var dismiss

    public init() {}

    public var body: some View {
        NavigationStack {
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
                if !isConnected {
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
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("keyboardConnectDoneButton")
                }
            }
        }
        .presentationDetents([.medium, .large])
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
            return "Return to the text field, tap Speak, then tap Stop to insert your words."
        }
        return instantDictation.errorMessage
            ?? "Keep the microphone ready for five minutes. Idle audio is discarded. "
            + "Only words spoken after you tap Speak go to your selected transcription provider."
    }
}
#endif
