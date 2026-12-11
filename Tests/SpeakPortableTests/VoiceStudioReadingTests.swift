import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SpeakTestSupport
import XCTest
@testable import SpeakCore

final class VoiceStudioReadingTests: XCTestCase {
    func testStudioUsageIsOneRecordPerChunkAndKeepsEarlierChunksWhenALaterOneFails() async throws {
        let session = StubURLProtocol.makeSession()
        defer {
            session.invalidateAndCancel()
            StubURLProtocol.reset()
        }
        let wavPayload = try VoiceStudioTestAudio.makePCM16MonoWAV(sampleRate: 24_000, frames: 480)
        let text = String(repeating: "a", count: VoiceStudioAPI.maxInputCharacters) + " tail"
        let chunks = TTSTextChunker.chunks(text, maximumCharacters: VoiceStudioAPI.maxInputCharacters)
        XCTAssertEqual(chunks.count, 2)
        let calls = LockedCounter()
        StubURLProtocol.handler = { request in
            let url = try XCTUnwrap(request.url)
            guard url.path == "/v1/audio/speech" else { return .fail(URLError(.badURL)) }
            let first = calls.increment() == 1
            let http = try XCTUnwrap(HTTPURLResponse(
                url: url, statusCode: first ? 200 : 503, httpVersion: nil,
                headerFields: ["Content-Type": first ? "audio/wav" : "application/json"]
            ))
            return .respond(http, first ? wavPayload : Data(#"{"detail":"busy"}"#.utf8))
        }
        let config = VoiceStudioConfiguration(enabled: true, kind: .voiceStudio)
        let voice = VoiceStudioVoice(studioKind: .voiceStudio, remoteVoiceID: "narrator", name: "Narrator")
        let capture = VoiceSynthesisUsage.Capture(operation: .read, source: .typedText, historyRecordID: nil)
        do {
            _ = try await VoiceSynthesisUsage.$capture.withValue(capture) {
                try await VoiceStudioAPI.synthesizeReading(
                    text: text, voice: voice, configuration: config, apiKey: nil, session: session)
            }
            XCTFail("The second chunk must fail the reading")
        } catch let error as VoiceStudioError {
            guard case .httpError(_, 503, _) = error else {
                return XCTFail("Expected HTTP 503, got \(error)")
            }
        }
        XCTAssertEqual(capture.records.map(\.outcome), [.completed, .failed])
        XCTAssertEqual(capture.records.map(\.inputCharacters), chunks.map { $0.unicodeScalars.count })
        XCTAssertGreaterThan(capture.records[0].audioDuration ?? 0, 0)
        XCTAssertNil(capture.records[1].audioDuration)
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}
