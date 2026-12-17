import Foundation
import SpeakCore
import XCTest

/// The portable and Apple builds read the same cases as Android's SpeakerTranscriptTest.
final class SpeakerTranscriptParityTests: XCTestCase {
    private struct Fixture: Decodable {
        let format: [Formatting]
        let transcripts: [Transcript]
    }

    private struct Formatting: Decodable {
        let pieces: [Piece]
        let labelled: String?
    }

    private struct Piece: Decodable {
        let speaker: String?
        let text: String
    }

    private struct Transcript: Decodable {
        let raw: String
        let labels: [String]
        let renamed: String
        let cleaned: String
        let kept: String
    }

    func testSharedSpeakerTurns_matchFormattingNamingAndCleanup() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/speaker-turns/parity.json")
        let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
        for example in fixture.format {
            let pieces = example.pieces.map { SpeakerDiarization.Piece(speaker: $0.speaker, text: $0.text) }
            XCTAssertEqual(SpeakerDiarization.labelledTranscript(pieces), example.labelled)
        }
        for example in fixture.transcripts {
            XCTAssertEqual(SpeakerTranscript.speakers(in: example.raw), example.labels)
            XCTAssertEqual(SpeakerTranscript.renaming("Speaker 1", to: "Ana", in: example.raw), example.renamed)
            XCTAssertEqual(SpeakerTranscript.keepingTurns(of: example.raw, in: example.cleaned), example.kept)
        }
    }
}
