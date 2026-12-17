#if os(iOS)
import SpeakCore
import SwiftUI

/// Names the speakers in a speaker-labelled History transcript. The new name
/// replaces the label in the saved transcript, so it syncs and shows everywhere.
struct HistorySpeakersMenu: View {
    let speakers: [String]
    let itemID: UUID
    /// Names from recent History (`SpeakerNameMemory`), offered as one-tap choices.
    var recentNames: [String] = []
    let onRename: (String, String) -> Void
    @State private var renaming: String?
    @State private var name = ""

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) { chips }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("historySpeakers-\(itemID)")
            .alert("Name speaker", isPresented: Binding(
                get: { renaming != nil }, set: { if !$0 { renaming = nil } }
            )) {
                TextField("Name", text: $name)
                    .accessibilityIdentifier("historySpeakerNameField")
                Button("Save") {
                    if let label = renaming, let valid = SpeakerTranscript.validName(name), valid != label {
                        onRename(label, valid)
                    }
                    renaming = nil
                }
                .accessibilityIdentifier("historySpeakerNameSave")
                Button("Cancel", role: .cancel) { renaming = nil }
                    .accessibilityIdentifier("historySpeakerNameCancel")
            } message: {
                Text("Replaces \(renaming ?? "the label") in this transcript and syncs to your other devices.")
            }
    }

    private var chips: some View {
        HStack(spacing: 6) {
            Image(systemName: "person.2.wave.2")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            ForEach(Array(speakers.enumerated()), id: \.element) { index, label in
                Menu {
                    Button("Rename…") {
                        name = label
                        renaming = label
                    }
                    .accessibilityIdentifier("historySpeakerRename-\(index)")
                    Button("Mark as \(SpeakerTranscript.youName)") {
                        onRename(label, SpeakerTranscript.youName)
                    }
                    .disabled(label == SpeakerTranscript.youName)
                    .accessibilityIdentifier("historySpeakerYou-\(index)")
                    let recent = recentNames.filter { !speakers.contains($0) }
                    ForEach(Array(recent.enumerated()), id: \.element) { offset, name in
                        Button(name) { onRename(label, name) }
                            .accessibilityIdentifier("historySpeakerRecent-\(index)-\(offset)")
                    }
                } label: {
                    Text(label)
                        .font(.caption)
                        .lineLimit(1)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .accessibilityLabel("Speaker \(label)")
                .accessibilityHint("Rename this speaker or mark them as you")
                .accessibilityIdentifier("historySpeaker-\(itemID)-\(index)")
            }
        }
    }
}
#endif
