import Foundation
import SpeakCore
import SpeakDesktop

struct DesktopHistoryCache: Sendable {
    struct Review: Sendable {
        let id: UUID
        let diff: HistoryCleanupDiff
        var index = 0
    }

    var insights: DesktopHistoryInsights?
    var revision: UInt64 = 0
    var available: Set<UUID> = []
    var scannedRevision: UInt64?
    var scan: Task<Void, Never>?
    var review: Review?

    mutating func invalidate() {
        revision &+= 1
        insights = nil
        review = nil
        scan?.cancel()
    }
}

extension DesktopHostController {
    package func reviewHistory(_ identifier: String, action: Int) async {
        switch action {
        case -2: await deleteHistoryRecording(identifier)
        case -1: nextHistoryChange(identifier)
        case 0...: await transcribeHistoryCopy(identifier, modelIndex: action)
        default: break
        }
    }

    func scheduleRecordingScan() {
        guard historyFilterDraft.recordingOnly == true else { return }
        historyCache.scannedRevision = nil
        historyCache.scan?.cancel()
        let revision = historyCache.revision
        let records = Array(history.values)
        historyCache.scan = Task { [weak self, store] in
            var found: Set<UUID> = []
            for record in records {
                guard !Task.isCancelled else { return }
                if await store.recordingState(record) == .available { found.insert(record.id) }
            }
            guard !Task.isCancelled else { return }
            await self?.publishRecordingScan(revision: revision, ids: found)
        }
    }

    private func publishRecordingScan(revision: UInt64, ids: Set<UUID>) {
        guard !closed, revision == historyCache.revision, historyFilterDraft.recordingOnly == true else { return }
        historyCache.available = ids
        historyCache.scannedRevision = revision
        historyCache.scan = nil
        refreshHistory()
    }

    func recoveryCaption(_ record: DesktopRecordingStore.Record, audio: HistoryRecordingState) -> String {
        let hasText = record.displayText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        guard record.historyFailureCaption != nil || !hasText else { return "\(audio.rawValue). " }
        let summary = HistoryRecovery.summary(
            audio: audio, hasText: hasText, final: record.failure == nil ? true : nil,
            delivery: record.localDelivery?.caption
        )
        return "\(summary). "
    }

    package func nextHistoryChange(_ identifier: String) {
        guard canUseHistory, let id = UUID(uuidString: identifier), id == selectedHistoryID,
              let record = history[id], isVisible(id) else { return }
        guard record.hasTranscriptVariants, let raw = record.originalText, let polished = record.displayText else {
            update("Both original and processed text are needed to compare cleanup changes.")
            return
        }
        if let review = historyCache.review, review.id == id {
            historyCache.review?.index = (review.index + 1) % max(1, review.diff.changes.count)
        } else {
            historyCache.review = .init(id: id, diff: HistoryCleanupDiff(original: raw, polished: polished))
        }
        if let review = historyCache.review { update(review.diff.caption(at: review.index)) }
    }

    package func deleteHistoryRecording(_ identifier: String) async {
        guard canUseHistory, let id = UUID(uuidString: identifier), id == selectedHistoryID,
              let record = history[id], isVisible(id), !refuseSyncedAudio(record) else { return }
        beginBusyOperation()
        defer { finishBusyOperation() }
        do {
            try await playback.stopSavedAudioAndWait()
            guard !closed else { return }
            let detached = try await store.deleteRecording(keeping: record)
            indexHistory(detached)
            refreshHistory()
            update("Recording deleted. The transcript was kept.")
        } catch {
            update("Could not delete the recording: \(error.localizedDescription)")
        }
    }

    package func transcribeHistoryCopy(_ identifier: String, modelIndex: Int) async {
        let slots = DesktopHostModels.snapshot.entries
        guard canUseHistory, let id = UUID(uuidString: identifier), id == selectedHistoryID,
              let record = history[id], isVisible(id), !refuseSyncedAudio(record) else { return }
        guard slots.indices.contains(modelIndex), slots[modelIndex].isAvailable, !slots[modelIndex].isLive else {
            update("Choose an available batch model for the copy.")
            return
        }
        let model = slots[modelIndex].option.id
        beginBusyOperation()
        defer { finishBusyOperation() }
        do {
            try await playback.stopAndWait()
            guard !closed else { return }
            _ = try requireCredentialOrLocalModel(model)
            try requireCloudSharing([
                DesktopHostCloudSharing.transcription(model: model),
                DesktopHostCloudSharing.postProcessing(settings.postProcessing ?? .init())
            ])
            let audio = try await store.audioURL(for: record)
            try DesktopHostImport.validate(audio)
            try checkUploadSize(audio, model: model)
            guard !closed else { return }
            let copy = try await store.copyRecording(record, model: model)
            indexHistory(copy)
            selectedHistoryID = copy.id
            refreshHistory()
            guard !closed else { return }
            await transcribe(copy, duration: copy.recordingDuration ?? 0, output: nil)
        } catch {
            update("Could not transcribe a copy: \(error.localizedDescription)", state: 0)
        }
    }
}
