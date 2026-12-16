import SpeakCore
import SwiftUI

/// Speaker labels for recordings that include system audio (meetings and
/// calls), with a warning when the selected model cannot tell speakers apart.
struct SpeakerLabelsSettingsCard: View, AppSettingsBindingProviding {
    @EnvironmentObject var settings: AppSettings

    var body: some View {
        SettingsCard(title: "Speaker labels", systemImage: "person.2.wave.2", tint: Color.purple) {
            VStack(alignment: .leading, spacing: 12) {
                Toggle(
                    "Label speakers in system audio",
                    isOn: settingsBinding(\AppSettings.identifySpeakersInSystemAudioEnabled)
                )
                .speakTooltip("Ask models marked Speakers to label who said what in system audio recordings.")
                .accessibilityIdentifier("settings.speakerLabels.toggle")

                Text(
                    "When a recording includes system audio, models marked \"\(SpeakerDiarization.badge)\" "
                        + "return Speaker 1, Speaker 2 and so on. Name the speakers in History."
                )
                .font(.caption)
                .foregroundStyle(.secondary)

                if let warning = settings.systemAudioSpeakerLabelWarning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .accessibilityIdentifier("settings.speakerLabels.warning")
                }
            }
        }
    }
}
