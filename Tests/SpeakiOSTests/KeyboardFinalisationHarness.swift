#if os(iOS)
import SpeakCore
import XCTest
@testable import SpeakiOSLib

@MainActor
final class KeyboardFinalisationHarness {
    @MainActor
    final class Gate {
        var onWait: () -> Void = {}
        private var continuation: CheckedContinuation<Void, Never>?
        private var released = false

        func wait() async {
            guard !released else { return }
            await withCheckedContinuation {
                continuation = $0
                onWait()
            }
        }

        func release() {
            released = true
            continuation?.resume()
            continuation = nil
        }
    }

    @MainActor
    final class TestClock {
        var time = ContinuousClock.now
        func advance(by duration: Duration) { time += duration }
    }

    @MainActor
    final class TestAudio: KeyboardReadinessAudio {
        let gate = Gate()
        var starts = 0
        var hasLiveInput = false
        var isRunning = true
        func startAndVerify() async throws {
            starts += 1
            await gate.wait()
            hasLiveInput = true
        }
        func lendRunningEngine() -> LiveCaptureInput.EngineLease? { nil }
        func stop(deactivateAudioSession: Bool) { isRunning = false }
    }

    let suite = "KeyboardInstantFinalisationTests.\(UUID())"
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let defaults: UserDefaults
    let app: KeyboardHandoffStore
    let keyboard: KeyboardHandoffStore
    let delivery: KeyboardDeliveryStore
    let historyFile: URL
    let history: iOSHistoryManager
    let sessions: KeyboardInstantDictationStore
    let clock = TestClock()
    let audio = TestAudio()
    let coordinator: KeyboardInstantDictationCoordinator
    var drain = Gate()
    var polish = Gate()
    var running = false
    var stops = 0
    var acknowledgements = 0
    var providerFailed = false
    var polishes = 0
    var resumptions = 0
    var savedTexts: [String] = []
    var resultText = "Captured words"
    var polishFails = false

    init(
        unwritableHistory: Bool = false,
        usesProductionHandoff: Bool = false,
        recordingService: @escaping @MainActor () -> TranscriptionRecordingService = { .shared },
        isForeground: @escaping @MainActor () -> Bool = { true }
    ) throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        app = KeyboardHandoffStore(defaults: defaults, role: .containingApp)
        keyboard = KeyboardHandoffStore(defaults: defaults, role: .keyboardExtension)
        delivery = KeyboardDeliveryStore(defaults: defaults)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var file = directory.appendingPathComponent("history.json")
        if unwritableHistory {
            // A file cannot become the parent directory of the History JSON.
            try Data().write(to: file)
            file.appendPathComponent("blocked.json")
        }
        historyFile = file
        history = iOSHistoryManager(
            fileURL: historyFile, syncEnabled: false, userDefaults: defaults
        )
        sessions = KeyboardInstantDictationStore(defaults: defaults)
        _ = sessions.start(enabling: true)
        coordinator = KeyboardInstantDictationCoordinator(
            sessionStore: sessions, handoffStore: app, deliveryStore: delivery, readinessAudio: audio,
            recordingService: recordingService, now: { [clock] in clock.time }, isForeground: isForeground
        )
        coordinator.armReadinessBounds()
        if !usesProductionHandoff { installTestOperations() }
    }

    private func installTestOperations() {
        // Weak captures: `cleanUp()` releases the gates, so a drain or polish
        // can resume after the test has released this harness.
        coordinator.handoff.finalisation = .init(
            isRunning: { [weak self] in self?.running ?? false },
            partialText: { "Captured partial" },
            stop: { [weak self] delivery in
                guard let self else { return KeyboardFinalisationHarness.result(text: "") }
                self.stops += 1
                self.running = false
                let text = self.resultText
                await self.drain.wait()
                if !self.providerFailed {
                    delivery.prepare { [weak self] in self?.acknowledgements += 1 }
                }
                return KeyboardFinalisationHarness.result(text: text)
            },
            cancel: { [weak self] in self?.running = false },
            polish: { [weak self] _, _ in
                guard let self else { throw CancellationError() }
                self.polishes += 1
                await self.polish.wait()
                if self.polishFails { throw PostProcessingError.emptyResult }
                return "Polished words"
            },
            save: { [weak self] text, result in
                guard let self else { return false }
                self.savedTexts.append(text)
                return await self.history.recordTranscriptionAndWait(
                    text: text, model: result.modelIdentifier, duration: result.duration
                ) != nil
            },
            resumeReadiness: { [weak self] in self?.resumptions += 1 }
        )
    }

    func saveFinishedHandoffToTestHistory() {
        coordinator.handoff.finalisation.save = { [history] text, result in
            await history.recordTranscriptionAndWait(
                text: text, model: result.modelIdentifier, duration: result.duration
            ) != nil
        }
    }

    private static func result(text: String) -> TranscriptionResult {
        TranscriptionResult(
            text: text, segments: [], confidence: nil, duration: 3,
            modelIdentifier: "test-model", cost: nil, rawPayload: nil, debugInfo: nil
        )
    }

    func startRequest(
        polishes: Bool = false, targetDocumentIdentifier: UUID? = nil, now: Date = Date()
    ) throws -> KeyboardHandoffRecord {
        let profile = KeyboardDictationProfileOption(
            id: "test", displayName: "Test", chipLabel: "Test", route: .appHandoff,
            transcriptionMode: .streaming, transcriptionModelIdentifier: "test-model",
            languageIdentifier: "en", postProcessingEnabled: polishes,
            postProcessingModelIdentifier: polishes ? "test-polish" : nil
        )
        let request = try keyboard.createRequest(
            targetDocumentIdentifier: targetDocumentIdentifier, profile: profile, now: now
        )
        try app.markRecording(requestID: request.requestID)
        coordinator.handoff.claimRecording(for: request)
        running = true
        return request
    }

    func assertCompleted(
        _ requestID: UUID, text: String, documentIdentifier: UUID? = nil,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(app.activeRecord()?.requestID, requestID, file: file, line: line)
        XCTAssertEqual(app.activeRecord()?.phase, .completed, file: file, line: line)
        XCTAssertEqual(app.activeRecord()?.transcript, text, file: file, line: line)
        XCTAssertEqual(
            app.readyResult(requestID: requestID, documentIdentifier: documentIdentifier), text, file: file, line: line
        )
        XCTAssertNil(app.readyResult(requestID: UUID(), documentIdentifier: documentIdentifier), file: file, line: line)
        XCTAssertNil(app.activeRecord()?.failureCode, file: file, line: line)
        XCTAssertEqual(stops, 1, file: file, line: line)
        XCTAssertEqual(acknowledgements, 1, file: file, line: line)
        XCTAssertEqual(history.items.count, 1, file: file, line: line)
        XCTAssertEqual(savedTexts, [text], file: file, line: line)
        XCTAssertEqual(resumptions, 1, file: file, line: line)
    }

    func cleanUp() {
        drain.release()
        polish.release()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }
}
#endif
