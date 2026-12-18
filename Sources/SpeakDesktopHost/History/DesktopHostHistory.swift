import Foundation
import SpeakCore
import SpeakDesktop

extension DesktopHostController {
    package func indexHistory(_ record: DesktopRecordingStore.Record) {
        history[record.id] = record
        historySearchText[record.id] = DesktopHistorySearch.searchText(for: record)
    }

    /// Records matching the current search, newest first. Filtering changes
    /// only which rows are shown; records and transcripts are never modified.
    func visibleHistory() -> [DesktopRecordingStore.Record] {
        let records = historyFilterDraft.recordingOnly == true
            ? history.values.filter { historyCache.available.contains($0.id) } : Array(history.values)
        return DesktopHistorySearch.filter(records, query: historyQuery, constraints: historyFilter) { record in
            historySearchText[record.id] ?? DesktopHistorySearch.searchText(for: record)
        }
    }

    /// The page of `visible` the native list shows. The window grows to keep
    /// the selected record listed, so paging alone never hides a selection.
    func displayedHistory(_ visible: [DesktopRecordingStore.Record]) -> ArraySlice<DesktopRecordingStore.Record> {
        if let selected = selectedHistoryID, let index = visible.firstIndex(where: { $0.id == selected }) {
            historyPage.reveal(index: index)
        }
        return visible.prefix(historyPage.visibleCount(of: visible.count))
    }

    /// The native list scrolled to its end: show the next page of matches.
    package func loadMoreHistory() {
        guard !closed else { return }
        let visible = visibleHistory()
        guard historyPage.loadMore(total: visible.count) else { return }
        refreshHistory(visible: visible, selectRecord: false)
    }

    package func refreshHistory(selectRecord: Bool = false) {
        guard !closed else { return }
        if historyFilterDraft.recordingOnly == true, historyCache.scannedRevision != historyCache.revision {
            scheduleRecordingScan()
            return
        }
        refreshHistory(visible: visibleHistory(), selectRecord: selectRecord)
    }

    private func refreshHistory(visible: [DesktopRecordingStore.Record], selectRecord: Bool) {
        publishSpeakerNames()
        Platform.historyManagement(identifiers: history.keys.sorted { $0.uuidString < $1.uuidString })
        Platform.historyFilters(
            models: historyFilterModels(), selection: historyFilterDraft
        )
        paletteHistory.items = CommandPaletteHistoryItem.newest(history.values) { record in
            historySearchText[record.id] ?? DesktopHistorySearch.searchText(for: record)
        }
        let all = historyCache.insights ?? DesktopHistoryInsights(records: history.values)
        historyCache.insights = all
        Platform.historyInsights(all: all, visible: visible.count == history.count
            ? all : DesktopHistoryInsights(records: visible))
        if let selected = selectedHistoryID, !visible.contains(where: { $0.id == selected }) {
            // The displayed record no longer matches the search. Drop the stale
            // text and action target rather than acting on a hidden record.
            selectedHistoryID = nil
            transcript = ""
            transcriptVariant = .processed
            playback.stop(announcing: false)
            stopReadAloud()
            Platform.history(Array(displayedHistory(visible)), selected: nil, selectRecord: selectRecord)
            Platform.transcriptVariant(nil, for: nil, switchable: false)
            update(
                "The selected recording is hidden by this search or filter. Clear it or choose a matching recording.",
                transcript: ""
            )
            return
        }
        Platform.history(Array(displayedHistory(visible)), selected: selectedHistoryID, selectRecord: selectRecord)
    }

    /// Startup renders the restored selection through the same record-bound
    /// path as later selections, while an empty History can display global text.
    func showSelectedHistory(status: String, state: Int32) {
        if let id = selectedHistoryID, let record = history[id] {
            Platform.recordingState(state)
            Platform.historyPresentation(record, variant: transcriptVariant, status: status)
        } else {
            update(status, transcript: transcript, state: state)
        }
    }

    package func selectHistory(_ identifier: String) async {
        guard canUseHistory, let id = UUID(uuidString: identifier),
              let record = history[id], isVisible(id) else { return }
        // A different record is displayed: the previous record's playback ends
        // and its late progress reports are rejected by the record-bound window.
        let revision = historyCache.revision
        let audio = await store.recordingState(record)
        guard revision == historyCache.revision, canUseHistory, isVisible(id) else { return }
        playback.stop(unless: id)
        if selectedHistoryID != id { stopReadAloud() }
        selectedHistoryID = id
        transcript = record.text(for: .processed) ?? ""
        let status = record.historyFailureCaption
            ?? record.localDelivery.map { "Saved transcript. \($0.caption)" }
            ?? (record.hasTranscriptVariants
                ? "Saved transcript. Transcript version switches between the processed and original text."
                : "Saved transcript. Retry uses this recording’s original model.")
        transcriptVariant = .processed
        let retry = audio == .available ? "\(OpeningAudioLoss.retry) " : ""
        let warning = record.openingAudioDrops == nil ? "" : "\(OpeningAudioLoss.warning) \(retry)"
        let recovery = recoveryCaption(record, audio: audio)
        Platform.historyPresentation(
            record, variant: .processed, status: warning + recovery + status + profileContext(record)
        )
    }

    /// Selects a record chosen in the command palette, which has already shown
    /// the History page. A History search or filter that hides it stays as the
    /// user set it; the status says how to see the record instead.
    package func revealHistory(_ identifier: String) async {
        guard !closed else { return }
        guard let id = UUID(uuidString: identifier), history[id] != nil else {
            update("That recording is no longer in History.")
            return
        }
        guard canUseHistory else {
            update("Finish the current recording or operation, then choose the recording again.")
            return
        }
        guard isVisible(id) else {
            update("That recording is hidden by the History search or filters. Clear them to see it.")
            return
        }
        await selectHistory(identifier)
        refreshHistory(selectRecord: true)
    }

    /// A selection event for a record that a newer search has already hidden
    /// is stale; honouring it would display text for a row that is not shown.
    package func isVisible(_ id: UUID) -> Bool {
        guard let record = history[id] else { return false }
        if historyFilterDraft.recordingOnly == true, !historyCache.available.contains(id) { return false }
        let searchText = historySearchText[id] ?? DesktopHistorySearch.searchText(for: record)
        return DesktopHistorySearch.matches(query: historyQuery, searchText: searchText)
            && DesktopHistorySearch.matches(record, constraints: historyFilter)
    }

    package func filterHistory(_ filter: HistorySearchQuery) {
        guard !closed else { return }
        var criteria = filter
        criteria.searchText = nil
        guard criteria != historyFilter else { return }
        historyFilter = criteria
        historyPage.reset()
        refreshHistory()
    }

    package func applyHistoryFilters(_ payload: String) async {
        guard !closed else { return }
        do {
            let draft = try JSONDecoder().decode(DesktopHistoryFilter.self, from: Data(payload.utf8))
            let available = Set(historyFilterModels())
            guard draft.models.isSubset(of: available) else {
                throw DesktopHistoryFilter.ValidationError(
                    message: "A selected model is no longer in History. Reopen Filters and choose a current model."
                )
            }
            let query = try draft.query()
            historyCache.scan?.cancel()
            historyFilterDraft = draft
            historyFilter = query
            historyPage.reset()
            if draft.recordingOnly == true {
                scheduleRecordingScan()
                await historyCache.scan?.value
            } else {
                refreshHistory()
            }
        } catch {
            Platform.historyFilters(
                models: historyFilterModels(), selection: historyFilterDraft
            )
            update("Could not filter History: \(error.localizedDescription)")
        }
    }

    private func historyFilterModels() -> [String] {
        DesktopHistorySearch.availableModels(in: Array(history.values), including: historyFilterDraft.models)
    }

    package func searchHistory(_ query: String) {
        guard !closed, query != historyQuery else { return }
        historyQuery = query
        historyPage.reset()
        refreshHistory()
    }

    /// Reports the version shown for `record`. Only records retaining both
    /// transcripts can switch; original-only records report the original.
    func showTranscriptVariant(_ variant: DesktopTranscriptVariant, for record: DesktopRecordingStore.Record) {
        transcriptVariant = variant
        if record.hasTranscriptVariants {
            Platform.transcriptVariant(variant, for: record.id, switchable: true)
        } else {
            Platform.transcriptVariant(record.result == nil ? nil : .original, for: record.id, switchable: false)
        }
    }

    package func selectTranscriptVariant(_ variant: DesktopTranscriptVariant, identifier: String) {
        guard canUseHistory, let id = UUID(uuidString: identifier), id == selectedHistoryID,
              let record = history[id], record.hasTranscriptVariants else { return }
        transcriptVariant = variant
        transcript = record.text(for: variant) ?? ""
        let status = variant == .original
            ? "Showing the original transcript. Copy and Export use the version shown here."
            : "Showing the processed transcript. Copy and Export use the version shown here."
        Platform.historyPresentation(record, variant: variant, status: status)
    }

    /// Transcribes a saved recording again with the model it was recorded
    /// with, never the current picker or a profile, keeping its identity,
    /// audio and metadata. A model that cannot run now, such as an on-device
    /// model whose download or speech runtime is missing, is refused before
    /// anything is written. `onDeviceReadiness` replaces that on-device check
    /// in the self-test only.
    package func retryHistory(_ identifier: String, onDeviceReadiness: (@Sendable (String) -> String?)? = nil) async {
        guard canUseHistory, let id = UUID(uuidString: identifier),
              let record = history[id], !refuseSyncedAudio(record) else { return }
        if let refusal = retryRefusal(for: record.modelIdentifier, onDeviceReadiness: onDeviceReadiness) {
            update(refusal)
            return
        }
        busy = true
        activeOperations += 1
        defer { busy = false; finishOperation() }
        do {
            _ = try await store.audioURL(for: record)
        } catch {
            guard !closed else { return }
            update("Could not retry recording: \(error.localizedDescription) History and transcripts were kept.")
            return
        }
        guard !closed else { return }
        selectedHistoryID = id
        // A retry has no recording hotkey, so it never outputs automatically.
        await transcribe(record, duration: record.recordingDuration ?? 0, output: nil)
    }

    /// Why the model a recording was made with cannot transcribe it again
    /// here, or nil when it can.
    package func retryRefusal(
        for model: String, onDeviceReadiness: (@Sendable (String) -> String?)? = nil
    ) -> String? {
        switch DesktopHistoryRetry.route(for: model) {
        case .remote: return nil
        case .onDevice:
            if let onDeviceReadiness { return onDeviceReadiness(model) }
            return Platform.localReadiness(model, host: self)
        case .liveOnly:
            return "This used a live model. Choose Transcribe a copy with… to use a batch model."
        case .unavailable:
            return "This recording’s model is not available in this version. Choose Transcribe a copy with… instead."
        }
    }

    /// Text and version were captured on the UI thread before the save dialog.
    /// A retry replacing the same record cannot change this action's content.
    package func exportHistory(text: String, variant: DesktopTranscriptVariant, path: String) async {
        guard !closed else { return }
        activeOperations += 1
        defer { finishOperation() }
        do {
            try await store.exportTranscriptSnapshot(text, to: URL(fileURLWithPath: path))
            update(variant == .original
                ? "Original transcript exported." : "Transcript exported.")
        } catch { update("Could not export transcript: \(error.localizedDescription)") }
    }

    package func openHistoryAudio(_ identifier: String) async {
        guard !closed, let id = UUID(uuidString: identifier), let record = history[id],
              !refuseSyncedAudio(record) else { return }
        activeOperations += 1
        defer { finishOperation() }
        do {
            let audio = try await store.audioURL(for: record)
            guard !closed else { return }
            try Platform.openFile(audio)
        } catch { update("Could not open recording: \(error.localizedDescription)") }
    }

}
