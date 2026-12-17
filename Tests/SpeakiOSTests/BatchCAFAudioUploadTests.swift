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
                let payload = try Self.multipartAudio(in: request, body: fixture.body(), filename: wavName)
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

    func testStagedOpenAIUpload_preservesLanguageAndSpeakerFields() async throws {
        let fixture = try makeFixture()
        defer { fixture.remove() }
        let source = try makeRecording(in: fixture.directory)
        let session = StubURLProtocol.makeSession()
        defer { session.invalidateAndCancel() }
        let client = IOSBatchTranscriptionClient(
            apiKey: "synthetic-key", keywords: [], session: session,
            openAIStaging: MultipartUploadStaging(directory: fixture.bodies)
        )
        for (model, field) in [("gpt-transcribe", "languages[]"), ("gpt-4o-transcribe-diarize", "language")] {
            StubURLProtocol.handler = { request in
                let body = try fixture.body()
                XCTAssertNotNil(body.range(of: Data("name=\"model\"\r\n\r\n\(model)\r\n".utf8)))
                XCTAssertNotNil(body.range(of: Data("name=\"\(field)\"\r\n\r\nen\r\n".utf8)))
                let diarize = model == "gpt-4o-transcribe-diarize"
                XCTAssertEqual(body.range(of: Data("name=\"chunking_strategy\"\r\n\r\nauto".utf8)) != nil, diarize)
                XCTAssertEqual(body.range(of: Data("diarized_json".utf8)) != nil, diarize)
                return .status(200, Data(#"{"text":"sample"}"#.utf8), url: try XCTUnwrap(request.url))
            }
            _ = try await client.transcribeFile(
                at: source, model: "openai/\(model)", language: "en-GB", uploadDirectory: fixture.uploads
            )
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.bodies.path).isEmpty)
        }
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
        let client = IOSBatchTranscriptionClient(
            apiKey: "synthetic-key", keywords: [], session: session,
            openAIStaging: MultipartUploadStaging(directory: fixture.bodies)
        )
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

    private nonisolated static func multipartAudio(
        in request: URLRequest, body: Data, filename: String
    ) throws -> Data {
        let contentType = try XCTUnwrap(request.value(forHTTPHeaderField: "Content-Type"))
        let prefix = "multipart/form-data; boundary="
        XCTAssertTrue(contentType.hasPrefix(prefix))
        let boundary = contentType.dropFirst(prefix.count)
        let fileHeader = "Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n"
            + "Content-Type: audio/wav\r\n\r\n"
        let start = try XCTUnwrap(body.range(of: Data(fileHeader.utf8))).upperBound
        let end = try XCTUnwrap(body.range(of: Data("\r\n--\(boundary)--\r\n".utf8))).lowerBound
        return body.subdata(in: start..<end)
    }

    private func assertClean(_ fixture: Fixture, source: URL, original: Data) throws {
        if FileManager.default.fileExists(atPath: fixture.bodies.path) {
            XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: fixture.bodies.path).isEmpty)
        }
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
        var bodies: URL { directory.appendingPathComponent("multipart") }

        func body() throws -> Data {
            let files = try FileManager.default.contentsOfDirectory(at: bodies, includingPropertiesForKeys: nil)
            XCTAssertEqual(files.count, 1)
            return try Data(contentsOf: XCTUnwrap(files.first))
        }

        func remove() {
            try? FileManager.default.removeItem(at: directory)
        }
    }
}
#endif
