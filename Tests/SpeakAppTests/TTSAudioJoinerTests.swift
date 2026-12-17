import AVFoundation
import XCTest

@testable import SpeakApp

final class TTSAudioJoinerTests: XCTestCase {
    func testJoinWAV_preservesSampleOrderAcrossShortFinalReads() throws {
        let first = try makePart(frames: 32_779, sample: 0.25)
        let second = try makePart(frames: 13, sample: -0.5)
        let joined = try TTSAudioJoiner.join([first, second], format: .wav)
        defer { TTSAudioJoiner.discard([joined]) }
        let file = try AVAudioFile(forReading: joined)
        XCTAssertEqual(file.length, 32_792)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4_096))
        var samples: [Float] = []
        while file.framePosition < file.length {
            try file.read(into: buffer)
            guard buffer.frameLength > 0 else { return XCTFail("Unexpected end of joined WAV") }
            let channel = try XCTUnwrap(buffer.floatChannelData)[0]
            samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        }
        XCTAssertEqual(samples.count, 32_792)
        XCTAssertTrue(samples.prefix(32_779).allSatisfy { $0 == 0.25 })
        XCTAssertTrue(samples.suffix(13).allSatisfy { $0 == -0.5 })
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
    }

    func testJoinMP3_preservesPartialBlockAndDiscardsPartsOnMiddleFailure() throws {
        let first = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let second = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let bytes = Data(repeating: 7, count: 131_075)
        let tail = Data([1, 2, 3])
        try bytes.write(to: first)
        try tail.write(to: second)
        let joined = try TTSAudioJoiner.join([first, second], format: .mp3)
        defer { TTSAudioJoiner.discard([joined]) }
        XCTAssertEqual(try Data(contentsOf: joined), bytes + tail)
        try bytes.write(to: first)
        try tail.write(to: second)
        let missing = first.appendingPathExtension("missing")
        XCTAssertThrowsError(try TTSAudioJoiner.join([first, missing, second], format: .mp3))
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.path))
    }

    private func makePart(frames: AVAudioFrameCount, sample: Float) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        try XCTUnwrap(buffer.floatChannelData)[0].initialize(repeating: sample, count: Int(frames))
        try file.write(from: buffer)
        return url
    }
}
