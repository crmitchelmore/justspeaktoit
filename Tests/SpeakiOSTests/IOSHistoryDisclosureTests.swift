#if os(iOS)
import Foundation
import SpeakCore
import XCTest
@testable import SpeakiOSLib

final class IOSHistoryDisclosureTests: XCTestCase {
    // The phone's configuration transfer and desktop automation do not export History.
    // These are the only two projections for this native shape.
    private let rules: [String: (sync: String?, diagnostics: [String])] = [
        "id": ("id", []),
        "createdAt": ("createdAt", []),
        "updatedAt": ("updatedAt", []),
        "transcription": ("rawTranscription", []),
        "postProcessedTranscription": ("postProcessedText", []),
        "model": ("model", ["recordedModels"]),
        "duration": ("duration", []),
        "wordCount": ("wordCount", []),
        "originPlatform": ("originPlatform", []),
        "errorMessage": (nil, ["failures"]),
        "requestContext": (nil, ["context"]),
        "requestFailure": (nil, ["failures"]),
        "modelUsages": (nil, ["recordedModels", "timeline"]),
        "phaseTimestamps": (nil, ["timeline"]),
        "trigger": (nil, []),
        "localRecordingID": (nil, []),
        "sourceHistoryRecord": (nil, [])
    ]

    func testLocalFieldsAndRecordingReferenceStayOutOfSyncAndReports() throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let record = HistoryRecord(
            createdAt: date, updatedAt: date.addingTimeInterval(10),
            modelUsages: [.init(modelIdentifier: "private/cleanup", phase: .postProcessing)],
            rawTranscription: "raw words", postProcessedTranscription: "Edited.", recordingDuration: 4,
            phaseTimestamps: .init(transcriptionStarted: date, transcriptionEnded: date.addingTimeInterval(2)),
            trigger: .init(gesture: .hold, hotKeyDescription: "private gesture", outputMethod: .clipboard),
            model: "openai/gpt-transcribe", wordCount: 2, originPlatform: "ios", errorMessage: "private error",
            requestContext: .init(mode: .batch), requestFailure: .init(stage: .request, code: .timeout)
        )
        let item = iOSHistoryItem(historyRecord: record).linkingRecording(UUID())
        XCTAssertEqual(Set(Mirror(reflecting: item).children.compactMap(\.label)), Set(self.rules.keys))
        let local = try XCTUnwrap(DataMigrationCoding.value(item).value as? [String: Any])
        XCTAssertEqual(Set(local.keys), Set(self.rules.keys).subtracting(["sourceHistoryRecord"]))
        let sync = try XCTUnwrap(DataMigrationCoding.value(item.toSyncable()).value as? [String: Any])
        XCTAssertEqual(Set(sync.keys), Set(self.rules.values.compactMap(\.sync)))
        for (field, rule) in self.rules {
            guard let key = rule.sync else { continue }
            XCTAssertEqual(try AnyCodable(XCTUnwrap(sync[key])), try AnyCodable(XCTUnwrap(local[field])), key)
        }

        let snapshot = IOSIssueReporter.snapshot(for: item)
        let report = try JSONDecoder().decode([String: AnyCodable].self, from: snapshot.full.jsonData)
        let envelope = ["schemaVersion", "contextState", "environment", "omittedSections", "truncated"]
        XCTAssertEqual(Set(report.keys).subtracting(envelope), Set(self.rules.values.flatMap(\.diagnostics)))
        let expected = IssueDiagnosticReport(
            context: .init(mode: .batch), recordedModels: [.project("openai/gpt-transcribe"), .project("other/custom")],
            failures: [.init(stage: .request, code: .timeout), .init()],
            events: [.init(stage: .request, outcome: .succeeded, elapsedMilliseconds: 2_000)]
        )
        XCTAssertEqual(snapshot.full.jsonData, expected.jsonData)
        XCTAssertEqual(snapshot.withoutDetails.jsonData,
                       IssueDiagnosticReport(omittedSections: Set(IssueDiagnosticReport.Section.allCases)).jsonData)
    }
}
#endif
