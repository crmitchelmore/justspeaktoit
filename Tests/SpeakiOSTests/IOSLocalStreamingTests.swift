#if os(iOS)
import AVFoundation
import Foundation
import SpeakCore
import XCTest
@testable import SpeakiOSLib

@MainActor
final class IOSLocalStreamingTests: XCTestCase {
    private let modelID = FluidAudioLocalModels.parakeetEOUID

    func testEOU_resolvesOnlyAsLocalStreamingEvenOffline() throws {
        let resolution = try IOSTranscriptionSession.resolve(modelID: modelID, mode: .streaming)
        XCTAssertEqual(resolution.backend, .downloadedLive)
        XCTAssertNil(resolution.route)
        XCTAssertFalse(resolution.isBatch)
        XCTAssertEqual(resolution.sampleRate, 16_000)
        XCTAssertEqual(resolution.resolvedStartupBackend, .sharedClient)
        XCTAssertThrowsError(try IOSTranscriptionSession.resolve(modelID: modelID, mode: .batch(retainRecording: true)))
        XCTAssertEqual(ModelCredentialResolver.requirement(for: modelID, purpose: .liveTranscription), .notRequired)

        for binding in [OfflineCaptureRequestBinding.ordinary, .keyboardProfile, .explicitModel] {
            let offline = OfflineCaptureRouting.decide(
                usesBatch: false, requestedModelID: modelID, binding: binding,
                connectivity: .unavailable, localCapability: .unavailable
            )
            guard case let .use(route) = offline else { return XCTFail("Local model was refused") }
            XCTAssertNil(route.notice)
            XCTAssertEqual(route.modelID, modelID)
        }
    }

    func testRecorderAndLentKeyboardEngine_useSamePreparedModelWithoutCredentials() async throws {
        let engine = TestStreamingEngine()
        let previous = IOSLocalTranscriptionEngines.current
        IOSLocalTranscriptionEngines.register(engine)
        defer {
            IOSLocalModelReadiness.shared.release()
            IOSLocalTranscriptionEngines.register(previous)
        }
        for keyboard in [false, true] {
            let manager = AudioSessionManager()
            manager.permissionStatus = { true }
            manager.configureRecording = { XCTAssertFalse(keyboard) }
            manager.deactivateRecording = { XCTAssertFalse(keyboard) }
            let session = try makeSession(manager)
            guard case let .shared(capture) = session.backend else { return XCTFail("Wrong capture backend") }
            capture.startCaptureAudio = {}
            let lent = AVAudioEngine()
            var returned = 0
            if keyboard {
                let lender: @MainActor @Sendable () -> LiveCaptureInput.EngineLease? = {
                    .init(engine: lent) { returned += 1 }
                }
                try await LiveCaptureInput.$engineLender.withValue(lender) { try await session.start() }
                XCTAssertTrue(capture.configurationNotificationObject === lent)
            } else {
                try await session.start()
            }
            XCTAssertTrue(IOSLocalTranscriptionModels.isInUse(modelID))
            let result = try await session.stop()
            XCTAssertEqual(result.text, "Hello world.")
            XCTAssertEqual(result.modelIdentifier, modelID)
            XCTAssertFalse(IOSLocalTranscriptionModels.isInUse(modelID))
            XCTAssertEqual(returned, keyboard ? 1 : 0)
        }
        let preparations = await engine.state.preparations
        let streams = await engine.state.streams
        XCTAssertEqual(preparations, 1)
        XCTAssertEqual(streams, 2)
    }

    func testUninstalledModel_failsBeforeMicrophoneWithoutCloudOrAppleFallback() async throws {
        let previous = IOSLocalTranscriptionEngines.current
        IOSLocalTranscriptionEngines.register(TestStreamingEngine(installed: false))
        defer { IOSLocalTranscriptionEngines.register(previous) }
        let manager = AudioSessionManager()
        manager.permissionStatus = { XCTFail("Unexpected microphone check"); return false }
        let session = try makeSession(manager)
        do {
            try await session.start()
            XCTFail("An uninstalled model cannot record")
        } catch IOSLocalTranscriptionError.notDownloaded {
            XCTAssertFalse(IOSLocalTranscriptionModels.isInUse(modelID))
        }
    }

    func testAudioSessionFailureAfterPreparation_releasesTheDecoder() async throws {
        let previous = IOSLocalTranscriptionEngines.current
        IOSLocalTranscriptionEngines.register(TestStreamingEngine())
        defer {
            IOSLocalModelReadiness.shared.release()
            IOSLocalTranscriptionEngines.register(previous)
        }
        let manager = AudioSessionManager()
        manager.permissionStatus = { true }
        manager.configureRecording = { throw KeyboardReadinessAudioError.noInput }
        manager.deactivateRecording = {}
        let session = try makeSession(manager)
        do {
            try await session.start()
            XCTFail("Unexpected capture")
        } catch {
            XCTAssertTrue(session.cancellationIsSettled)
            XCTAssertFalse(IOSLocalTranscriptionModels.isInUse(modelID))
        }
    }

    func testPCM_isNormalisedInOrderAndPartialArrivesBeforeStop() async throws {
        let stream = TestStream()
        let client = IOSLocalStreamingClient(session: stream)
        let heard = expectation(description: "Live words before stop")
        client.start(onTranscript: { text, isFinal in
            XCTAssertFalse(isFinal)
            if text == "Hello" { heard.fulfill() }
        }, onError: { XCTFail($0.localizedDescription) })
        client.sendAudio(Data([0, 128, 0, 0]))
        await fulfillment(of: [heard], timeout: 3)
        client.sendAudio(Data([0, 64]))
        let final = await client.finishAndWait()
        let chunks = await stream.chunks
        XCTAssertEqual(chunks, [[-1, 0], [0.5]])
        XCTAssertEqual(final, "Hello world.")
        XCTAssertEqual(client.finalShape, .cumulativeTranscript)
    }

    func testEmptyFinish_cannotPromoteAnUnconfirmedDraft() async {
        let stream = TestStream(final: "")
        let client = IOSLocalStreamingClient(session: stream)
        let failed = expectation(description: "Missing confirmation")
        client.start(onTranscript: { _, _ in }, onError: { error in
            guard case IOSLocalStreamingClient.Failure.missingFinal = error else { return XCTFail("Wrong error") }
            failed.fulfill()
        })
        client.sendAudio(Data([0, 16]))
        let final = await client.finishAndWait()
        XCTAssertNil(final)
        await fulfillment(of: [failed], timeout: 3)
    }

    func testQueueOverflow_abortsOnceAndReleasesBlockedAppend() async {
        let entered = expectation(description: "Started append")
        let failure = expectation(description: "Failed once")
        let stream = TestStream(block: { entered.fulfill() })
        let client = IOSLocalStreamingClient(session: stream, bufferLimit: 1)
        client.start(onTranscript: { _, _ in XCTFail("Late update") }, onError: { error in
            guard case IOSLocalStreamingClient.Failure.overloaded = error else { return XCTFail("Wrong error") }
            failure.fulfill()
        })
        client.sendAudio(Data([0, 16]))
        await fulfillment(of: [entered], timeout: 3)
        client.sendAudio(Data([0, 32]))
        client.sendAudio(Data([0, 64]))
        await fulfillment(of: [failure], timeout: 3)
        client.cancel()
        await client.awaitCancellationSettled()
        let cancels = await stream.cancels
        XCTAssertEqual(cancels, 1)
    }

    private func makeSession(_ manager: AudioSessionManager) throws -> IOSTranscriptionSession {
        try IOSTranscriptionSession(
            modelID: modelID, mode: .streaming, language: "en-GB",
            audioSessionManager: manager, batchAPIKey: "",
            liveAPIKey: { _ in XCTFail("A local stream must not ask for a provider key"); return "" }
        )
    }
}

private final class TestStreamingEngine: IOSLocalStreamingEngine, Sendable {
    actor State {
        var preparations = 0
        var streams = 0
        func prepare() { preparations += 1 }
        func makeStream() -> TestStream { streams += 1; return TestStream() }
    }

    let state = State()
    let installed: Bool
    init(installed: Bool = true) { self.installed = installed }
    func isInstalled(_ model: LocalTranscriptionModel) -> Bool { installed }
    func installedSizeBytes(_ model: LocalTranscriptionModel) -> Int64? { nil }
    func isRecommendedOnThisDevice(_ model: LocalTranscriptionModel) -> Bool { true }
    func install(_ model: LocalTranscriptionModel, progress: @escaping @Sendable (Double) -> Void) async throws {}
    func remove(_ model: LocalTranscriptionModel) throws {}
    func prepare(_ model: LocalTranscriptionModel) async throws { await state.prepare() }
    func unload() async {}
    func makeStream(for model: LocalTranscriptionModel) async throws -> any IOSLocalStreamingSession {
        await state.makeStream()
    }
    func transcribe(fileAt url: URL, model: LocalTranscriptionModel, language: String?) async throws -> String {
        XCTFail("Unexpected batch request")
        return ""
    }
}

private actor TestStream: IOSLocalStreamingSession {
    private(set) var chunks: [[Float]] = []
    private(set) var cancels = 0
    private let final: String
    private let block: (@Sendable () -> Void)?
    private var resume: CheckedContinuation<Void, Never>?

    init(final: String = "Hello world.", block: (@Sendable () -> Void)? = nil) {
        self.final = final
        self.block = block
    }

    func append(_ samples: [Float]) async throws -> String {
        chunks.append(samples)
        if let block {
            await withCheckedContinuation { resume = $0; block() }
        }
        return chunks.count == 1 ? "Hello" : "Hello world"
    }

    func finish() async throws -> String { final }
    func cancel() async {
        cancels += 1
        resume?.resume()
        resume = nil
    }
}
#endif
