#if os(iOS)
import SpeakCore
import SwiftUI
import UIKit

public struct KeyboardSetupView: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.iOSKeyboardDirectCaptureEnabled) private var directCaptureEnabled
    @State private var observation: KeyboardExtensionObservation?
    @State var deliveryPreferences = KeyboardDeliveryStore.shared.preferences()
    @State var gesturePreferences = KeyboardDictationPreferencesStore.shared.gesturePreferences()
    @State var spokenFormatting = KeyboardDictationPreferencesStore.shared.spokenFormattingOptions()
    @State var audioPreferences = KeyboardDictationPreferencesStore.shared.audioPreferences()
    @State private var activeInputModeCount = UITextInputMode.activeInputModes.count
    @ObservedObject private var instantDictation = KeyboardInstantDictationCoordinator.shared

    public init() {}

    public var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    Image(systemName: "keyboard.badge.ellipsis")
                        .font(.system(size: 42, weight: .semibold))
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    Text("Dictate in any app, right from the keyboard")
                        .font(.title2.bold())
                    Text(
                        directCaptureEnabled
                            ? "Tap Speak for live Apple text. Parakeet can refine it when you stop. "
                                + "Apple finishes the transcript if Parakeet isn’t ready."
                            : "This version records through Just Speak. Start a session, then dictate "
                                + "from the keyboard while the microphone is ready."
                    )
                    .foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
            }

            Section("Setup") {
                setupStep(
                    number: 1,
                    title: "Add the keyboard",
                    detail: "Settings › General › Keyboard › Keyboards › Add New Keyboard › Just Speak."
                )
                setupStep(
                    number: 2,
                    title: "Allow Full Access",
                    detail: "Open Just Speak in the keyboard list and turn on Allow Full Access."
                )
                setupStep(
                    number: 3,
                    title: "Tap the mic and speak",
                    detail: directCaptureEnabled
                        ? "Allow microphone access, switch to Just Speak with the globe key, then tap Speak. "
                            + "Wait for Listening before you talk. Tap Stop to insert."
                        : "Start a keyboard session below, then hold the globe key in any text field, "
                            + "pick Just Speak, and tap the mic."
                )

                Button {
                    guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                    openURL(url)
                } label: {
                    Label("Open iOS Settings", systemImage: "gear")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("openKeyboardSettingsButton")
            }

            if directCaptureEnabled { KeyboardRouteGuide() }

            Section("Observed Status") {
                statusRow(
                    title: "Keyboard opened",
                    isReady: observation != nil,
                    readyText: observation.map { "Seen \($0.lastSeenAt.formatted(.relative(presentation: .named)))" }
                        ?? "Not yet observed"
                )
                statusRow(
                    title: "Full Access",
                    isReady: observation?.hadFullAccess == true,
                    readyText: fullAccessStatus
                )
                Text(
                    "iOS does not tell apps which keyboards are enabled. "
                        + "These indicators update after the Just Speak keyboard has been opened once."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Section("Instant Dictation") {
                statusRow(
                    title: "Keyboard microphone",
                    isReady: instantDictation.isReady || instantDictation.isRecording,
                    readyText: instantDictationStatus
                )

                Button {
                    if instantDictation.session == nil {
                        Task {
                            await instantDictation.startSession()
                        }
                    } else {
                        instantDictation.endSession()
                    }
                } label: {
                    Label(
                        instantDictationButtonTitle,
                        systemImage: instantDictation.session == nil ? "mic.badge.plus" : "stop.circle"
                    )
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .tint(instantDictation.session == nil ? .accentColor : .red)
                .disabled(instantDictation.isRecording)
                .accessibilityIdentifier("keyboardInstantDictationButton")

                Text(
                    "Choose Model in the keyboard to use your selected transcription model and polish settings. "
                        + "Apple uses Apple Speech without polish. Streaming shows words as you speak. "
                        + "Batch transcribes after you stop."
                )
                .font(.caption)
                .foregroundStyle(.secondary)

                Text(
                    "Start Keyboard Session keeps the microphone ready for five minutes. "
                        + "Tap the mic in the keyboard to record. Idle audio is discarded immediately."
                )
                .font(.caption)
                .foregroundStyle(.secondary)

                if let errorMessage = instantDictation.errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            afterInsertingSection

            Section("Why Full Access?") {
                Label(
                    "Lets the keyboard exchange private dictation state with Just Speak",
                    systemImage: "arrow.left.arrow.right"
                )
                Label(
                    "Shares your language choice and dictation state with the app",
                    systemImage: "gearshape.2"
                )
                Label(
                    "Required by iOS for the shared App Group and network access",
                    systemImage: "lock.open"
                )
                Text(
                    "The keyboard reads bounded text immediately before and after the cursor only to place "
                        + "dictated words safely, and never stores or transmits that context. "
                        + (directCaptureEnabled
                            ? "Session-free dictation uses a local WebKit microphone page after you tap Speak. "
                                + "Audio stays on this device. A session can use your selected cloud services."
                            : "Just Speak records the audio. The selected model determines where it is transcribed.")
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Section("Where It Won’t Appear") {
                limitation("Secure password fields", symbol: "lock.fill")
                limitation("Phone-pad fields", symbol: "phone.fill")
                limitation("Apps that disable third-party keyboards", symbol: "app.badge")
            }
        }
        .navigationTitle("Just Speak Keyboard")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear(perform: refresh)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                refresh()
            }
        }
    }

    private var fullAccessStatus: String {
        guard let observation else { return "Open the keyboard to check" }
        return observation.hadFullAccess ? "Observed on" : "Observed off"
    }

    private var instantDictationStatus: String {
        if instantDictation.session?.isRecovering == true { return "Reconnecting microphone" }
        guard let session = instantDictation.session,
              instantDictation.isReady || instantDictation.isRecording else {
            return instantDictation.isEnabled ? "Needs reconnect" : "Off"
        }
        if session.phase == .recording { return "Recording" }
        return "Ready for this five-minute session"
    }

    private var instantDictationButtonTitle: String {
        if instantDictation.session != nil {
            return "End Keyboard Session"
        }
        return "Start Keyboard Session"
    }

    private func setupStep(number: Int, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(.headline)
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(.tint, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Step \(number), \(title). \(detail)")
    }

    private func statusRow(title: String, isReady: Bool, readyText: String) -> some View {
        HStack {
            Label(title, systemImage: isReady ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(isReady ? .green : .secondary)
            Spacer()
            Text(readyText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func limitation(_ text: String, symbol: String) -> some View {
        Label(text, systemImage: symbol)
            .foregroundStyle(.secondary)
    }

    private func refresh() {
        observation = KeyboardHandoffStore.shared.extensionObservation()
        deliveryPreferences = KeyboardDeliveryStore.shared.preferences()
        gesturePreferences = KeyboardDictationPreferencesStore.shared.gesturePreferences()
        spokenFormatting = KeyboardDictationPreferencesStore.shared.spokenFormattingOptions()
        audioPreferences = KeyboardDictationPreferencesStore.shared.audioPreferences()
        activeInputModeCount = UITextInputMode.activeInputModes.count
        // Keep the keyboard's chips in sync with the app preferences.
        KeyboardDictationPreferencesStore.shared.mirrorAppPreference(
            selectedIdentifier: AppSettings.shared.preferredLocaleIdentifier
        )
        AppSettings.shared.publishKeyboardProfileSelection()
    }
}

private extension KeyboardSetupView {
    /// Lives in an extension so the view body stays inside the type-length
    /// budget; it is one section of the same form.
    @ViewBuilder
    var afterInsertingSection: some View {
        Section("After Inserting") {
            Toggle("Push-to-talk on hold", isOn: pushToTalkEnabled)
                .accessibilityIdentifier("keyboardPushToTalkToggle")
            Toggle("Start on keyboard switch during a session", isOn: autoStartOnSwitch)
                .accessibilityIdentifier("keyboardAutoStartToggle")
            Toggle("Spoken punctuation and lists", isOn: spokenFormattingEnabled)
                .accessibilityIdentifier("keyboardSpokenFormattingToggle")
            if spokenFormatting.enabled {
                Picker("Dictation style", selection: dictationStylePreset) {
                    ForEach(DictationStylePreset.allCases) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }
                .accessibilityIdentifier("keyboardDictationStylePicker")
            }
            Picker("Keep microphone warm", selection: warmMicDuration) {
                ForEach(KeyboardWarmMicDuration.allCases) { duration in
                    Text(duration.displayName).tag(duration)
                }
            }
            .accessibilityIdentifier("keyboardWarmMicDurationPicker")
            Toggle("Voice isolation", isOn: voiceIsolationEnabled)
                .accessibilityIdentifier("keyboardVoiceIsolationToggle")
            if AppleFoundationCleanupService.isAvailable {
                Toggle("Apple Intelligence cleanup", isOn: foundationCleanupEnabled)
                    .accessibilityIdentifier("keyboardFoundationCleanupToggle")
            }
            Toggle("Hand the keyboard back", isOn: handsBackAfterInsert)
                .accessibilityIdentifier("keyboardHandBackToggle")
            Toggle("Insert a waiting transcript automatically", isOn: autoInsertsMatchingPickup)
                .accessibilityIdentifier("keyboardAutoInsertToggle")
            Toggle("Show words while you speak", isOn: streamsMarkedText)
                .accessibilityIdentifier("keyboardMarkedTextToggle")
            if let coaching = KeyboardHandBackPolicy.coaching(
                preferences: deliveryPreferences,
                activeInputModeCount: activeInputModeCount
            ) {
                Text(coaching)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text(
                "A transcript from any source waits in the keyboard as a one-tap chip for "
                    + "\(Int(KeyboardPickupOffer.latePickupLifetime / 60)) minutes. "
                    + "Automatic insertion only ever fires in the very same text field the "
                    + "capture started in \u{2014} never into whatever happens to be focused. "
                    + "Everything else stays one deliberate tap."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            Text(
                "While you speak, words appear in the field underlined, the way the system "
                    + "keyboard shows dictation, and are confirmed when you stop. They are never "
                    + "shown in a password field. If an app handles underlined text badly, turn "
                    + "this off \u{2014} the transcript still arrives, all at once at the end."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}
#endif
