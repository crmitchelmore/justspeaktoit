#if os(iOS)
import SpeakCore
import SwiftUI
import UniformTypeIdentifiers

struct RecordingSoundSettings: View {
    @ObservedObject private var settings = AppSettings.shared
    @State private var selecting = false
    @State private var selectedSound = RecordingFeedbackSound.start
    @State private var names = Self.currentNames()
    @State private var message: String?

    var body: some View {
        Toggle("Play Start and Stop Sounds", isOn: $settings.recordingSoundsEnabled)
            .accessibilityIdentifier("recordingSoundsEnabledToggle")
            .fileImporter(
                isPresented: $selecting,
                allowedContentTypes: CustomRecordingSoundHost.apple.supportedExtensions.compactMap {
                    UTType(filenameExtension: $0)
                }
            ) { result in
                importSound(result, for: selectedSound)
            }
        if settings.recordingSoundsEnabled {
            Picker("Sound Profile", selection: $settings.recordingSoundProfile) {
                ForEach(RecordingFeedbackProfile.allCases) { profile in
                    Text(profile.displayName).tag(profile)
                }
            }
            .accessibilityIdentifier("recordingSoundProfilePicker")

            LabeledContent(
                "Volume", value: settings.recordingSoundVolume, format: .percent.precision(.fractionLength(0))
            )
            Slider(value: $settings.recordingSoundVolume, in: RecordingFeedbackDefaults.volumeRange, step: 0.01)
                .accessibilityLabel("Recording sound volume")
                .accessibilityIdentifier("recordingSoundVolumeSlider")
            SettingsFootnote(
                "Wait for the start sound to finish before speaking. App keyboard sessions, Action Button and "
                    + "Shortcuts use these sounds. Hands-free dictation stays silent.",
                alwaysShown: true
            )
            ForEach(RecordingFeedbackSound.allCases, id: \.self) { sound in
                row(sound)
            }
            Text(CustomRecordingSoundPolicy.guidance(for: .apple))
                .font(.footnote)
                .foregroundStyle(.secondary)
            if let message {
                Text(message).font(.footnote)
                    .accessibilityIdentifier("customRecordingSoundMessage")
            }
        }
    }

    private func row(_ sound: RecordingFeedbackSound) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent(sound == .start ? "Start" : "Stop", value: names[sound] ?? "Profile sound")
            HStack {
                Button("Choose…") {
                    selectedSound = sound
                    selecting = true
                }
                .accessibilityLabel("Choose custom \(sound.rawValue) sound")
                .accessibilityIdentifier("customRecordingSoundChoose.\(sound.rawValue)")
                Button("Play") {
                    message = IOSRecordingCues.preview(sound, settings: settings)
                        ? nil : "Stop recording before previewing a sound."
                }
                .accessibilityLabel("Play \(sound.rawValue) sound")
                .accessibilityIdentifier("customRecordingSoundPlay.\(sound.rawValue)")
                Button("Reset") {
                    IOSRecordingCues.store.reset(sound)
                    names = Self.currentNames()
                    message = nil
                }
                .disabled(names[sound] == nil)
                .accessibilityLabel("Reset \(sound.rawValue) sound to the profile sound")
                .accessibilityIdentifier("customRecordingSoundReset.\(sound.rawValue)")
            }
            .buttonStyle(.bordered)
        }
    }

    private func importSound(_ result: Result<URL, Error>, for sound: RecordingFeedbackSound) {
        do {
            let source = try result.get()
            let store = IOSRecordingCues.store
            var directory = store.directory
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
            let note = try CustomRecordingSoundImporter.importSound(from: source, for: sound, into: store)
            names = Self.currentNames()
            message = note ?? "Custom \(sound.rawValue) sound saved."
        } catch {
            message = error.localizedDescription
        }
    }

    private static func currentNames() -> [RecordingFeedbackSound: String] {
        var names: [RecordingFeedbackSound: String] = [:]
        for sound in RecordingFeedbackSound.allCases {
            names[sound] = IOSRecordingCues.store.displayName(for: sound)
        }
        return names
    }
}
#endif
