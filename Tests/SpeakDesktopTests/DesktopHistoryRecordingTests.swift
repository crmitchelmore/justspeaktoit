import Foundation
import SpeakCore
import SpeakDesktop
import XCTest

final class DesktopHistoryRecordingTests: XCTestCase {
    func testCopyAndDelete_PreserveOriginalTextAndKeepIndependentAudio() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try DesktopRecordingStore(directory: directory)
        let id = UUID()
        var record = DesktopRecordingStore.Record(id: id, audioFilename: "\(id).wav", modelIdentifier: "live")
        record.processedText = "Original"
        record.languageIdentifier = "fr"
        let audio = directory.appendingPathComponent(record.audioFilename)
        let bytes = try XCTUnwrap(PCMWaveWriter.wavData(pcm: Data(repeating: 0, count: 320), sampleRate: 16_000))
        try bytes.write(to: audio)
        try await store.save(record)
        let copy = try await store.copyRecording(record, model: "batch")
        XCTAssertNotEqual(record.id, copy.id)
        XCTAssertNil(copy.displayText)
        XCTAssertEqual(copy.modelIdentifier, "batch")
        XCTAssertEqual(copy.languageIdentifier, "fr")
        let detached = try await store.deleteRecording(keeping: record)
        XCTAssertTrue(detached.audioFilename.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: audio.path))
        let saved = try await store.record(id: id)
        XCTAssertEqual(saved.displayText, "Original")
        XCTAssertEqual(saved.modelIdentifier, "live")
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent(copy.audioFilename)), bytes)
        let unlinked = await store.recordingState(saved)
        XCTAssertEqual(unlinked, .unlinked)
        let stale = await store.recordingState(record)
        XCTAssertEqual(stale, .unavailable)
    }

    func testUnverifiedSharedAudio_IsNeverDeleted() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try DesktopRecordingStore(directory: directory)
        let id = UUID()
        var record = DesktopRecordingStore.Record(id: id, audioFilename: "\(id).wav", modelIdentifier: "batch")
        record.processedText = "Saved"
        let audio = directory.appendingPathComponent(record.audioFilename)
        try Data([1, 2]).write(to: audio)
        try await store.save(record)
        try await store.save(.init(id: UUID(), audioFilename: record.audioFilename, modelIdentifier: "other"))
        do {
            _ = try await store.deleteRecording(keeping: record)
            XCTFail("Shared recording was deleted")
        } catch DesktopHistoryDeletionError.audioOwnershipUnclear {}
        XCTAssertEqual(try Data(contentsOf: audio), Data([1, 2]))
        let saved = try await store.record(id: id)
        XCTAssertEqual(saved.audioFilename, record.audioFilename)
    }
}
