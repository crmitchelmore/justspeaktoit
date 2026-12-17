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
            .sheet(isPresented: Binding(
                get: { renaming != nil }, set: { if !$0 { renaming = nil } }
            )) {
                if let label = renaming {
                    editor(for: label)
                        .presentationDetents([.medium, .large])
                }
            }
    }

    private func editor(for label: String) -> some View {
        let valid = SpeakerTranscript.validName(name)
        let warning = SpeakerTranscript.mergeWarning(for: label, proposedName: name, speakers: speakers)
        return NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                        .accessibilityIdentifier("historySpeakerNameField")
                } footer: {
                    if valid == nil {
                        Text(SpeakerTranscript.nameGuidance)
                    } else if let warning {
                        Text(warning)
                    } else {
                        Text("Replaces \(label) in this transcript and syncs to your other devices.")
                    }
                }
            }
            .navigationTitle("Name speaker")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(warning == nil ? "Save" : "Merge") {
                        guard let valid, valid != label else { return }
                        onRename(label, valid)
                        renaming = nil
                    }
                    .disabled(valid == nil || valid == label)
                    .accessibilityIdentifier("historySpeakerNameSave")
                }
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { renaming = nil }
                        .accessibilityIdentifier("historySpeakerNameCancel")
                }
            }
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
                        let you = SpeakerTranscript.youName
                        if SpeakerTranscript.mergeWarning(for: label, proposedName: you, speakers: speakers) != nil {
                            name = you
                            renaming = label
                        } else {
                            onRename(label, you)
                        }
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
