import Foundation
import SpeakCore

/// Owns the History page's filter inputs and the filtered, paged list they
/// produce. Filtering is cached here so a body pass doesn't re-filter the full
/// history several times per render; it is recomputed only when the source
/// items or a filter input change.
@MainActor
final class HistoryListModel: ObservableObject {
  @Published var searchText: String = "" {
    didSet { if oldValue != self.searchText { self.filtersChanged() } }
  }
  @Published var showErrorsOnly: Bool = false {
    didSet { if oldValue != self.showErrorsOnly { self.filtersChanged() } }
  }
  @Published var recordingOnly = false {
    didSet {
      guard oldValue != self.recordingOnly else { return }
      if self.recordingOnly { self.checkRecordings() }
      self.filtersChanged()
    }
  }
  @Published private(set) var recordings: [URL: HistoryRecordingState] = [:]
  private var scan: Task<Void, Never>?
  @Published var dateRangeEnabled: Bool = false {
    didSet { if oldValue != self.dateRangeEnabled { self.filtersChanged() } }
  }
  @Published var startDate: Date {
    didSet { if oldValue != self.startDate { self.filtersChanged() } }
  }
  @Published var endDate: Date {
    didSet { if oldValue != self.endDate { self.filtersChanged() } }
  }
  @Published var selectedModelFilter: String? {
    didSet { if oldValue != self.selectedModelFilter { self.filtersChanged() } }
  }

  @Published private(set) var items: [HistoryItem] = []
  @Published private(set) var filteredItems: [HistoryItem] = []
  /// Every model used across `items`, cached so the picker doesn't recompute
  /// it on every render.
  @Published private(set) var availableModels: [String] = []
  /// Rows are built a page at a time; filtering still covers all history.
  @Published private(set) var pageWindow = HistoryPageWindow()
  private var clearingFilters = false

  init(now: Date = Date(), calendar: Calendar = .current) {
    let weekAgo = calendar.date(byAdding: .day, value: -7, to: now) ?? now
    self.startDate = calendar.startOfDay(for: weekAgo)
    self.endDate = now
  }

  var displayedItems: ArraySlice<HistoryItem> {
    self.filteredItems.prefix(self.pageWindow.visibleCount(of: self.filteredItems.count))
  }

  var hasMore: Bool { self.pageWindow.hasMore(total: self.filteredItems.count) }

  /// True when any search text, toggle, or picker is narrowing the list, so an
  /// empty result means "nothing matched" rather than "nothing recorded yet".
  var isFilterActive: Bool {
    self.query.isActive || self.recordingOnly
  }

  /// Replaces the source items, keeping the current filters and page.
  func show(_ items: [HistoryItem]) {
    self.items = items
    self.checkRecordings()
    self.recomputeFilteredItems()
    let unique = Set(items.flatMap(\.modelsUsed))
    self.availableModels = unique.map { (id: $0, name: ModelCatalog.friendlyName(for: $0)) }
      .sorted { $0.name < $1.name }.map(\.id)
  }

  func loadMore() {
    self.pageWindow.loadMore(total: self.filteredItems.count)
  }

  func clearFilters() {
    self.clearingFilters = true
    self.searchText = ""
    self.showErrorsOnly = false
    self.recordingOnly = false
    self.dateRangeEnabled = false
    self.selectedModelFilter = nil
    self.clearingFilters = false
    self.filtersChanged()
  }

  /// A new search or filter starts again from the first page of its matches.
  private func filtersChanged() {
    guard !self.clearingFilters else { return }
    self.pageWindow.reset()
    self.recomputeFilteredItems()
  }

  private var query: HistorySearchQuery {
    HistorySearchQuery(
      searchText: self.searchText,
      modelIdentifiers: self.selectedModelFilter.map { [$0] } ?? [],
      includeErrorsOnly: self.showErrorsOnly,
      dateRange: self.dateRangeEnabled
        ? HistorySearchQuery.normalizedDayRange(from: self.startDate, through: self.endDate) : nil
    )
  }

  private func recomputeFilteredItems() {
    let filter = self.query
    self.filteredItems = self.isFilterActive ? self.items.filter { item in
      (!self.recordingOnly || self.recordingState(item) == .available) && filter.matches(item.presentationItem)
    } : self.items
  }

  func recordingState(_ item: HistoryItem) -> HistoryRecordingState {
    guard let url = item.audioFileURL else {
      return item.trigger.hotKeyDescription.hasPrefix("Synced from ") ? .synced : .unlinked
    }
    return self.recordings[url] ?? .checking
  }

  private func checkRecordings() {
    self.scan?.cancel()
    let urls = Set(self.items.compactMap(\.audioFileURL))
    guard !urls.isEmpty else {
      self.recordings = [:]
      return
    }
    self.scan = Task { [weak self] in
      let worker = Task.detached(priority: .utility) {
        var states: [URL: HistoryRecordingState] = [:]
        for url in urls {
          if Task.isCancelled { break }
          states[url] = .probe(url)
        }
        return states
      }
      let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
      guard !Task.isCancelled, let self else { return }
      self.recordings = result
      if self.recordingOnly { self.recomputeFilteredItems() }
    }
  }

  func waitForRecordingScan() async {
    await self.scan?.value
  }
}
