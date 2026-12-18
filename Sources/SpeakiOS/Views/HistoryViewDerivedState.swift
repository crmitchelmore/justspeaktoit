#if os(iOS)
import Foundation
import SpeakCore
import SwiftUI

extension iOSHistoryItem {
    func recordingState(available: Set<UUID>, checking: Bool) -> HistoryRecordingState {
        guard let recordingID = localRecordingID else {
            return originPlatform.hasPrefix("ios") ? .unlinked : .synced
        }
        if available.contains(recordingID) { return .available }
        return checking ? .checking : .unavailable
    }
}

extension HistoryViewDerivedState {
    @MainActor
    static func playableRecordings(_ identifiers: Set<UUID>) async -> Set<UUID> {
        guard !identifiers.isEmpty else { return [] }
        let directory = AudioRecordingPersistence.recordingsDirectory
        let worker = Task.detached(priority: .utility) {
            let files = OfflineTranscriptUpgrader.Dependencies.listRecordingURLs(in: directory) ?? [:]
            var found: Set<UUID> = []
            for id in identifiers {
                if Task.isCancelled { break }
                if let url = files[id], HistoryRecordingState.probe(url) == .available { found.insert(id) }
            }
            return found
        }
        return await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
    }
}

/// History's view-only search and filter inputs. They narrow what is shown and never change stored entries.
struct HistoryViewFilterKey: Equatable {
    let searchText: String
    let errorsOnly: Bool
    let selectedModel: String?
    let dateRangeEnabled: Bool
    let startDate: Date
    let endDate: Date
    var recordingOnly = false

    /// Whether a model, error or date filter (not the search text) is narrowing the list.
    var hasActiveFilters: Bool {
        errorsOnly || recordingOnly || selectedModel != nil || dateRangeEnabled
    }

    var filterSummary: String {
        var parts: [String] = []
        if let selectedModel { parts.append(ModelCatalog.friendlyName(for: selectedModel)) }
        if errorsOnly { parts.append("Errors only") }
        if recordingOnly { parts.append(HistoryRecordingState.available.rawValue) }
        if dateRangeEnabled {
            let from = startDate.formatted(date: .abbreviated, time: .omitted)
            let through = max(startDate, endDate).formatted(date: .abbreviated, time: .omitted)
            parts.append(from == through ? from : "\(from) through \(through)")
        }
        return parts.isEmpty ? "No filters" : parts.joined(separator: ", ")
    }

    /// The shared query, with dates expanded to whole local days by the shared day policy.
    func query(calendar: Calendar = .current) -> HistorySearchQuery {
        HistorySearchQuery(
            searchText: searchText,
            modelIdentifiers: selectedModel.map { [$0] } ?? [],
            includeErrorsOnly: errorsOnly,
            dateRange: dateRangeEnabled
                ? HistorySearchQuery.normalizedDayRange(from: startDate, through: endDate, calendar: calendar)
                : nil
        )
    }
}

/// Derived rows belong to the view lifecycle and rebuild only from emitted rows or filter changes.
struct HistoryViewDerivedState {
    let filteredItems: [iOSHistoryItem]
    let statistics: HistoryPresentationStatistics
    let sessionCount: String
    let availableModels: [String]

    static func duration(_ interval: TimeInterval) -> String {
        guard interval >= 0, let seconds = Int(exactly: interval.rounded(.towardZero)) else { return "—" }
        return seconds >= 60 ? "\(seconds / 60)m \(seconds % 60)s" : "\(seconds)s"
    }

    init(items: [iOSHistoryItem], query: HistorySearchQuery, availableOnly: Set<UUID>? = nil) {
        let active = query.isActive || availableOnly != nil
        let newItems = active ? items.filter { item in
            if let availableOnly {
                guard let recordingID = item.localRecordingID, availableOnly.contains(recordingID) else { return false }
            }
            return query.matches(item.presentationItem)
        } : items
        filteredItems = newItems
        sessionCount = active ? "\(newItems.count) of \(items.count)" : "\(items.count)"
        statistics = HistoryPresentationStatistics(items: newItems.map(\.presentationItem))
        availableModels = Set(items.map(\.model)).map { (id: $0, name: ModelCatalog.friendlyName(for: $0)) }
            .sorted { $0.name < $1.name }.map(\.id)
    }
}

/// The last row of a paged History list: shows progress and loads the next
/// page when it scrolls into view. Callers give it an identity that follows the
/// window, so it fires again if it is still on screen after a page loads.
struct HistoryLoadMoreFooter: View {
    let shown: Int
    let total: Int
    let loadMore: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
            Text("Showing \(shown) of \(total)")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("historyLoadMoreFooter")
        .onAppear(perform: loadMore)
    }
}
#endif
