import Foundation
import SpeakCore
import SpeakDesktop
import SpeakDesktopHost
import SpeakTestSupport
import XCTest

final class DesktopHostLiveProjectionTests: XCTestCase {
    func testActualHostForwardsEmptyRetractionToWindowAndClearsLiveHUD() async throws {
        FakeLog.shared.reset()
        DesktopHostModels.configure(streamingQualified: true)
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("host-live-projection-\(UUID().uuidString)")
        let effects = HostLiveProjectionEffects()
        let controller = try DesktopHostController<FakePlatform>.consented(directory: directory, effects: effects)
        await controller.markReadyForSelfTest()
        let modelIndex = try configureAssemblyAI()
        do {
            await controller.toggle(
                target: "editor", modelIndex: modelIndex, deviceID: "", targetExecutablePath: nil,
                textOutput: FakeTextOutput()
            )
            let initial = await controller.automationStatus()
            XCTAssertEqual(initial.liveText, "")
            try await replay(effects.client, on: controller)
            XCTAssertTrue(effects.outputs.isEmpty, "Live preview never takes final insertion ownership")
            await controller.close()
            let idle = await controller.automationStatus()
            XCTAssertNil(idle.liveText)
            let updates = FakeLog.shared.transcripts
            effects.client.emit("Retired callback")
            try await Task.sleep(for: .milliseconds(150))
            XCTAssertEqual(FakeLog.shared.transcripts, updates)
        } catch {
            await controller.close()
            try FileManager.default.removeItem(at: directory)
            throw error
        }
        await controller.close()
        try FileManager.default.removeItem(at: directory)
    }

    private func replay(
        _ client: HostProjectionClient, on controller: DesktopHostController<FakePlatform>
    ) async throws {
        for step in try TranscriptRevision.replay() {
            if step.event == "failure" {
                client.fail()
                try await waitFor {
                    let history = await controller.history
                    return history.values.contains { $0.failure != nil && $0.displayText == step.text }
                }
                return
            }
            client.emit(step.text, final: step.event == "final", projected: step.event != "blank")
            let status = await controller.automationStatus()
            XCTAssertEqual(status.liveText, step.visible, step.event)
            try await waitFor {
                FakeLog.shared.transcripts.last == step.visible
                    && FakeLog.shared.huds.last?.phase == .recording
                    && FakeLog.shared.huds.last?.liveText == (step.visible.isEmpty ? nil : step.visible)
            }
        }
    }

    private func configureAssemblyAI() throws -> Int {
        let modelIndex = try XCTUnwrap(DesktopHostModels.all.firstIndex {
            $0.id == AssemblyAIModels.universal36ProStreamingID
        })
        let credential = try XCTUnwrap(DesktopHostModels.provider(
            for: AssemblyAIModels.universal36ProStreamingID
        )).apiKeyIdentifier
        FakeLog.shared.setKey("synthetic", name: credential)
        return modelIndex
    }

    private func waitFor(_ condition: () async -> Bool) async throws {
        for _ in 0..<500 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Host did not forward the authoritative transcript projection")
    }
}

private final class HostLiveProjectionEffects: DesktopHostEffects, @unchecked Sendable {
    typealias Platform = FakePlatform
    let client = HostProjectionClient()
    private let base = SyntheticEffects()
    var outputs: [(FakeJob, String)] { base.outputs }

    func apiKey(name: String) throws -> String { try base.apiKey(name: name) }
    func makeCapture(
        context: DesktopCaptureContext, deviceID: String, sampleRate: Int, frameMilliseconds: Int
    ) throws -> any DesktopRecordingCapture {
        try base.makeCapture(
            context: context, deviceID: deviceID, sampleRate: sampleRate, frameMilliseconds: frameMilliseconds
        )
    }
    func makeLiveClient(
        model: String, key: String, language: String?, azureEndpoint: String
    ) -> (any FinalizingStreamingTranscriptionClient)? { client }
    func transcribe(
        _ request: DesktopHostTranscriptionRequest, with controller: DesktopHostController<FakePlatform>
    ) async throws -> TranscriptionResult {
        try await base.transcribe(request, with: controller)
    }
    func perform(_ job: FakeJob, text: String) -> DesktopTextOutputResult { base.perform(job, text: text) }
    func writeSettings(_ data: Data, to url: URL) throws { try base.writeSettings(data, to: url) }
}

private final class HostProjectionClient: FinalizingStreamingTranscriptionClient,
    StreamingTranscriptSnapshotProviding, @unchecked Sendable {
    let finalShape = TranscriptFinalShape.standaloneSegments
    private let lock = NSLock()
    private var display: String? = ""
    private var callback: ((String, Bool) -> Void)?
    private var failure: ((Error) -> Void)?

    func start(onTranscript: @escaping (String, Bool) -> Void, onError: @escaping (Error) -> Void) {
        lock.withLock {
            callback = onTranscript
            failure = onError
        }
    }
    func sendAudio(_ audioData: Data) {}
    func stop() {}
    func finishAndWait() async -> String? { lock.withLock { display } }
    func transcriptSnapshot(captureDuration: TimeInterval) -> StreamingTranscriptSnapshot {
        lock.withLock { StreamingTranscriptSnapshot(displayText: display) }
    }
    func emit(_ text: String, final: Bool = false, projected: Bool = true) {
        let receiver = lock.withLock { display = projected ? text : nil; return callback }
        receiver?(text, final)
    }

    func fail() { lock.withLock { failure }?(URLError(.networkConnectionLost)) }
}
