import Foundation
import XCTest
import SpeakCore
import SpeakDesktop
import SpeakDesktopHost

/// The recording HUD follows one dictation through the shared controller.
final class DesktopHostHUDTests: XCTestCase {
    private var directory: URL!
    private var controller: DesktopHostController<FakePlatform>!
    private var batchIndex = 0

    override func setUp() async throws {
        FakeLog.shared.reset()
        DesktopHostModels.configure(streamingQualified: false)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("hud-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        batchIndex = try XCTUnwrap(
            DesktopHostModels.all.firstIndex { DesktopTranscription.provider(for: $0.id) != nil }
        )
        let model = DesktopHostModels.all[batchIndex].id
        let credential = try XCTUnwrap(DesktopHostModels.provider(for: model)).apiKeyIdentifier
        FakeLog.shared.setKey("synthetic-key", name: credential)
    }

    override func tearDown() async throws {
        await controller?.close()
        try? FileManager.default.removeItem(at: directory)
        DesktopHostModels.configure(streamingQualified: true)
    }

    private func start(_ effects: some DesktopHostEffects<FakePlatform>) async throws {
        controller = try DesktopHostController<FakePlatform>.consented(directory: directory, effects: effects)
        await controller.markReadyForSelfTest()
    }

    private func toggle(target: String? = "editor", deviceID: String = "") async {
        await controller.toggle(
            target: target, modelIndex: batchIndex, deviceID: deviceID, targetExecutablePath: nil,
            textOutput: FakeTextOutput()
        )
    }

    private func waitFor(_ description: String, _ condition: () async -> Bool) async throws {
        for _ in 0..<500 {
            if await condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Timed out waiting for \(description)")
    }

    func testBackgroundStopTargetsOnlyTheDisplayedSystemOrMixedRecording() async throws {
        try await start(SyntheticEffects())
        var previous = UUID()
        for (device, source) in [(FakePlatform.defaultMonitorDeviceID, AudioCaptureSource.system),
                                 (desktopMixedInputPrefix, .both)] {
            await toggle(deviceID: device)
            let indicator = try XCTUnwrap(FakeLog.shared.huds.last)
            let id = try XCTUnwrap(indicator.backgroundRecordingID)
            XCTAssertEqual(indicator.headline, source.displayName)
            XCTAssertTrue(indicator.compact)
            XCTAssertFalse(indicator.expanded)
            XCTAssertNil(indicator.liveText)
            await controller.stopBackgroundRecording(id: previous)
            let active = await controller.automationStatus()
            XCTAssertEqual(active.sessionActive, true)
            await controller.stopBackgroundRecording(id: id)
            try await waitFor("the background capture result") {
                FakeLog.shared.huds.last?.phase.isTerminal == true
            }
            XCTAssertEqual(FakeLog.shared.huds.last?.backgroundRecordingID, id)
            XCTAssertNil(FakeLog.shared.huds.last?.subheadline)
            previous = id
        }
        await toggle()
        XCTAssertNil(FakeLog.shared.huds.last?.backgroundRecordingID)
        await controller.stopBackgroundRecording(id: previous)
        let active = await controller.automationStatus()
        XCTAssertEqual(active.sessionActive, true)
    }

    func testADictationWalksThePhasesAndTheOutputFinishesIt() async throws {
        try await start(SyntheticEffects())
        await toggle()
        await toggle()
        try await waitFor("the HUD to finish") { FakeLog.shared.huds.last?.phase.isTerminal == true }
        let frames = FakeLog.shared.huds
        XCTAssertEqual(frames.first?.phase, .recording)
        // The first input can update the microphone caption before Stop.
        XCTAssertEqual(Array(frames.drop(while: { $0.phase == .recording })), [
            .transcribing(), .delivering(copying: false), .success("Delivered.")
        ])
        XCTAssertEqual(FakeLog.shared.huds.last?.displayDuration, DesktopHUDState.successDisplayDuration)
    }

    func testAFailedTranscriptionFinishesWithItsReason() async throws {
        try await start(GatedEffects(gate: Gate(open: true)))
        await toggle()
        await toggle()
        let last = try XCTUnwrap(FakeLog.shared.huds.last)
        XCTAssertEqual(last.phase, .failure)
        XCTAssertEqual(last.headline, "Transcription failed")
        XCTAssertEqual(last.displayDuration, DesktopHUDState.failureDisplayDuration)
    }

    func testARecordingThatCannotStartSaysWhy() async throws {
        FakeLog.shared.keys = [:]
        try await start(SyntheticEffects())
        await toggle()
        XCTAssertEqual(FakeLog.shared.huds.count, 1)
        XCTAssertEqual(FakeLog.shared.huds.first?.phase, .failure)
        XCTAssertEqual(FakeLog.shared.huds.first?.headline, "Recording could not start")
    }

    func testImportsNeverShowTheHUD() async throws {
        try await start(SyntheticEffects())
        let audio = directory.appendingPathComponent("memo.wav")
        try Data(repeating: 1, count: 64).write(to: audio)
        await controller.importAudio(path: audio.path, modelIndex: batchIndex)
        let saved = try await DesktopRecordingStore(directory: directory.appendingPathComponent("History"))
            .recoverInterruptedRecordings().records
        XCTAssertEqual(saved.first?.result?.text, "Synthetic transcript")
        XCTAssertTrue(FakeLog.shared.huds.isEmpty)
    }

    func testAudioReview_OnlyTheCurrentApprovalCanImportTheInspectedBytes() async throws {
        try await start(SyntheticEffects())
        let audio = directory.appendingPathComponent("memo.wav")
        let receipt = directory.appendingPathComponent("receipt")
        let original = Data(repeating: 1, count: 64)
        try original.write(to: audio)
        let history = try DesktopRecordingStore(directory: directory.appendingPathComponent("History"))
        await controller.reviewAudio(path: audio.path, modelIndex: batchIndex) { _ in
            AudioImportPreview(duration: 90, channels: 2, decodable: true)
        } present: { token, message in
            XCTAssertTrue(message.contains("Channels: 2"))
            try Data(token.uuidString.utf8).write(to: receipt)
        }
        let token = try String(contentsOf: receipt, encoding: .utf8)
        try Data(repeating: 2, count: 64).write(to: audio)
        await controller.answerAudioImport(UUID().uuidString, confirm: true)
        let before = try await history.recoverInterruptedRecordings().records
        XCTAssertTrue(before.isEmpty)
        await controller.answerAudioImport(token, confirm: true)
        await controller.answerAudioImport(token, confirm: true)
        let saved = try await DesktopRecordingStore(directory: directory.appendingPathComponent("History"))
            .recoverInterruptedRecordings().records
        XCTAssertEqual(saved.count, 1)
        let filename = try XCTUnwrap(saved.first?.audioFilename)
        let copy = directory.appendingPathComponent("History").appendingPathComponent(filename)
        XCTAssertEqual(try Data(contentsOf: copy), original)
    }

    func testALateOutputNeverFinishesANewerDictation() async throws {
        let effects = BlockingOutputEffects()
        try await start(effects)
        await toggle()
        await toggle()
        try await waitFor("the first output to start") { effects.started }
        XCTAssertEqual(FakeLog.shared.huds.last, .delivering(copying: false))
        let replacement = FakeLog.shared.huds.count
        await toggle()
        XCTAssertEqual(FakeLog.shared.huds.last?.phase, .recording)
        effects.release()
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(FakeLog.shared.huds.dropFirst(replacement).allSatisfy { $0.phase == .recording })
    }

    func testLiveTextKeepsTheLatestWords() {
        let long = String(repeating: "word ", count: 100) + "latest"
        let state = DesktopHUDState.recording(profile: "Email", liveText: long)
        XCTAssertEqual(state.subheadline, "Profile: Email")
        XCTAssertEqual(state.liveText?.count, DesktopHUDState.liveTextLimit)
        XCTAssertEqual(state.liveText?.hasPrefix("…"), true)
        XCTAssertEqual(state.liveText?.hasSuffix("latest"), true)
        XCTAssertNil(DesktopHUDState.recording(profile: nil, liveText: "  ").liveText)
        XCTAssertTrue(state.showsClock)
        XCTAssertFalse(DesktopHUDState.success("Done").showsClock)
    }
}

/// Output blocks until released, like a slow target application.
final class BlockingOutputEffects: DesktopHostEffects, @unchecked Sendable {
    typealias Platform = FakePlatform
    private let lock = NSLock()
    private var isStarted = false
    private var isReleased = false
    var started: Bool { lock.withLock { isStarted } }
    func release() { lock.withLock { isReleased = true } }

    func apiKey(name: String) throws -> String { FakeLog.shared.key(name) }
    func makeCapture(
        context: DesktopCaptureContext, deviceID: String, sampleRate: Int, frameMilliseconds: Int
    ) throws -> any DesktopRecordingCapture { SyntheticCapture(context: context) }
    func makeLiveClient(
        model: String, key: String, language: String?, azureEndpoint: String
    ) -> (any FinalizingStreamingTranscriptionClient)? {
        nil
    }
    func transcribe(
        _ request: DesktopHostTranscriptionRequest, with controller: DesktopHostController<FakePlatform>
    ) async throws -> TranscriptionResult {
        TranscriptionResult(
            text: "First dictation", segments: [], confidence: nil, duration: request.duration,
            modelIdentifier: request.model, cost: nil, rawPayload: nil, debugInfo: nil
        )
    }
    func perform(_ job: FakeJob, text: String) -> DesktopTextOutputResult {
        lock.withLock { isStarted = true }
        while !lock.withLock({ isReleased }) { Thread.sleep(forTimeInterval: 0.002) }
        return DesktopTextOutputResult(.confirmedInsertion, status: "Delivered late.")
    }
    func writeSettings(_ data: Data, to url: URL) throws { try data.write(to: url, options: .atomic) }
}
