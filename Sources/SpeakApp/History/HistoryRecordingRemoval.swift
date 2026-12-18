import Foundation
import SpeakCore

extension HistoryManager {
    func otherRecordingReferences(_ item: HistoryItem) -> Int {
        allItems.filter { $0.id != item.id && $0.audioFileURL == item.audioFileURL }.count
    }

    /// Hold the same exclusive gate as snapshot imports. Persist the local unlink
    /// before deleting any bytes; no text edits, tombstones, or sync callbacks.
    func removeRecording(_ expected: HistoryItem, references: Int, audio: AudioFileManager) async -> Bool {
        do {
            try await beginDataMigration()
            defer { endDataMigration() }
            let before = allItems
            guard let url = expected.audioFileURL, let index = before.firstIndex(where: { $0.id == expected.id }),
                  before[index].audioFileURL == url, before[index].presentationItem.bestTranscription != nil,
                  otherRecordingReferences(expected) == references else { return false }
            var after = before
            after[index].audioFileURL = nil
            if references > 0 {
                try await applyMigrationSnapshot(after, notifyChanges: false)
                return true
            }
            let others = after.compactMap(\.audioFileURL)
            guard let identity = await audio.exclusiveRecording(url, others: others) else { return false }
            try await applyMigrationSnapshot(after, notifyChanges: false)
            if await audio.removeUnlinkedRecording(url, identity: identity) { return true }
            try await applyMigrationSnapshot(before, notifyChanges: false)
        } catch {
            return false
        }
        return false
    }
}

extension AudioFileManager {
    func exclusiveRecording(_ url: URL, others: [URL]) async -> HistoryRecordingIdentity? {
        let stem = url.deletingPathExtension().lastPathComponent
        let components = stem.split(separator: "-", maxSplits: 1)
        guard components.count == 2, ["Recording", "Imported"].contains(String(components[0])),
              UUID(uuidString: String(components[1])) != nil,
              let identity = HistoryRecordingIdentity(url) else { return nil }
        let canonical = url.resolvingSymlinksInPath().standardizedFileURL
        let managed = await listRecordings()
        guard managed.contains(where: { $0.url.standardizedFileURL == canonical }),
              !others.contains(where: {
                  $0.resolvingSymlinksInPath().standardizedFileURL == canonical
                      || HistoryRecordingIdentity($0) == identity
              }) else { return nil }
        return identity
    }

    func removeUnlinkedRecording(_ url: URL, identity: HistoryRecordingIdentity) -> Bool {
        guard HistoryRecordingIdentity(url) == identity else { return false }
        removeRecording(at: url)
        return !FileManager.default.fileExists(atPath: url.path)
    }
}
