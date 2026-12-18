import Foundation
import SpeakCore
import SpeakTestSupport
import XCTest
@testable import SpeakApp

enum AppleHistoryDisclosure {
    // Local field: sync keys, archive policy, diagnostic sections, automation keys.
    // The two native shapes overlap but cannot round-trip one another's private fields.
    static let record: [String: HistoryDisclosure] = [
        "schemaVersion": .init([], .never, [], []),
        "id": .init(["id"], .both, [], ["id"]),
        "createdAt": .init(["createdAt"], .both, [], ["createdAt"]),
        "updatedAt": .init(["updatedAt"], .both, [], []),
        "modelsUsed": .init(["model"], .both, ["recordedModels"], ["model"]),
        "modelUsages": .init(["model"], .both, ["recordedModels", "timeline"], ["model"]),
        "rawTranscription": .init(["rawTranscription", "wordCount"], .historyOnly, [], ["text", "wordCount", "status"]),
        "postProcessedTranscription": .init(
            ["postProcessedText", "wordCount"], .historyOnly, [], ["text", "wordCount", "status"]
        ),
        "recordingDuration": .init(["duration"], .both, [], ["durationSeconds"]),
        "cost": .init([], .both, [], []),
        "audioFileURL": .init([], .never, [], []),
        "networkExchanges": .init([], .emptyArray, [], []),
        "events": .init([], .clearForAudio, [], []),
        "phaseTimestamps": .init([], .both, ["timeline"], []),
        "trigger": .init([], .both, [], []),
        "personalCorrections": .init([], .historyOnly, [], []),
        "errors": .init([], .clearForAudio, ["failures", "timeline"], ["status"]),
        "source": .init([], .both, [], []),
        "postProcessingPrompt": .init([], .historyOnly, [], []),
        "diagnosticContext": .init(
            [], .never, ["context", "observedHandoff", "postProcessingHandoff", "failures", "timeline"], []
        ),
        "requestContext": .init([], .never, ["context"], []),
        "requestFailure": .init([], .never, ["failures"], []),
        "latency": .init([], .both, [], []),
        "desktopHistory": .init([], .redacted, [], []),
        "model": .init(["model"], .never, ["recordedModels"], []),
        "wordCount": .init(["wordCount"], .never, [], []),
        "originPlatform": .init(["originPlatform"], .never, [], []),
        "errorMessage": .init([], .never, ["failures"], []),
        "captureSource": .init([], .both, [], ["source"])
    ]

    static let mac: [String: HistoryDisclosure] = {
        let nonMac = ["schemaVersion", "requestContext", "requestFailure", "model",
                      "wordCount", "originPlatform", "errorMessage"]
        var rules = record.filter { !nonMac.contains($0.key) }
        rules["localDelivery"] = .init([], .never, [], [])
        rules["openingAudioDrops"] = .init([], .never, [], [])
        return rules
    }()

    static let desktopHistoryOnly: [String: AnyCodable.JSONValue] = [
        "processedText": .string("private desktop text"),
        "correctedText": .string("private correction"),
        "livePolishResult": .object(["input": .string("private draft"), "text": .string("private polish")]),
        "lexiconSummary": .object(["contextTags": .array([.string("private context")])]),
        "lexiconDirectives": .array([.string("private directive")]),
        "lexiconContextTags": .array([.string("private tag")])
    ]

    static func item() throws -> HistoryItem {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("SpeakCoreTests/Fixtures/HistoryRecord/mac-rich.json")
        var fields = try DataMigrationCoding.decoder.decode([String: AnyCodable].self, from: Data(contentsOf: url))
        var desktop = desktopHistoryOnly
        desktop["audioFilename"] = .string("private.wav")
        desktop["migrationMetadata"] = .string("private metadata")
        desktop["result"] = .object(["text": .string("private result"), "rawPayload": .string("private payload"),
                                     "debugInfo": .string("private debug")])
        fields["desktopHistory"] = AnyCodable(.object(desktop))
        var item = try DataMigrationCoding.decode(HistoryItem.self, DataMigrationCoding.value(fields))
        item.captureSource = .both
        item.localDelivery = .observed
        item.openingAudioDrops = 13
        return item
    }
}

final class HistoryDisclosureTests: XCTestCase {
    func testStoredAndEncodedFieldsRequireReviewEvenWhenNil() throws {
        let item = try AppleHistoryDisclosure.item()
        let record = item.historyRecord
        let rules = AppleHistoryDisclosure.record
        XCTAssertEqual(Set(Mirror(reflecting: record).children.compactMap(\.label)), Set(rules.keys))
        let mac = AppleHistoryDisclosure.mac
        XCTAssertEqual(Set(Mirror(reflecting: item).children.compactMap(\.label)), Set(mac.keys))
        XCTAssertEqual(Set(try self.fields(item).keys), Set(mac.keys))

        // Supply the iOS-only fields too, so the encoder cannot silently gain an alias.
        var populated = try self.fields(record)
        populated["model"] = .string("private/model")
        populated["wordCount"] = .int(71)
        populated["errorMessage"] = .string("private message")
        populated["requestContext"] = try DataMigrationCoding.value(RequestDiagnosticContext(mode: .live)).storage
        populated["requestFailure"] = try DataMigrationCoding.value(RequestDiagnosticContext.Failure()).storage
        let full = try DataMigrationCoding.decode(HistoryRecord.self, AnyCodable(.object(populated)))
        XCTAssertEqual(Set(try self.fields(full).keys), Set(rules.keys))
    }

    func testSyncProjectsOnlyThePrimaryModelAndNineWireValues() throws {
        let item = try AppleHistoryDisclosure.item()
        let sync = try self.fields(item.toSyncable())
        let keys = Set(AppleHistoryDisclosure.mac.values.flatMap(\.sync)).union(["originPlatform"])
        XCTAssertEqual(Set(sync.keys), keys)
        XCTAssertEqual(sync, [
            "id": .string(item.id.uuidString), "createdAt": .string("2023-11-14T22:13:20Z"),
            "updatedAt": .string("2023-11-14T22:13:35Z"), "model": .string("deepgram/nova-3"),
            "rawTranscription": .string("synthetic raw words"),
            "postProcessedText": .string("Synthetic polished words."),
            "duration": .double(4.25), "wordCount": .int(3), "originPlatform": .string("macos")
        ])
    }

    func testHistoryAndRecordingTransfersApplySeparateRulesToEveryValue() throws {
        let item = try AppleHistoryDisclosure.item()
        let local = try self.fields(item)
        for audioOnly in [false, true] {
            var expected: [String: AnyCodable.JSONValue] = [:]
            for (field, rule) in AppleHistoryDisclosure.mac {
                switch rule.transfer {
                case .never: break
                case .both: expected[field] = local[field]
                case .emptyArray: expected[field] = .array([])
                case .clearForAudio: expected[field] = audioOnly ? .array([]) : local[field]
                case .historyOnly: expected[field] = audioOnly ? nil : local[field]
                case .redacted:
                    var desktop = audioOnly ? [:] : AppleHistoryDisclosure.desktopHistoryOnly
                    desktop["audioFilename"] = .string("")
                    if !audioOnly {
                        desktop["result"] = .object(["text": .string("private result")])
                    }
                    expected[field] = .object(desktop)
                }
            }
            XCTAssertEqual(try item.migrationValue(audioOnly: audioOnly).storage, .object(expected))
        }
    }

    func testIssueDraftProjectsOnlyFailurePhaseAndRelativeTimings() throws {
        let item = try AppleHistoryDisclosure.item()
        let allowed = Set(AppleHistoryDisclosure.mac.values.flatMap(\.diagnostics))
        let report = HistoryIssueReporter.report(for: item)
        let fields = try JSONDecoder().decode([String: AnyCodable].self, from: report.jsonData)
        let envelope = ["schemaVersion", "contextState", "environment", "omittedSections", "truncated"]
        XCTAssertTrue(Set(fields.keys).subtracting(envelope).isSubset(of: allowed))
        let expected = IssueDiagnosticReport(failures: [.init(stage: .output)], events: [
            .init(stage: .finalization, outcome: .succeeded, elapsedMilliseconds: 5_000),
            .init(stage: .postProcessing, outcome: .succeeded, elapsedMilliseconds: 1_000),
            .init(stage: .output, outcome: .failed, elapsedMilliseconds: 1_000)
        ])
        XCTAssertEqual(report.jsonData, expected.jsonData)
        XCTAssertEqual(HistoryIssueReporter.report(for: item, includeDiagnostics: false).jsonData,
                       IssueDiagnosticReport(omittedSections: Set(IssueDiagnosticReport.Section.allCases)).jsonData)
    }

    private func fields(_ value: some Encodable) throws -> [String: AnyCodable.JSONValue] {
        try DataMigrationCoding.decoder.decode(
            [String: AnyCodable].self, from: DataMigrationCoding.encoder.encode(value)
        ).mapValues(\.storage)
    }
}
