#if os(iOS)
import AVFoundation
import Foundation
import SpeakCore
import SpeakTestSupport
import XCTest

@testable import SpeakiOSLib

@MainActor
final class BatchCAFAudioUploadTests: XCTestCase {
    override func setUp() async throws {
        try await super.setUp()
        CloudSharingConsentTestSupport.grantAll()
    }

    override func tearDown() async throws {
        StubURLProtocol.reset()
        CloudSharingConsentTestSupport.withdrawAll()
        try await super.tearDown()
    }

    func testFallbackCAFUploadsWAVMultipartAndPreservesOriginal() async throws {
        let fixture = try makeFixture()
        defer { fixture.remove() }
        let source = try makeRecording(in: fixture.directory)
        XCTAssertEqual(source.pathExtension, "caf")
        let original = try Data(contentsOf: source)
        let wavName = source.deletingPathExtension().lastPathComponent + ".wav"
        let session = StubURLProtocol.makeSession()
        defer { session.invalidateAndCancel() }

        for status in [200, 503] {
            StubURLProtocol.handler = { request in
                XCTAssertEqual(request.url?.host, "api.openai.com")
                let staging = try FileManager.default.contentsOfDirectory(
                    at: fixture.uploads, includingPropertiesForKeys: nil
                )
                XCTAssertEqual(staging.count, 1)
                let copy = try XCTUnwrap(staging.first).appendingPathComponent(wavName)
                let payload = try Self.multipartAudio(in: request, filename: wavName)
                XCTAssertEqual(payload, try Data(contentsOf: copy))
                XCTAssertEqual(payload.prefix(4), Data("RIFF".utf8))
                XCTAssertEqual(payload.dropFirst(8).prefix(4), Data("WAVE".utf8))
                XCTAssertEqual(try Data(contentsOf: source), original)

                let wav = try AVAudioFile(forReading: copy)
                XCTAssertEqual(wav.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int, 16)
                XCTAssertEqual(wav.processingFormat.sampleRate, 12_345)
                XCTAssertEqual(wav.length, 4_800)
                let decoded = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: wav.processingFormat, frameCapacity: 4_800))
                try wav.read(into: decoded)
                XCTAssertEqual(try XCTUnwrap(decoded.floatChannelData)[0][0], 0.25, accuracy: 0.0001)
                return .status(status, Data(#"{"text":"synthetic transcript"}"#.utf8), url: try XCTUnwrap(request.url))
            }
            do {
                let result = try await transcribe(source, fixture: fixture, session: session)
                XCTAssertEqual(status, 200)
                XCTAssertEqual(result.text, "synthetic transcript")
            } catch let IOSBatchTranscriptionError.httpError(service, actualStatus, _) {
                XCTAssertEqual(service, "OpenAI")
                XCTAssertEqual(status, 503)
                XCTAssertEqual(actualStatus, status)
            }
            try assertClean(fixture, source: source, original: original)
        }
        XCTAssertEqual(StubURLProtocol.recordedRequests.count, 2)
    }

    func testInvalidCAFDoesNotUploadAndRemovesStaging() async throws {
        let fixture = try makeFixture()
        defer { fixture.remove() }
        let source = fixture.directory.appendingPathComponent("corrupt.caf")
        let original = Data("unreadable fixture".utf8)
        try original.write(to: source)
        let session = StubURLProtocol.makeSession()
        defer { session.invalidateAndCancel() }
        StubURLProtocol.handler = { _ in
            XCTFail("Conversion failure must stop before HTTP")
            return .fail(URLError(.badURL))
        }
        do {
            _ = try await transcribe(source, fixture: fixture, session: session)
            XCTFail("Corrupt CAF must fail conversion")
        } catch let IOSBatchTranscriptionError.jobFailed(_, message) {
            XCTAssertEqual(message, "The recording could not be converted for upload.")
        }
        XCTAssertTrue(StubURLProtocol.recordedRequests.isEmpty)
        try assertClean(fixture, source: source, original: original)
    }

    func testCancelledUploadRemovesTemporaryCopyAndPreservesOriginal() async throws {
        let fixture = try makeFixture()
        defer { fixture.remove() }
        let source = try makeRecording(in: fixture.directory)
        let original = try Data(contentsOf: source)
        let session = StubURLProtocol.makeSession()
        defer { session.invalidateAndCancel() }
        let started = expectation(description: "The staged audio reached the offline transport")
        StubURLProtocol.handler = { _ in
            let copies = try FileManager.default.contentsOfDirectory(atPath: fixture.uploads.path)
            XCTAssertEqual(copies.count, 1)
            started.fulfill()
            return .hang
        }

        let upload = Task { try await transcribe(source, fixture: fixture, session: session) }
        await fulfillment(of: [started], timeout: 5)
        upload.cancel()
        do {
            _ = try await upload.value
            XCTFail("The upload should have been cancelled")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .cancelled)
        } catch is CancellationError {
            // URLSession and task cancellation may use either spelling.
        }
        try assertClean(fixture, source: source, original: original)
    }

    private func transcribe(_ source: URL, fixture: Fixture, session: URLSession) async throws -> TranscriptionResult {
        let client = IOSBatchTranscriptionClient(apiKey: "synthetic-key", keywords: [], session: session)
        return try await client.transcribeFile(
            at: source, model: "openai/whisper-1", language: nil, uploadDirectory: fixture.uploads
        )
    }

    private func makeRecording(in directory: URL) throws -> URL {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 12_345, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_800))
        buffer.frameLength = 4_800
        try XCTUnwrap(buffer.floatChannelData)[0].initialize(repeating: 0.25, count: 4_800)
        let (url, output) = try RecordingOutputFile.create(for: format, in: directory)
        try output.write(from: buffer)
        return url
    }

    private nonisolated static func multipartAudio(in request: URLRequest, filename: String) throws -> Data {
        let contentType = try XCTUnwrap(request.value(forHTTPHeaderField: "Content-Type"))
        let prefix = "multipart/form-data; boundary="
        XCTAssertTrue(contentType.hasPrefix(prefix))
        let boundary = contentType.dropFirst(prefix.count)
        let body = StubURLProtocol.body(of: request)
        let fileHeader = "Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n"
            + "Content-Type: audio/wav\r\n\r\n"
        let start = try XCTUnwrap(body.range(of: Data(fileHeader.utf8))).upperBound
        let end = try XCTUnwrap(body.range(of: Data("\r\n--\(boundary)--\r\n".utf8))).lowerBound
        return body.subdata(in: start..<end)
    }

    private func assertClean(_ fixture: Fixture, source: URL, original: Data) throws {
        XCTAssertEqual(try Data(contentsOf: source), original)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.uploads.path).isEmpty)
    }

    private func makeFixture() throws -> Fixture {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let uploads = directory.appendingPathComponent("uploads")
        try FileManager.default.createDirectory(at: uploads, withIntermediateDirectories: true)
        return Fixture(directory: directory, uploads: uploads)
    }

    private struct Fixture: Sendable {
        let directory: URL
        let uploads: URL

        func remove() {
            try? FileManager.default.removeItem(at: directory)
        }
    }
}
#endif
