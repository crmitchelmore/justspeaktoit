import Foundation
import SpeakCore
import XCTest

@testable import SpeakApp

@MainActor
final class HistoryListModelTests: XCTestCase {
  func testRecordingOnly_rechecksMissingAudioAndKeepsSearch() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).wav")
    defer { try? FileManager.default.removeItem(at: url) }
    try XCTUnwrap(PCMWaveWriter.wavData(pcm: Data(repeating: 0, count: 320), sampleRate: 16_000)).write(to: url)
    var local = self.makeItem(text: "Local")
    local.audioFileURL = url
    let list = HistoryListModel()
    list.show([local, self.makeItem(text: "Other")])
    list.recordingOnly = true
    await list.waitForRecordingScan()
    XCTAssertEqual(list.filteredItems.map(\.id), [local.id])
    list.searchText = "Other"
    XCTAssertTrue(list.filteredItems.isEmpty)
    list.clearFilters()
    try FileManager.default.removeItem(at: url)
    list.recordingOnly = true
    await list.waitForRecordingScan()
    XCTAssertTrue(list.filteredItems.isEmpty)
    XCTAssertEqual(list.recordingState(local), .unavailable)
  }

  func testShow_listsEveryModelOnceAndKeepsFilters() {
    let list = HistoryListModel()
    list.searchText = " ALPHA "

    list.show([
      self.makeItem(text: "alpha one", model: "deepgram/nova-3"),
      self.makeItem(text: "beta", model: "deepgram/nova-3"),
      self.makeItem(text: "alpha two", model: "apple/local/SFSpeechRecognizer")
    ])

    XCTAssertEqual(list.filteredItems.map(\.rawTranscription), ["alpha one", "alpha two"])
    XCTAssertEqual(Set(list.availableModels), ["deepgram/nova-3", "apple/local/SFSpeechRecognizer"])
    XCTAssertEqual(list.availableModels.count, 2)
    list.searchText = "  \n"
    XCTAssertFalse(list.isFilterActive)
    XCTAssertEqual(list.filteredItems.count, 3)
  }

  func testInitialRange_countsCalendarDaysOverSpringClockChange() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/London"))
    let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 4, day: 1, minute: 15)))
    let list = HistoryListModel(now: now, calendar: calendar)
    XCTAssertEqual(list.startDate, calendar.date(from: DateComponents(year: 2026, month: 3, day: 25)))
  }

  func testFilterChange_startsAgainFromTheFirstPage() {
    let list = HistoryListModel()
    list.show((0..<(HistoryPageWindow.defaultPageSize + 5)).map { self.makeItem(text: "item \($0)") })
    list.loadMore()
    XCTAssertEqual(list.displayedItems.count, HistoryPageWindow.defaultPageSize + 5)

    list.searchText = "item"

    XCTAssertEqual(list.displayedItems.count, HistoryPageWindow.defaultPageSize)
    XCTAssertTrue(list.hasMore)
  }

  func testClearFilters_restoresTheUnfilteredList() {
    let list = HistoryListModel()
    list.show([self.makeItem(text: "kept"), self.makeItem(text: "other")])
    list.searchText = "kept"
    list.dateRangeEnabled = true
    XCTAssertTrue(list.isFilterActive)

    list.clearFilters()

    XCTAssertFalse(list.isFilterActive)
    XCTAssertEqual(list.filteredItems.count, 2)
  }

  private func makeItem(text: String, model: String = "deepgram/nova-3") -> HistoryItem {
    HistoryItem(
      id: UUID(),
      createdAt: Date(),
      modelsUsed: [model],
      rawTranscription: text,
      postProcessedTranscription: nil,
      recordingDuration: 1,
      cost: nil,
      audioFileURL: nil,
      networkExchanges: [],
      events: [],
      phaseTimestamps: PhaseTimestamps(
        recordingStarted: nil,
        recordingEnded: nil,
        transcriptionStarted: nil,
        transcriptionEnded: nil,
        postProcessingStarted: nil,
        postProcessingEnded: nil,
        outputDelivered: nil
      ),
      trigger: HistoryTrigger(
        gesture: .singleTap,
        hotKeyDescription: "Synthetic",
        outputMethod: .clipboard,
        destinationApplication: nil
      ),
      personalCorrections: nil,
      errors: []
    )
  }
}
