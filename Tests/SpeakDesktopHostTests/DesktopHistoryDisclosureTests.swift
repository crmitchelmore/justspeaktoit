import Foundation
import SpeakCore
import SpeakDesktopSync
import SpeakTestSupport
import XCTest
@testable import SpeakDesktop
@testable import SpeakDesktopHost

private enum DesktopDisclosure {
    // Sync keys, nested archive value, diagnostic sections, automation keys.
    static let rules: [String: HistoryDisclosure] = [
        "id": .init(["id"], .both, [], ["id"]),
        "createdAt": .init(["createdAt"], .both, [], ["createdAt"]),
        "audioFilename": .init([], .redacted, [], []),
        "localAudio": .init([], .never, [], []),
        "captureSource": .init([], .both, [], ["source"]),
        "importedFile": .init([], .both, [], []),
        "modelIdentifier": .init(["model"], .both, ["recordedModels"], ["model"]),
        "result": .init(
            ["rawTranscription", "model", "duration", "wordCount"], .redacted, [],
            ["durationSeconds", "text", "wordCount", "status"]
        ),
        "failure": .init([], .historyOnly, ["failures"], ["status"]),
        "processedText": .init(["postProcessedText", "wordCount"], .historyOnly, [], ["text", "wordCount", "status"]),
        "correctedText": .init([], .historyOnly, [], ["text", "wordCount", "status"]),
        "lexiconSummary": .init([], .historyOnly, [], []),
        "lexiconDirectives": .init([], .historyOnly, [], []),
        "lexiconContextTags": .init([], .historyOnly, [], []),
        "postProcessingModelIdentifier": .init([], .both, ["recordedModels"], []),
        "postProcessingFailure": .init([], .historyOnly, ["failures"], ["status"]),
        "livePolishResult": .init([], .historyOnly, [], []),
        "languageIdentifier": .init([], .both, [], []),
        "profileName": .init([], .both, [], []),
        "profileNotes": .init([], .both, [], []),
        "originPlatform": .init(["originPlatform"], .both, [], []),
        "migrationMetadata": .init([], .never, [], []),
        "recordedDuration": .init([], .both, [], ["durationSeconds"]),
        "importedCost": .init([], .both, [], []),
        "importedModelIdentifiers": .init([], .both, [], []),
        "localDelivery": .init([], .never, [], []),
        "openingAudioDrops": .init([], .never, [], [])
    ]

    static func populated() throws -> DesktopRecordingStore.Record {
        var record = DesktopRecordingStore.Record(
            id: UUID(), audioFilename: "private.wav", modelIdentifier: "private/model",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        record.localAudio = .init(locationID: UUID(), relativePath: "private.wav")
        record.captureSource = .system
        record.importedFile = true
        record.result = TranscriptionResult(
            text: "private raw words", segments: [], confidence: 0.75, duration: 2,
            modelIdentifier: "private/result", cost: nil, rawPayload: "private payload",
            debugInfo: .init(endpoint: try XCTUnwrap(URL(string: "https://example.invalid")),
                             requestHeaders: [:], requestBodyPreview: "private request", responseCode: 200,
                             responseHeaders: [:], responseBodyPreview: "private response")
        )
        record.failure = "private failure"
        record.processedText = "Selected text"
        record.correctedText = "private correction"
        record.lexiconSummary = .init(applied: [], suggestions: [], destinationApplication: "private app")
        record.lexiconDirectives = ["private directive"]
        record.lexiconContextTags = ["private tag"]
        record.postProcessingModelIdentifier = "private/polish"
        record.postProcessingFailure = "private cleanup failure"
        record.livePolishResult = try JSONDecoder().decode(LivePolishSession.Result.self, from: Data(
            #"{"input":"private input","text":"private polished","modelIdentifier":"private/polish"}"#.utf8
        ))
        record.languageIdentifier = "en"
        record.profileName = "private profile"
        record.profileNotes = ["private note"]
        record.originPlatform = "linux"
        record.recordedDuration = 21
        record.importedCost = .init(total: 4, currency: "USD")
        record.importedModelIdentifiers = ["private/import"]
        record.localDelivery = .copied
        record.openingAudioDrops = 42
        record.migrationMetadata = try DesktopMigrationHistory.value(record)
        return record
    }
}

extension DesktopHostAutomationTests {
    func testDesktopLocalFieldsAndNestedTransfersRequireDisclosureReview() throws {
        let record = try DesktopDisclosure.populated()
        let rules = DesktopDisclosure.rules
        XCTAssertEqual(Set(Mirror(reflecting: record).children.compactMap(\.label)), Set(rules.keys))
        let local = try JSONDecoder().decode([String: AnyCodable].self, from: JSONEncoder().encode(record))
        XCTAssertEqual(Set(local.keys), Set(rules.keys))
        for audioOnly in [false, true] {
            let archive = try DesktopMigrationHistory.value(record, audioOnly: audioOnly)
            let item = try DataMigrationCoding.decode(ApplicationHistoryItem.self, archive)
            XCTAssertEqual(item.rawTranscription, audioOnly ? nil : "private raw words")
            XCTAssertEqual(item.postProcessedTranscription, audioOnly ? nil : "Selected text")
            guard case .object(let nested) = item.desktopHistory?.storage else {
                return XCTFail("Expected embedded desktop metadata")
            }
            var expected = local.mapValues(\.storage)
            for (field, rule) in rules {
                if rule.transfer == .never || (audioOnly && rule.transfer == .historyOnly) {
                    expected.removeValue(forKey: field)
                }
            }
            expected["audioFilename"] = .string("")
            if case .object(var result) = expected["result"] {
                result.removeValue(forKey: "rawPayload")
                result.removeValue(forKey: "debugInfo")
                expected["result"] = audioOnly ? nil : .object(result)
            }
            XCTAssertEqual(nested, expected)
        }
    }

    func testDesktopSyncAndDiagnosticsDoNotCopyTheEmbeddedRecord() throws {
        let record = try DesktopDisclosure.populated()
        let sync = DesktopHistorySyncProjection.entry(for: record, updatedAt: record.createdAt)
        let fields = try XCTUnwrap(DataMigrationCoding.value(sync).value as? [String: Any])
        XCTAssertEqual(Set(fields.keys), Set(DesktopDisclosure.rules.values.flatMap(\.sync)).union(["updatedAt"]))
        XCTAssertEqual(sync.rawTranscription, "private raw words")
        XCTAssertEqual(sync.postProcessedText, "Selected text")
        XCTAssertEqual(sync.duration, 2)
        XCTAssertEqual(sync.model, "private/result")
        XCTAssertEqual(sync.wordCount, 2)
        XCTAssertEqual(sync.originPlatform, "linux")

        let session = DesktopHostIssueReportSession(record: record, actions: .init(
            present: { _ in false }, dismiss: { _ in }, chooseDestination: { _ in .cancelled },
            copy: { _ in }, open: { _ in false }
        ))
        let keys = try JSONDecoder().decode([String: AnyCodable].self, from: session.full.jsonData).keys
        let envelope = ["schemaVersion", "contextState", "environment", "omittedSections", "truncated", "timeline"]
        XCTAssertEqual(Set(keys).subtracting(envelope), Set(DesktopDisclosure.rules.values.flatMap(\.diagnostics)))
        let expected = IssueDiagnosticReport(
            recordedModels: [.project("custom/one"), .project("custom/two")],
            failures: [.init(stage: .request), .init(stage: .postProcessing)]
        )
        XCTAssertEqual(session.full.jsonData, expected.jsonData)
    }

    func testDesktopHistoryAndMetadataHaveDistinctAutomationProjections() async throws {
        let record = try DesktopDisclosure.populated()
        await controller.indexHistory(record)
        let history = await controller.automationHistory(limit: 1)
        let metadata = await controller.automationHistoryMetadata(limit: 1)
        let entry = try XCTUnwrap(history.first)
        let summary = try XCTUnwrap(metadata.entries.first)
        let fields = try XCTUnwrap(DataMigrationCoding.value(entry).value as? [String: Any])
        let details = try XCTUnwrap(DataMigrationCoding.value(summary).value as? [String: Any])
        let allowed = Set(DesktopDisclosure.rules.values.flatMap(\.automation))
        XCTAssertEqual(Set(fields.keys), allowed.subtracting(["status"]))
        XCTAssertEqual(Set(details.keys), allowed.subtracting(["source", "text", "wordCount"]))
        XCTAssertEqual(summary.status, "failed")
        XCTAssertEqual(summary.model, "private/model")
        XCTAssertEqual(entry, AutomationHistoryEntry(
            id: record.id.uuidString, text: "Selected text", createdAt: record.createdAt,
            model: "private/model", durationSeconds: 2, wordCount: 2, source: "system"
        ))
    }
}
