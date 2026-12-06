#if os(iOS)
import AVFoundation
import Combine
import SpeakCore
import XCTest
@testable import SpeakiOSLib

@MainActor
final class InterruptionFinalisationTests: XCTestCase { // swiftlint:disable:this type_body_length
    func testInterruption_destinationsKeepOneResultWithoutDeferredError() async throws {
        for destination: HardwareTriggerDestination in [.historyOnly, .clipboard, .clipboardAndPostProcess] {
            let harness = try Harness()
            defer { harness.cleanUp() }
            try await harness.start(destination: destination)
            harness.session.emitPartial("Captured words")
            harness.session.interrupt()
            harness.session.interrupt()
            harness.session.endInterruption()
            await settle(until: harness.service.state == .idle)
            XCTAssertEqual(harness.session.stops, 1)
            XCTAssertEqual(harness.service.state, .idle)
            XCTAssertFalse(harness.shared.isRecording)
            XCTAssertNil(harness.service.lastSessionError)
            XCTAssertEqual(harness.service.captureStopNotice, iOSTranscriptionError.interrupted.localizedDescription)
            XCTAssertEqual(harness.history.items.count, 1)
            XCTAssertEqual(harness.history.items.first?.transcription, "Captured words")
            XCTAssertEqual(harness.pasteboard.string, destination == .historyOnly ? "Original" : "Captured words")
            XCTAssertEqual(harness.pasteboard.writes, destination == .historyOnly ? 0 : 1)
        }
    }

    func testInterruptedPolish_copiesRawThenUsesTheOriginalPolishPolicy() async throws {
        let harness = try Harness(polishing: true)
        defer { harness.cleanUp() }
        try await harness.start(destination: .clipboardAndPostProcess)
        harness.session.emitPartial("Raw words")
        harness.session.interrupt()
        await settle(until: harness.service.state == .idle && !harness.service.isPostProcessing)
        XCTAssertEqual(harness.history.items.count, 1)
        XCTAssertEqual(harness.history.items.first?.transcription, "Raw words")
        XCTAssertEqual(harness.history.items.first?.postProcessedTranscription, "Polished Raw words")
        // The raw transcript is copied once at stop; polish lands in History and
        // the shared result, never as a delayed clipboard rewrite (issue #934).
        XCTAssertEqual(harness.pasteboard.string, "Raw words")
        XCTAssertEqual(harness.pasteboard.writes, 1)
        XCTAssertEqual(harness.shared.lastCompletedTranscript, "Polished Raw words")
        XCTAssertNil(harness.service.lastSessionError)
    }

    func testEmptyInterruption_keepsClipboardAndDoesNotInventText() async throws {
        for text in ["", " \n\t "] {
            let harness = try Harness()
            defer { harness.cleanUp() }
            try await harness.start(destination: .clipboard)
            harness.session.emitPartial(text)
            harness.session.interrupt()
            await settle(until: harness.service.state == .idle)
            XCTAssertEqual(harness.pasteboard.string, "Original")
            XCTAssertEqual(harness.pasteboard.writes, 0)
            XCTAssertTrue(harness.history.items.allSatisfy { $0.transcription.isEmpty })
            XCTAssertNil(harness.service.lastSessionError)
        }
    }

    func testKeyboardInterruption_delegatesToOriginalCompletionWithoutLegacyOutput() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        var results: [String] = []
        try await harness.service.startRecording(
            sharesLiveTranscript: false, requiresLiveActivity: false, destination: .historyOnly,
            onCaptureDisruption: {
                let result = await harness.service.stopRecording(destination: .historyOnly, saveToHistory: false)
                results.append(result.text)
            }
        )
        harness.session.emitPartial("Keyboard words")
        harness.session.interrupt()
        await settle(until: harness.service.state == .idle)
        XCTAssertEqual(results, ["Keyboard words"])
        XCTAssertTrue(harness.history.items.isEmpty)
        XCTAssertEqual(harness.pasteboard.writes, 0)
        XCTAssertNotEqual(harness.shared.lastCompletedTranscript, "Keyboard words")
        XCTAssertNil(harness.service.lastSessionError)
    }

    func testConcurrentStopAndDrainFailure_keepsPartialAndReportsRealError() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let draining = expectation(description: "draining")
        var finish: CheckedContinuation<TranscriptionResult, Error>?
        harness.session.finish = {
            try await withCheckedThrowingContinuation {
                finish = $0
                draining.fulfill()
            }
        }
        try await harness.start(destination: .historyOnly)
        harness.session.emitPartial("Available partial")
        harness.session.interrupt()
        await fulfillment(of: [draining], timeout: 2)
        _ = await harness.service.stopRecording(destination: .clipboard)
        harness.session.onError?(iOSTranscriptionError.microphoneChanged)
        harness.session.endInterruption()
        XCTAssertFalse(harness.shared.isRecording)
        XCTAssertEqual(harness.service.state, .stopping)
        finish?.resume(throwing: TestFailure.drain)
        // The bounded stop unwinds a deadline task group before the owner can
        // publish, so wait for the run to settle rather than a fixed number of hops.
        await settle(until: harness.service.state == .idle)
        XCTAssertEqual(harness.session.stops, 1)
        XCTAssertEqual(harness.history.items.count, 1)
        XCTAssertEqual(harness.history.items.first?.transcription, "Available partial")
        XCTAssertTrue(harness.service.lastSessionError is TestFailure)
        XCTAssertEqual(harness.pasteboard.writes, 0)
    }

    func testCancelDuringInterruptionDrain_suppressesOutputAndOldCallbacksCannotStopNextRun() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        let draining = expectation(description: "draining")
        var finish: CheckedContinuation<TranscriptionResult, Error>?
        harness.session.finish = {
            try await withCheckedThrowingContinuation {
                finish = $0
                draining.fulfill()
            }
        }
        try await harness.start(destination: .clipboard)
        let oldError = harness.session.onError
        let oldPartial = harness.session.onPartialResult
        harness.session.emitPartial("Cancelled words")
        harness.session.interrupt()
        await fulfillment(of: [draining], timeout: 2)
        harness.service.cancelRecording()
        finish?.resume(returning: InterruptionSession.result("Cancelled words"))
        await settle(until: harness.service.state == .idle)
        XCTAssertEqual(harness.service.state, .idle)
        XCTAssertTrue(harness.history.items.isEmpty)
        XCTAssertEqual(harness.pasteboard.writes, 0)
        let next = InterruptionSession()
        harness.service.makeSession = { next }
        try await harness.start(destination: .historyOnly)
        oldError?(iOSTranscriptionError.interrupted)
        oldPartial?("Late old text", false)
        harness.session.endInterruption()
        await settle()
        XCTAssertTrue(harness.service.isRunning)
        XCTAssertEqual(harness.service.partialText, "")
        XCTAssertNil(harness.service.captureStopNotice)
        harness.service.cancelRecording()
    }

    func testQueuedBeginAfterCancel_cannotTerminateReplacementRun() async throws {
        let harness = try Harness()
        defer { harness.cleanUp() }
        try await harness.start(destination: .clipboard)
        harness.session.interrupt()
        harness.service.cancelRecording()
        try await harness.start(destination: .historyOnly)
        await settle()
        XCTAssertTrue(harness.service.isRunning)
        XCTAssertEqual(harness.session.stops, 0)
        XCTAssertTrue(harness.history.items.isEmpty)
        harness.service.cancelRecording()
    }

    func testForegroundInterruption_finalisesOwnerAndPreservesPartialOnRealFailure() async throws {
        let harness = try Harness()
        let coordinator = harness.makeCoordinator()
        let cleanup = HistoryFixtureCleanup(directory: harness.directory, defaults: harness.defaults,
                                            suite: harness.suite, history: harness.history)
        cleanup.register(on: self, terminal: coordinator.$state.map { $0 == .idle }.eraseToAnyPublisher()) {
            harness.storage.release()
            harness.service.cancelRecording()
            coordinator.cancel()
        }
        harness.session.finish = { throw TestFailure.drain }
        try await coordinator.start()
        let writeEntered = expectation(description: "Foreground History write admitted")
        harness.storage.holdWrite(writeEntered)
        defer { harness.storage.release() }
        let settled = expectation(description: "Foreground stop released its owner")
        var ownerReleaseObserved = false, ownedRowEmitted = false
        let observation = coordinator.$state
            .drop(while: { $0 != .stopping })
            .first(where: { $0 == .idle })
            .sink { _ in ownerReleaseObserved = true; settled.fulfill() }
        let rowObservation = harness.history.$items
            .first(where: { $0.contains { $0.transcription == "Foreground words" } })
            .sink { _ in ownedRowEmitted = true }
        defer { observation.cancel(); rowObservation.cancel() }
        harness.session.emitPartial("Foreground words")
        harness.session.interrupt()
        await fulfillment(of: [writeEntered], timeout: 2)
        XCTAssertEqual(coordinator.state, .stopping)
        XCTAssertTrue(harness.history.items.isEmpty, "The held write has not published a receipt")
        harness.storage.release()
        await fulfillment(of: [settled], timeout: 2)
        harness.storage.emitForegroundSettlementDiagnosticIfNeeded(
            ownerReleaseObserved: ownerReleaseObserved, ownedRowEmitted: ownedRowEmitted, state: coordinator.state
        )
        XCTAssertEqual(coordinator.state, .idle)
        XCTAssertFalse(coordinator.isRunning)
        XCTAssertFalse(harness.shared.isRecording)
        XCTAssertEqual(harness.session.stops, 1)
        XCTAssertEqual(harness.history.items.count, 1)
        XCTAssertEqual(harness.history.items.first?.transcription, "Foreground words")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let persisted = try decoder.decode(
            [iOSHistoryItem].self, from: Data(contentsOf: harness.directory.appendingPathComponent("history.json"))
        )
        XCTAssertEqual(persisted.map(\.transcription), ["Foreground words"])
        XCTAssertTrue(coordinator.error is TestFailure)
        XCTAssertEqual(coordinator.captureStopNotice, iOSTranscriptionError.interrupted.localizedDescription)
        XCTAssertEqual(harness.pasteboard.writes, 0)
        await coordinator.cancelAndWait()
    }

    func testForegroundSuccess_hasNoErrorAndIgnoresRetiredOwnerCallbacks() async throws {
        let harness = try Harness()
        let coordinator = harness.makeCoordinator()
        let cleanup = HistoryFixtureCleanup(directory: harness.directory, defaults: harness.defaults,
                                            suite: harness.suite, history: harness.history)
        cleanup.register(on: self, terminal: coordinator.$state.map { $0 == .idle }.eraseToAnyPublisher()) {
            harness.storage.release()
            harness.service.cancelRecording()
            coordinator.cancel()
        }
        try await coordinator.start()
        let oldError = harness.session.onError
        let oldPartial = harness.session.onPartialResult
        let writeEntered = expectation(description: "Successful foreground History write admitted")
        harness.storage.holdWrite(writeEntered)
        defer { harness.storage.release() }
        let settled = expectation(description: "Successful foreground stop released its owner")
        let observation = coordinator.$state.drop(while: { $0 != .stopping })
            .first(where: { $0 == .idle })
            .sink { _ in settled.fulfill() }
        defer { observation.cancel() }
        harness.session.emitPartial("Foreground success")
        harness.session.interrupt()
        await fulfillment(of: [writeEntered], timeout: 2)
        XCTAssertEqual(coordinator.state, .stopping)
        XCTAssertTrue(harness.history.items.isEmpty, "The held write has not published a receipt")
        harness.storage.release()
        await fulfillment(of: [settled], timeout: 2)
        XCTAssertEqual(coordinator.state, .idle)
        XCTAssertFalse(coordinator.isRunning)
        XCTAssertNil(coordinator.error)
        XCTAssertEqual(harness.history.items.count, 1)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let persisted = try decoder.decode(
            [iOSHistoryItem].self, from: Data(contentsOf: harness.directory.appendingPathComponent("history.json"))
        )
        XCTAssertEqual(persisted.map(\.transcription), ["Foreground success"])
        let next = InterruptionSession()
        coordinator.makeSession = { next }
        try await coordinator.start()
        oldError?(iOSTranscriptionError.interrupted)
        oldPartial?("Retired words", false)
        harness.session.endInterruption()
        // Retired callbacks reject synchronously, and .ended is filtered before
        // the observer's actor hop, so these actions admit no deferred work.
        XCTAssertTrue(coordinator.isRunning)
        XCTAssertEqual(coordinator.partialText, "")
        XCTAssertNil(coordinator.captureStopNotice)
        XCTAssertNil(coordinator.error)
        await coordinator.cancelAndWait()
    }

    private func settle() async {
        for _ in 0..<30 { await Task.yield() }
    }

    /// Polls for up to ten seconds; loaded CI simulators took over two (#1761).
    private func settle(until condition: @autoclosure @MainActor () -> Bool) async {
        for _ in 0..<1_000 where !condition() {
            try? await Task.sleep(for: .milliseconds(10))
        }
        await settle()
    }
}

private enum TestFailure: Error { case drain }

@MainActor
private final class Harness {
    let suite = "InterruptionFinalisation.\(UUID())"
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let defaults: UserDefaults
    let shared: SharedTranscriptionState
    let history: iOSHistoryManager
    let storage: HistoryAsyncStorage
    let pasteboard = InterruptionPasteboard()
    let session = InterruptionSession()
    let service: TranscriptionRecordingService

    init(polishing: Bool = false) throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        shared = SharedTranscriptionState(defaults: defaults)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let historyFile = directory.appendingPathComponent("history.json")
        storage = HistoryAsyncStorage(primary: historyFile)
        history = iOSHistoryManager(fileURL: historyFile, syncEnabled: false, userDefaults: defaults,
                                    storageIO: storage.storageIO)
        service = TranscriptionRecordingService(
            sharedState: shared, historyManager: history,
            polishClipboard: PolishClipboard(pasteboard: pasteboard),
            hasPolishingKey: { polishing }, polish: { text, _, _ in "Polished \(text)" }
        )
        service.makeSession = { [session] in session }
    }

    func makeCoordinator() -> TranscriberCoordinator {
        let coordinator = TranscriberCoordinator(
            sharedState: shared, historyManager: history,
            ensureKeysLoaded: {}, liveActivitiesEnabled: { false }, headlessState: { .idle }
        )
        coordinator.makeSession = { [session] in session }
        return coordinator
    }

    func start(destination: HardwareTriggerDestination) async throws {
        try await service.startRecording(requiresLiveActivity: false, destination: destination)
    }

    func cleanUp() {
        service.cancelRecording()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
    }
}

@MainActor
final class InterruptionSession: IOSRecordingSession {
    let isBatch = false
    let resolution = IOSTranscriptionSession.Resolution(modelID: "test", backend: .apple, route: nil)
    var partialText = ""
    let confidence: Double? = nil
    var onPartialResult: ((String, Bool) -> Void)?
    var onError: ((Error) -> Void)?
    var onFirstInputBuffer: (() -> Void)?
    var onStartupObservation: ((StartupObservation) -> Void)?
    var onRecordingWarning: ((String) -> Void)?
    /// This double persists nothing, so it never reports a loss (#950).
    var recordingLossSummary: String? { nil }
    var inputLevelSample = CaptureInputLevelSample(levelDBFS: -160, sequence: 0)
    let safetyRecordingID: UUID? = nil
    var discards = 0
    var stops = 0
    var finish: (() async throws -> TranscriptionResult)?
    private let observer = CaptureDisruptionObserver()

    func start() async throws {
        partialText = ""
        observer.observeAudioInterruption { [weak self] in self?.onError?(iOSTranscriptionError.interrupted) }
    }
    func start(preRollBuffers: [AVAudioPCMBuffer], analyzerFallbackAllowed: Bool) async throws {
        try await start()
    }
    func stop() async throws -> TranscriptionResult {
        observer.stop()
        stops += 1
        if let finish { return try await finish() }
        return Self.result(partialText)
    }
    func cancel() { observer.stop() }
    /// This double drains nothing after cancellation, so it settles at once.
    var cancellationIsSettled: Bool { true }
    func awaitCancellationSettled() async {}
    func resetInputLevel() {}
    @discardableResult
    func discardTemporaryRecording() -> Bool {
        discards += 1
        return true
    }
    func emitPartial(_ text: String) {
        partialText = text
        onPartialResult?(text, false)
    }
    func interrupt() { Self.post(.began) }
    func endInterruption() { Self.post(.ended) }
    static func post(_ type: AVAudioSession.InterruptionType) {
        NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: nil,
                                        userInfo: [AVAudioSessionInterruptionTypeKey: type.rawValue,
                                                   AVAudioSessionInterruptionOptionKey:
                                                    AVAudioSession.InterruptionOptions.shouldResume.rawValue])
    }
    static func result(_ text: String) -> TranscriptionResult {
        TranscriptionResult(text: text, segments: [], confidence: nil, duration: 1,
                            modelIdentifier: "test", cost: nil, rawPayload: nil, debugInfo: nil)
    }
}

@MainActor
private final class InterruptionPasteboard: PolishPasteboard {
    var string: String? = "Original"
    var writes = 0
    func write(_ text: String) {
        string = text
        writes += 1
    }
}
#endif // swiftlint:disable:this file_length
