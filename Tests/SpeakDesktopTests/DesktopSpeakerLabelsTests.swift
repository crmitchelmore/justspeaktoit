import Foundation
import SpeakCore
import SpeakDesktop
import XCTest

final class DesktopSpeakerLabelsTests: XCTestCase {
    func testSpeakerLabelsSwitch_defaultsOnAndCanBeTurnedOff() throws {
        XCTAssertTrue(try DesktopConfiguration().identifySpeakersInSystemAudio)
        let off = try DesktopConfiguration(values: [
            ApplicationPreferenceKey.identifySpeakersInSystemAudio.rawValue: AnyCodable(.bool(false))
        ])
        XCTAssertFalse(off.identifySpeakersInSystemAudio)
    }

    func testRecord_renamingSpeakerUpdatesEveryTranscriptAndImportsOfferNaming() throws {
        var record = DesktopRecordingStore.Record(
            id: UUID(), audioFilename: "a.wav", modelIdentifier: "deepgram/nova-3"
        )
        record.importedFile = true
        record.result = TranscriptionResult(
            text: "Speaker 1: hi\nSpeaker 2: hello", segments: [], confidence: nil, duration: 1,
            modelIdentifier: "deepgram/nova-3", cost: nil, rawPayload: nil, debugInfo: nil
        )
        record.processedText = "Speaker 1: Hi.\nSpeaker 2: Hello."
        XCTAssertEqual(record.transcriptSpeakers, ["Speaker 1", "Speaker 2"])
        let renamed = try XCTUnwrap(record.renamingSpeaker("Speaker 1", to: "Ana"))
        XCTAssertEqual(renamed.result?.text, "Ana: hi\nSpeaker 2: hello")
        XCTAssertEqual(renamed.processedText, "Ana: Hi.\nSpeaker 2: Hello.")
        let named = try XCTUnwrap(renamed.renamingSpeaker("Speaker 2", to: "Bo"))
        XCTAssertEqual(named.transcriptSpeakers, ["Ana", "Bo"])
        XCTAssertNil(named.renamingSpeaker("Speaker 9", to: "X"))
    }
}
