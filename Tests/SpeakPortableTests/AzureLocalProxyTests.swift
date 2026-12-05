import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import SpeakCore
import SpeakTestSupport
import XCTest

final class AzureLocalProxyTests: XCTestCase {
    private let token = String(repeating: "a", count: 43)

    override func tearDown() {
        StubURLProtocol.reset()
        super.tearDown()
    }

    func testBatchEndpoint_acceptsOnlyExplicitLiteralLoopback() throws {
        XCTAssertEqual(
            try AzureSpeechConfiguration.batchResourceURL(" http://127.0.0.1:8765/ ").port, 8765
        )
        for endpoint in ["http://localhost:8765", "http://127.0.0.2:8765", "http://[::1]:8765",
                         "http://127.0.0.1", "http://127.0.0.1:0", "http://127.0.0.1:65536",
                         "http://127.0.0.1:8765/path", "http://user@127.0.0.1:8765",
                         "http://127.0.0.1:8765?key=secret", "http://127.0.0.1:8765#fragment",
                         "http://example.com:8765"] {
            XCTAssertThrowsError(try AzureSpeechConfiguration.batchResourceURL(endpoint), endpoint)
        }
        XCTAssertThrowsError(try AzureSpeechConfiguration.resourceURL("http://127.0.0.1:8765"))
    }

    func testCredentialBoundary_keepsAzureKeysAndLocalTokensOnTheirOwnRoutes() throws {
        let credentials = AzureSpeechConfiguration.proxyCredentialPrefix + token
        let connection = try AzureSpeechConfiguration.batchConnection(
            credentials: credentials, endpoint: "http://127.0.0.1:8765"
        )
        XCTAssertEqual(connection.apiKey, token)
        XCTAssertEqual(connection.origin.host, "127.0.0.1")
        XCTAssertThrowsError(try AzureSpeechConfiguration.batchConnection(
            credentials: "azure-secret:eastus", endpoint: "http://127.0.0.1:8765"
        ))
        for endpoint in ["", "https://demo.cognitiveservices.azure.com"] {
            XCTAssertThrowsError(try AzureSpeechConfiguration.batchConnection(
                credentials: credentials, endpoint: endpoint
            ))
        }
        XCTAssertThrowsError(try AzureSpeechConfiguration(credentials: credentials))
        XCTAssertThrowsError(try AzureSpeechConfiguration.batchConnection(
            credentials: "local-proxy/invalid", endpoint: "http://127.0.0.1:8765"
        ))
        let direct = try AzureSpeechConfiguration.batchConnection(credentials: "key:uksouth", endpoint: "")
        XCTAssertEqual(direct.apiKey, "key")
        XCTAssertEqual(direct.origin.host, "uksouth.api.cognitive.microsoft.com")
    }

    func testRealBatchClient_usesProxyTokenAndPreservesMAIRequest() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        let audio = try XCTUnwrap(PCMWaveWriter.wavData(pcm: Data(repeating: 0, count: 48_000), sampleRate: 16_000))
        try audio.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        StubURLProtocol.respond { request in
            let body = StubURLProtocol.body(of: request)
            // Multipart contains binary WAV data as well as text fields.
            // swiftlint:disable:next optional_data_string_conversion
            XCTAssertTrue(String(decoding: body, as: UTF8.self).contains(#""MAI-Transcribe-2.5""#))
            return (
                try XCTUnwrap(HTTPURLResponse(
                    url: XCTUnwrap(request.url), statusCode: 200, httpVersion: nil, headerFields: nil
                )),
                Data(#"{"combinedPhrases":[{"text":"Hello proxy."}],"durationMilliseconds":1000}"#.utf8)
            )
        }
        let session = StubURLProtocol.makeSession()
        defer { session.invalidateAndCancel() }
        let result = try await AzureBatchTranscriptionClient(session: session).transcribeFile(
            at: url, credentials: "local-proxy/" + token, endpoint: "http://127.0.0.1:8765",
            model: AzureTranscriptionModels.mai25, language: "en-GB"
        )
        XCTAssertEqual(result.text, "Hello proxy.")
        XCTAssertEqual(result.modelIdentifier, AzureTranscriptionModels.mai25)
        let request = try XCTUnwrap(StubURLProtocol.lastRequest)
        XCTAssertEqual(request.url?.host, "127.0.0.1")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Ocp-Apim-Subscription-Key"), token)
        XCTAssertFalse(request.url!.absoluteString.contains(token))
    }

    func testConfiguredProxy_transcribesSyntheticFixtureWithRealClient() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let tokenFile = env["JSTI_AZURE_PROXY_TOKEN_FILE"],
              let fixture = env["JSTI_AZURE_TEST_WAV"],
              let endpoint = env["JSTI_AZURE_TEST_ENDPOINT"] else {
            throw XCTSkip("Requires an explicitly configured local proxy and synthetic WAV.")
        }
        let localToken = try String(contentsOfFile: tokenFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        for model in [AzureTranscriptionModels.fast, AzureTranscriptionModels.mai2] {
            let result = try await AzureBatchTranscriptionClient().transcribeFile(
                at: URL(fileURLWithPath: fixture), credentials: "local-proxy/" + localToken,
                endpoint: endpoint, model: model, language: "en-GB"
            )
            XCTAssertTrue(result.text.lowercased().contains("quick brown fox"), model)
            XCTAssertTrue(result.text.lowercased().contains("lazy dog"), model)
            XCTAssertGreaterThan(result.duration, 0)
        }
    }

    func testProxyUploadLimit_includesMultipartOverheadBeforeConstructingBody() throws {
        let origin = try AzureSpeechConfiguration.batchResourceURL("http://127.0.0.1:8765")
        XCTAssertThrowsError(try AzureBatchTranscriptionClient.request(
            origin: origin, key: token, audio: Data(repeating: 0, count: 32 * 1024 * 1024),
            model: AzureTranscriptionModels.fast, language: nil, keywords: []
        ))
        let request = try AzureBatchTranscriptionClient.request(
            origin: origin, key: token, audio: Data(repeating: 0, count: 32 * 1024 * 1024 - 1024),
            model: AzureTranscriptionModels.fast, language: nil, keywords: []
        )
        XCTAssertLessThanOrEqual(try XCTUnwrap(request.httpBody).count, 32 * 1024 * 1024)
    }

    func testConfiguredProxy_streamsSyntheticAudioAndFinalisesWithRealClient() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["JSTI_AZURE_PROXY_STREAMING"] == "1",
              let tokenFile = env["JSTI_AZURE_PROXY_TOKEN_FILE"],
              let fixture = env["JSTI_AZURE_TEST_WAV"],
              let endpoint = env["JSTI_AZURE_TEST_ENDPOINT"] else {
            throw XCTSkip("Requires an explicitly configured streaming proxy and synthetic WAV.")
        }
        let localToken = try String(contentsOfFile: tokenFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let audio = try Data(contentsOf: URL(fileURLWithPath: fixture)).dropFirst(44)
        let pcm = Data(audio) + Data(repeating: 0, count: 64_000)
        for model in ["mai-transcribe", "azure-speech"] {
            let events = AzureProxyStreamingEvents()
            let client = AzureVoiceLiveClient(
                credentials: "local-proxy/" + localToken, endpoint: endpoint,
                model: model, language: "en-GB", sampleRate: 16_000
            )
            defer { client.stop() }
            client.start(onTranscript: { text, _ in events.transcript(text) },
                         onError: { events.fail($0.localizedDescription) })
            let deadline = Date().addingTimeInterval(12)
            while !client.isSessionReady && events.errors.isEmpty && Date() < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertTrue(client.isSessionReady, events.errors.joined(separator: "; "))
            guard client.isSessionReady else { return }
            for offset in stride(from: 0, to: pcm.count, by: 3_200) {
                client.sendAudio(pcm.subdata(in: offset..<min(offset + 3_200, pcm.count)))
                try await Task.sleep(for: .milliseconds(100))
            }
            if model == "azure-speech" {
                XCTAssertFalse(events.transcripts.isEmpty, "Azure Speech must deliver live text before finish")
            }
            let final = await client.finishAndWait()
            XCTAssertTrue(final?.lowercased().contains("quick brown fox") == true, model)
            XCTAssertTrue(final?.lowercased().contains("lazy dog") == true, model)
            XCTAssertTrue(events.errors.isEmpty, events.errors.joined(separator: "; "))
        }
    }

    func testConfiguredProxy_dedicatedMAIEmitsTextDuringContinuousSpeech() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["JSTI_AZURE_PROXY_MAI_STREAMING"] == "1",
              let tokenFile = env["JSTI_AZURE_PROXY_TOKEN_FILE"],
              let fixture = env["JSTI_AZURE_TEST_WAV"],
              let endpoint = env["JSTI_AZURE_TEST_ENDPOINT"] else {
            throw XCTSkip("Requires a MAI streaming resource and canonical 24 kHz synthetic WAV.")
        }
        let localToken = try String(contentsOfFile: tokenFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let wav = try Data(contentsOf: URL(fileURLWithPath: fixture))
        guard wav.count > 44 else { XCTFail("The synthetic WAV must contain a PCM payload"); return }
        XCTAssertEqual(wav.subdata(in: 36..<40), Data("data".utf8), "Requires a canonical 44-byte WAV header")
        XCTAssertEqual(wav.subdata(in: 24..<28), Data([0xC0, 0x5D, 0, 0]), "Requires 24 kHz PCM")
        XCTAssertEqual(wav.subdata(in: 22..<24), Data([1, 0]), "Requires mono PCM")
        XCTAssertEqual(wav.subdata(in: 34..<36), Data([16, 0]), "Requires PCM16")
        let pcm = Data(wav.dropFirst(44))
        let duration = Double(pcm.count) / 48_000
        XCTAssertGreaterThan(duration, 6, "Use continuous speech long enough to distinguish incremental output")
        let events = AzureProxyStreamingEvents()
        let client = AzureVoiceLiveClient(
            credentials: "local-proxy/" + localToken, endpoint: endpoint,
            model: "mai-transcribe-2-streaming", language: "en-GB", sampleRate: 24_000
        )
        defer { client.stop() }
        client.start(onTranscript: { text, _ in events.transcript(text) },
                     onError: { events.fail($0.localizedDescription) })
        let deadline = Date().addingTimeInterval(12)
        while !client.isSessionReady && events.errors.isEmpty && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(client.isSessionReady, events.errors.joined(separator: "; "))
        guard client.isSessionReady else { return }
        events.startAudio()
        for offset in stride(from: 0, to: pcm.count, by: 4_800) {
            let end = min(offset + 4_800, pcm.count)
            client.sendAudio(pcm.subdata(in: offset..<end))
            if end < pcm.count { try await Task.sleep(for: .milliseconds(100)) }
        }
        events.endAudio()
        let firstUpdate = try XCTUnwrap(events.firstLiveOffset, "Text must arrive before all speech is sent")
        XCTAssertLessThan(firstUpdate, duration - 0.5, "Text must not depend on silence, Stop or commit")
        XCTAssertGreaterThan(events.transcripts.count, 1, "The display must update incrementally")
        let final = await client.finishAndWait()
        XCTAssertTrue(final?.lowercased().contains("quick brown fox") == true)
        XCTAssertTrue(final?.lowercased().contains("lazy dog") == true)
        XCTAssertTrue(events.errors.isEmpty, events.errors.joined(separator: "; "))
        print("MAI streaming acceptance: first text \(firstUpdate)s into \(duration)s continuous speech; "
              + "\(events.transcripts.count) display updates")
    }
}

private final class AzureProxyStreamingEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var texts: [String] = []
    private var failures: [String] = []
    private var audioStartedAt: TimeInterval?
    private var sendingAudio = false
    private var firstUpdateOffset: TimeInterval?
    var transcripts: [String] { self.lock.withLock { self.texts } }
    var errors: [String] { self.lock.withLock { self.failures } }
    var firstLiveOffset: TimeInterval? { self.lock.withLock { self.firstUpdateOffset } }
    func startAudio() {
        self.lock.withLock {
            self.audioStartedAt = ProcessInfo.processInfo.systemUptime
            self.sendingAudio = true
        }
    }
    func endAudio() { self.lock.withLock { self.sendingAudio = false } }
    func transcript(_ text: String) {
        self.lock.withLock {
            self.texts.append(text)
            if self.sendingAudio, !text.isEmpty, self.firstUpdateOffset == nil, let start = self.audioStartedAt {
                self.firstUpdateOffset = ProcessInfo.processInfo.systemUptime - start
            }
        }
    }
    func fail(_ error: String) { self.lock.withLock { self.failures.append(error) } }
}
