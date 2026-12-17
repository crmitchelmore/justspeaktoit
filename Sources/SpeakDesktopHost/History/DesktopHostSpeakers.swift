import Foundation
import SpeakCore
import SpeakDesktop

extension DesktopHostController {
    /// Names a speaker in a History record (`text`: record ID, label and name on
    /// separate lines). The name replaces the label in every saved transcript,
    /// so it syncs with the text and shows on every platform.
    package func renameSpeaker(_ text: String) async {
        let previous = speakerRename
        let rename = Task { [weak self] in
            await previous?.value
            await self?.applySpeakerRename(text)
        }
        speakerRename = rename
        await rename.value
    }

    private func applySpeakerRename(_ text: String) async {
        let parts = text.components(separatedBy: "\n")
        guard canUseHistory, parts.count == 3, let id = UUID(uuidString: parts[0]),
              let record = history[id] else { return }
        guard let renamed = record.renamingSpeaker(parts[1], to: parts[2]) else { return }
        do {
            try await saveRecord(renamed)
            if selectedHistoryID == id {
                transcript = renamed.text(for: transcriptVariant) ?? ""
                Platform.historyPresentation(
                    renamed, variant: transcriptVariant, status: "Named \(parts[1]) as \(parts[2])."
                )
            }
        } catch {
            update("The speaker name could not be saved: \(error.localizedDescription)")
        }
    }
}

extension DesktopHostPlatform {
    package static func historySpeakerNames(_ names: [String]) {}
}

extension DesktopHostController {
    /// Names from the newest 200 records, offered by Name speakers.
    func publishSpeakerNames() {
        let recent = history.values.sorted { $0.createdAt > $1.createdAt }.prefix(200).map(\.transcriptSpeakers)
        Platform.historySpeakerNames(SpeakerNameMemory.recentNames(from: Array(recent)))
    }
}
