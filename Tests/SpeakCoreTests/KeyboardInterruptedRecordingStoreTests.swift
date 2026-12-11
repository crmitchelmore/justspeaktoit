import Foundation
import SpeakCore
import XCTest

final class KeyboardInterruptedRecordingStoreTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUpWithError() throws {
        tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KeyboardInterruptedRecordingTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDirectory {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
    }

    func testWAVWriter_WritesValidRIFFHeaderAndPayload() throws {
        let url = tempDirectory.appendingPathComponent("sample.wav")
        let writer = try KeyboardPCM16WAVWriter(url: url, sampleRate: 16_000)
        writer.append(samples: [0, 1000, -1000, 32_767])
        let count = writer.finalize()

        XCTAssertEqual(count, 4)
        let bytes = try Data(contentsOf: url)
        XCTAssertEqual(bytes.count, 44 + 8)
        XCTAssertEqual(String(data: bytes.subdata(in: 0..<4), encoding: .ascii), "RIFF")
        XCTAssertEqual(String(data: bytes.subdata(in: 8..<12), encoding: .ascii), "WAVE")
        XCTAssertEqual(String(data: bytes.subdata(in: 36..<40), encoding: .ascii), "data")
        let dataSize = bytes.subdata(in: 40..<44).withUnsafeBytes { $0.load(as: UInt32.self).littleEndian }
        XCTAssertEqual(dataSize, 8)
    }

    func testSaveAndLoadPending_RoundTripsRecoverableRecording() throws {
        let store = KeyboardInterruptedRecordingStore(directoryURL: tempDirectory)
        let docID = UUID()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let session = try XCTUnwrap(
            store.beginRecording(sampleRate: 16_000, localeIdentifier: "en-US", documentIdentifier: docID)
        )
        // 0.5 seconds at 16 kHz = 8000 samples.
        session.writer.append(samples: [Int16](repeating: 256, count: 8_000))

        let saved = try XCTUnwrap(store.saveInterrupted(session, now: now))
        XCTAssertEqual(saved.durationSeconds, 0.5, accuracy: 0.001)
        XCTAssertEqual(saved.documentIdentifier, docID)

        let pending = try XCTUnwrap(store.loadPending(now: now.addingTimeInterval(5)))
        XCTAssertEqual(pending.metadata, saved)
        XCTAssertTrue(FileManager.default.fileExists(atPath: pending.audioURL.path))
        XCTAssertTrue(pending.metadata.shouldAutoInsert(into: docID, now: now.addingTimeInterval(10)))
        XCTAssertFalse(pending.metadata.shouldAutoInsert(into: UUID(), now: now.addingTimeInterval(10)))
        XCTAssertFalse(pending.metadata.shouldAutoInsert(into: docID, now: now.addingTimeInterval(45)))
    }

    func testSaveInterrupted_DiscardsMicroTapsBelowMinimumDuration() throws {
        let store = KeyboardInterruptedRecordingStore(directoryURL: tempDirectory)
        let session = try XCTUnwrap(
            store.beginRecording(sampleRate: 16_000, localeIdentifier: "en-US", documentIdentifier: UUID())
        )
        // 0.1 seconds at 16 kHz = 1600 samples (< 0.4 s minimum).
        session.writer.append(samples: [Int16](repeating: 100, count: 1_600))

        XCTAssertNil(store.saveInterrupted(session))
        XCTAssertNil(store.loadPending())
    }

    func testLoadPending_ClearsExpiredRecording() throws {
        let store = KeyboardInterruptedRecordingStore(directoryURL: tempDirectory)
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let session = try XCTUnwrap(
            store.beginRecording(sampleRate: 16_000, localeIdentifier: "en-US", documentIdentifier: UUID())
        )
        session.writer.append(samples: [Int16](repeating: 100, count: 8_000))
        _ = store.saveInterrupted(session, now: now)

        XCTAssertNil(store.loadPending(now: now.addingTimeInterval(31 * 60)))
    }
}
