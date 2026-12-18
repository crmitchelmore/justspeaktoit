import Foundation
import SpeakCore
import XCTest

final class IssueReportParityTests: XCTestCase {
    private struct Fixture: Decodable {
        let appVersion: String
        let appBuild: String
        let cases: [Example]
    }

    private struct Example: Decodable {
        let name: String
        let input: Input
        let expected: AnyCodable
    }

    private enum Source: String, Decodable { case settings, legacy, history }

    private struct Input: Decodable {
        let source: Source
        let model: String?
        let models: Int
        let failures: Int
        let events: Int
        let omit: Set<IssueDiagnosticReport.Section>
    }

    func testFrozenReportsMatchSharedAllowlist() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/privacy/issue-reports.json")
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        let environment = RequestDiagnosticContext.Environment(
            platform: .macOS, architecture: .arm64, channel: .development,
            appVersion: .project(fixture.appVersion), appBuild: .project(fixture.appBuild)
        )
        XCTAssertFalse(fixture.cases.isEmpty)
        for example in fixture.cases {
            let input = example.input
            let model = RequestDiagnosticContext.ModelSelection.project(input.model)
            let report = IssueDiagnosticReport(
                context: input.source == .history ? .init(model: model, mode: .batch) : nil,
                recordedModels: Array(repeating: model, count: input.models),
                environment: environment,
                failures: Array(repeating: .init(
                    stage: .request, code: .unavailable, domain: .provider, httpStatus: 429
                ), count: input.failures),
                events: Array(repeating: .init(
                    stage: .request, outcome: .failed, elapsedMilliseconds: 30
                ), count: input.events),
                omittedSections: input.omit
            )
            let actual = try JSONDecoder().decode(AnyCodable.self, from: report.jsonData)
            XCTAssertEqual(actual, example.expected, example.name)
        }
    }
}
