import SpeakCore
import SwiftUI

/// Names the speakers in a speaker-labelled History transcript. The new name
/// replaces the label in the saved transcript, so it syncs and shows everywhere.
struct HistoryItemSpeakersSection: View {
    @EnvironmentObject private var environment: AppEnvironment
    /// Observed so the Recent menu follows renames and deletions elsewhere in History.
    @EnvironmentObject private var history: HistoryManager
    let item: HistoryItem

    var body: some View {
        let speakers = item.transcriptSpeakers
        if !speakers.isEmpty {
            // Names from recent History, so a regular colleague is one click away.
            let recent = SpeakerNameMemory.recentNames(
                from: history.allItems.lazy.map(\.transcriptSpeakers)
            ).filter { !speakers.contains($0) }
            VStack(alignment: .leading, spacing: 8) {
                Label("Speakers", systemImage: "person.2.wave.2")
                    .font(.subheadline.weight(.semibold))
                Text("Name each speaker. Use \"\(SpeakerTranscript.youName)\" for yourself.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(Array(speakers.enumerated()), id: \.element) { index, label in
                    SpeakerNameField(label: label, index: index, recentNames: recent) { name in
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
    let recentNames: [String]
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
            if !recentNames.isEmpty {
                Menu("Recent") {
                    ForEach(Array(recentNames.enumerated()), id: \.element) { offset, recent in
                        Button(recent) { name = recent; commit() }
                            .accessibilityIdentifier("history.speakers.recent.\(index).\(offset)")
                    }
                }
                .controlSize(.small)
                .fixedSize()
                .accessibilityLabel("Recent names for \(label)")
                .accessibilityIdentifier("history.speakers.recentMenu.\(index)")
                .speakTooltip("Use a name from earlier recordings.")
            }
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
