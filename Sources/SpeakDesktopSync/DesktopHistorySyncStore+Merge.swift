import SpeakCore
import SpeakDesktop
import SpeakSync

extension DesktopHistorySyncStore {
    /// Builds the local record for a remote entry. A recording made here keeps
    /// its audio, model and diagnostics; only the synced text changes.
    static func merge(
        _ entry: SyncableHistoryEntry,
        into existing: DesktopRecordingStore.Record?
    ) -> DesktopRecordingStore.Record {
        var record = existing ?? DesktopRecordingStore.Record(
            syncedID: entry.id,
            createdAt: entry.createdAt,
            modelIdentifier: entry.model,
            originPlatform: entry.originPlatform
        )
        if let raw = entry.rawTranscription {
            let previous = record.result
            record.result = TranscriptionResult(
                text: raw,
                segments: previous?.text == raw ? (previous?.segments ?? []) : [],
                confidence: previous?.confidence,
                duration: previous?.duration ?? entry.duration,
                modelIdentifier: previous?.modelIdentifier ?? entry.model,
                cost: previous?.cost,
                rawPayload: previous?.rawPayload,
                debugInfo: previous?.debugInfo
            )
        } else if record.isSyncedCopy {
            record.result = nil
        }
        record.processedText = entry.postProcessedText
        return record
    }
}
