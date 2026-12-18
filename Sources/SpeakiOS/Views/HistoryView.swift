#if os(iOS)
import SwiftUI
import SpeakCore
import SpeakSync

// MARK: - History View

// swiftlint:disable:next type_body_length
public struct HistoryView: View {
    @Environment(\.appVisualDensity) private var density
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @StateObject private var historyManager = iOSHistoryManager.shared
    @ObservedObject private var syncEngine = HistorySyncEngine.shared
    @ObservedObject private var sendToMac = SendToMacService.shared
    @State private var showingClearConfirmation = false
    @State private var showSkeletonLoading = false
    @State private var showingFilters = false
    @State private var issueReport: IOSIssueReportController?
    @State private var searchText = ""
    @State private var errorsOnly = false
    @State private var recordingOnly = false
    @State private var recordings: Set<UUID> = []
    @State private var checkingAudio = false
    @State private var scanRevision = 0
    @State private var selectedModel: String?
    @State private var dateRangeEnabled = false
    @State private var startDate = Calendar.current.date(byAdding: .month, value: -1, to: Date()) ?? Date()
    @State private var endDate = Date()

    /// Names from recent History, offered when naming a speaker (`SpeakerNameMemory`).
    private var recentSpeakerNames: [String] {
        SpeakerNameMemory.recentNames(from: historyManager.items.lazy.map(\.transcriptSpeakers))
    }
    @State private var filteredItems: [iOSHistoryItem] = []
    /// Rows are built a page at a time; filtering still covers all history.
    @State private var pageWindow = HistoryPageWindow()
    @State private var statistics = HistoryPresentationStatistics(items: [])
    @State private var sessionCount = ""
    @State private var availableModels: [String] = []
    @State private var derivedStateReady = false

    public init() {}

    public var body: some View {
        Group {
            if showSkeletonLoading {
                skeletonLoadingView
            } else if historyManager.isLoading {
                ProgressView("Loading history...")
            } else if historyManager.items.isEmpty {
                emptyState
            } else if !derivedStateReady || (recordingOnly && checkingAudio) {
                ProgressView("Preparing history...")
            } else if filteredItems.isEmpty {
                noMatchesState
            } else {
                historyList
            }
        }
        .safeAreaInset(edge: .top) {
            if let error = historyManager.persistenceError {
                VStack(alignment: .leading, spacing: 8) {
                    Text(error).font(.callout)
                    Button("Retry saving history") { Task { await historyManager.retryPersistenceAndWait() } }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.regularMaterial)
            }
        }
        .navigationTitle("History")
        .navigationBarTitleDisplayMode(usesInlineDensityLayout ? .inline : .automatic)
        .environment(\.defaultMinListRowHeight, density.minimumListRowHeight)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                syncStatusIcon
            }
            if !historyManager.items.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        UsageInsightsView()
                    } label: {
                        Image(systemName: "chart.bar.xaxis")
                    }
                    .accessibilityLabel("Usage insights")
                    .accessibilityIdentifier("historyUsageInsightsButton")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingFilters = true
                    } label: {
                        Image(
                            systemName: hasActiveFilters
                                ? "line.3.horizontal.decrease.circle.fill"
                                : "line.3.horizontal.decrease.circle"
                        )
                    }
                    .tint(Color(uiColor: .label))
                    .accessibilityLabel("Filter history")
                    .accessibilityValue(filterKey.filterSummary)
                    .accessibilityIdentifier("historyFilterButton")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(role: .destructive) {
                        showingClearConfirmation = true
                    } label: {
                        Image(systemName: "trash")
                    }
                    .disabled(!historyManager.isStorageReady)
                    .accessibilityLabel("Clear all history")
                    .accessibilityIdentifier("historyClearAllToolbarButton")
                }
            }
        }
        .searchable(text: $searchText, prompt: "Transcripts or models")
        .sheet(isPresented: $showingFilters) {
            NavigationStack {
                HistoryFilterSheet(
                    errorsOnly: $errorsOnly,
                    recordingOnly: $recordingOnly,
                    selectedModel: $selectedModel,
                    dateRangeEnabled: $dateRangeEnabled,
                    startDate: $startDate,
                    endDate: $endDate,
                    availableModels: availableModels
                )
            }
            .presentationDetents([.medium, .large])
        }
        .refreshable {
            await historyManager.triggerSync()
            scanRevision &+= 1
        }
        .sendToMacStatusBanner(sendToMac)
        .sheet(item: $issueReport) { IOSIssueReportPreview(controller: $0) }
        .task { await historyManager.loadIfNeededAndWait() }
        .task(id: scanRevision) { await scanAudio() }
        .onReceive(historyManager.$items) { items in
            // Published emits before the manager's stored value changes.
            refreshDerivedState(items: items)
            scanRevision &+= 1
        }
        .onChange(of: recordingOnly) { _, enabled in if enabled { scanRevision &+= 1 } }
        .onChange(of: filterKey) { _, _ in
            pageWindow.reset()
            refreshDerivedState(items: historyManager.items)
        }
        .confirmationDialog(
            "Clear History",
            isPresented: $showingClearConfirmation,
            titleVisibility: .visible
        ) {
            Button("Clear All", role: .destructive) {
                Task { await historyManager.clearAllAndWait() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This will permanently delete all \(historyManager.items.count) transcriptions.")
        }
        .onAppear {
            if historyManager.items.isEmpty && !historyManager.isLoading {
                showSkeletonLoading = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    withAnimation(.easeOut(duration: 0.3)) {
                        showSkeletonLoading = false
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var syncStatusIcon: some View {
        if syncEngine.state.isSyncing {
            ProgressView()
                .controlSize(.small)
        } else if syncEngine.isSyncEnabled && syncEngine.state.isCloudAvailable {
            Image(systemName: "icloud.fill")
                .foregroundStyle(.green)
                .font(.caption)
        } else {
            Image(systemName: "icloud.slash")
                .foregroundStyle(.secondary)
                .font(.caption)
        }
    }

    private var skeletonLoadingView: some View {
        List {
            Section {
                HistoryStatsSkeleton()
                    .listRowInsets(EdgeInsets())
            }
            Section {
                ForEach(0..<5, id: \.self) { _ in
                    HistoryItemSkeleton()
                }
            }
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No History", systemImage: "clock.arrow.circlepath")
        } description: {
            Text("Your transcriptions will appear here")
        }
    }

    @ViewBuilder
    private var noMatchesState: some View {
        if hasActiveFilters {
            ContentUnavailableView {
                Label("No Matches", systemImage: "line.3.horizontal.decrease.circle")
            } description: {
                Text("No transcriptions match your search and filters.")
            } actions: {
                Button("Clear Search and Filters", action: clearSearchAndFilters)
                    .accessibilityIdentifier("historyClearFiltersButton")
            }
        } else {
            ContentUnavailableView.search(text: searchText)
        }
    }

    private var historyList: some View {
        List {
            if syncEngine.isSyncEnabled && syncEngine.state.isCloudAvailable {
                Section {
                    SyncStatusBanner(
                        syncEngine: syncEngine,
                        syncedCount: historyManager.syncedCount,
                        unsyncedCount: historyManager.unsyncedCount,
                        totalCount: historyManager.items.count
                    )
                }
            }
            Section {
                statsHeader
            }
            Section {
                ForEach(displayedItems) { item in
                    HistoryItemRow(
                        item: item,
                        isSynced: historyManager.isSynced(item),
                        recording: item.recordingState(available: recordings, checking: checkingAudio),
                        isReprocessing: historyManager.isReprocessing(item),
                        onCopyRaw: { TranscriptClipboard.shared.copy(item.transcription) },
                        onCopyPolished: {
                            TranscriptClipboard.shared.copy(
                                item.postProcessedTranscription ?? item.transcription
                            )
                        },
                        onReprocess: { Task { await historyManager.reprocess(item) } },
                        onDelete: { Task { await historyManager.removeAndWait(item) } },
                        onReport: {
                            issueReport = IOSIssueReportController(snapshot: IOSIssueReporter.snapshot(for: item))
                        },
                        onSendToMac: sendToMac.sendAction(
                            text: item.bestText, model: item.model, duration: item.duration
                        ),
                        onRenameSpeaker: { label, name in
                            Task { await historyManager.renameSpeakerAndWait(id: item.id, label: label, to: name) }
                        },
                        recentSpeakerNames: recentSpeakerNames
                    )
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            Task { await historyManager.removeAndWait(item) }
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                    .swipeActions(edge: .leading, allowsFullSwipe: true) {
                        Button {
                            TranscriptClipboard.shared.copy(item.bestText)
                        } label: {
                            Label("Copy", systemImage: "doc.on.doc")
                        }
                        .tint(.blue)
                    }
                }
                if pageWindow.hasMore(total: filteredItems.count) {
                    HistoryLoadMoreFooter(shown: displayedItems.count, total: filteredItems.count) {
                        pageWindow.loadMore(total: filteredItems.count)
                    }
                    .id("history-load-more-\(pageWindow.limit)")
                }
            }
        }
        .listSectionSpacing(density.listSectionSpacing)
    }

    private var displayedItems: ArraySlice<iOSHistoryItem> {
        filteredItems.prefix(pageWindow.visibleCount(of: filteredItems.count))
    }

    private var statsHeader: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: density.isCompact ? 8 : 24) {
                statBadge(value: sessionCount, label: "Sessions")
                statBadge(value: HistoryViewDerivedState.duration(statistics.averageSessionLength), label: "Average")
                statBadge(
                    value: HistoryViewDerivedState.duration(statistics.cumulativeRecordingDuration), label: "Total Time"
                )
                statBadge(value: "\(statistics.totalWords)", label: "Words")
                statBadge(value: "\(statistics.sessionsWithErrors)", label: "Errors")
            }
            .padding(.horizontal, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, density.isCompact ? 0 : 8)
    }

    @ViewBuilder
    private func statBadge(value: String, label: String) -> some View {
        if usesInlineDensityLayout {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(value)
                    .font(.caption.bold())
                    .foregroundStyle(.primary)
                Text(label)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        } else {
            VStack(spacing: 4) {
                Text(value)
                    .font(.title2.bold())
                    .foregroundStyle(.primary)
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var usesInlineDensityLayout: Bool {
        density.prefersInlineLayout(dynamicTypeSize: dynamicTypeSize)
    }

    private var filterKey: HistoryViewFilterKey {
        HistoryViewFilterKey(
            searchText: searchText,
            errorsOnly: errorsOnly,
            selectedModel: selectedModel,
            dateRangeEnabled: dateRangeEnabled,
            startDate: startDate,
            endDate: endDate,
            recordingOnly: recordingOnly
        )
    }

    private func refreshDerivedState(items: [iOSHistoryItem]) {
        let state = HistoryViewDerivedState(
            items: items, query: filterKey.query(), availableOnly: recordingOnly ? recordings : nil
        )
        filteredItems = state.filteredItems
        statistics = state.statistics
        sessionCount = state.sessionCount
        availableModels = state.availableModels
        derivedStateReady = true
    }

    private func scanAudio() async {
        checkingAudio = true
        let identifiers = Set(historyManager.items.compactMap(\.localRecordingID))
        let result = await HistoryViewDerivedState.playableRecordings(identifiers)
        guard !Task.isCancelled else { return }
        recordings = result
        checkingAudio = false
        refreshDerivedState(items: historyManager.items)
    }

    private var hasActiveFilters: Bool {
        filterKey.hasActiveFilters
    }

    private func clearSearchAndFilters() {
        searchText = ""
        errorsOnly = false
        recordingOnly = false
        selectedModel = nil
        dateRangeEnabled = false
    }

}

#Preview {
    NavigationStack {
        HistoryView()
    }
}
#endif
