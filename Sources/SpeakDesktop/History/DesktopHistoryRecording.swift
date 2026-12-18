import Foundation
import SpeakCore

extension DesktopRecordingStore {
    /// A bounded header probe, not a promise that a native codec can decode the entire file.
    package func recordingState(_ record: Record) -> HistoryRecordingState {
        if record.isSyncedCopy { return .synced }
        if record.audioFilename.isEmpty { return .unlinked }
        guard let url = try? audioURL(for: record),
              RecordingAudioFormats.archiveExtensions.contains(url.pathExtension.lowercased()),
              let handle = try? FileHandle(forReadingFrom: url) else { return .unavailable }
        defer { try? handle.close() }
        guard let bytes = try? handle.read(upToCount: 64), bytes.count >= 12 else { return .unavailable }
        if url.pathExtension.lowercased() == "wav" {
            guard bytes.count > 44, bytes.starts(with: "RIFF".utf8),
                  bytes[8..<12].elementsEqual("WAVE".utf8) else { return .unavailable }
        }
        return .available
    }

    /// The copy owns new bytes. Never let retry or deletion mutate another record's file.
    package func copyRecording(_ original: Record, model: String) throws -> Record {
        let current = try record(id: original.id)
        guard !current.isSyncedCopy, current.audioFilename == original.audioFilename,
              current.localAudio == original.localAudio, recordingState(current) == .available else {
            throw DesktopHistoryDeletionError.changedAudioOwnership
        }
        let bytes = try readAudio(for: current, maximumBytes: 25_000_000)
        let id = UUID()
        let name = id.uuidString + "." + URL(fileURLWithPath: current.audioFilename).pathExtension
        var copy = Record(id: id, audioFilename: name, modelIdentifier: model)
        copy.languageIdentifier = current.languageIdentifier
        copy.captureSource = current.captureSource
        copy.importedFile = current.importedFile
        copy.recordedDuration = current.recordingDuration
        let output = directory.appendingPathComponent(name)
        try bytes.write(to: output, options: .withoutOverwriting)
        do {
            try save(copy)
        } catch {
            try? FileManager.default.removeItem(at: output)
            throw error
        }
        return copy
    }
}
