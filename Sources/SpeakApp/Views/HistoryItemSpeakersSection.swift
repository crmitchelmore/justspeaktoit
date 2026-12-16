import SpeakCore
import SwiftUI

/// Names the speakers in a speaker-labelled History transcript. The new name
/// replaces the label in the saved transcript, so it syncs and shows everywhere.
struct HistoryItemSpeakersSection: View {
    @EnvironmentObject private var environment: AppEnvironment
    let item: HistoryItem

    var body: some View {
        let speakers = item.transcriptSpeakers
        if !speakers.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Label("Speakers", systemImage: "person.2.wave.2")
                    .font(.subheadline.weight(.semibold))
                Text("Name each speaker. Use \"\(SpeakerTranscript.youName)\" for yourself.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(Array(speakers.enumerated()), id: \.element) { index, label in
                    SpeakerNameField(label: label, index: index) { name in
                        Task { await environment.history.renameSpeaker(label, to: name, in: item) }
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("history.speakers")
        }
    }
}

private struct SpeakerNameField: View {
    let label: String
    let index: Int
    let rename: (String) -> Void
    @State private var name = ""

    var body: some View {
        HStack(spacing: 8) {
            TextField(label, text: $name)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: 220)
                .onSubmit(commit)
                .accessibilityLabel("Name for \(label)")
                .accessibilityIdentifier("history.speakers.name.\(index)")
            Button("You") { name = SpeakerTranscript.youName; commit() }
                .controlSize(.small)
                .disabled(label == SpeakerTranscript.youName)
                .accessibilityLabel("Mark \(label) as you")
                .accessibilityIdentifier("history.speakers.you.\(index)")
                .speakTooltip("Label this speaker as you.")
        }
        .onAppear { name = label }
        .onChange(of: label) { _, newLabel in name = newLabel }
    }

    private func commit() {
        guard let valid = SpeakerTranscript.validName(name), valid != label else {
            name = label
            return
        }
        rename(valid)
    }
}
