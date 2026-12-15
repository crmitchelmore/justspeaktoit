#if os(iOS)
import Foundation
import SpeakCore
import XCTest
@testable import SpeakiOSLib

@MainActor
final class IOSLocalModelReadinessTests: XCTestCase {
    private actor Loader {
        private(set) var events: [String] = []
        var resume: CheckedContinuation<Void, Never>?

        func load(_ id: String, fail: Bool) async throws {
            events.append(id)
            await withCheckedContinuation { resume = $0 }
            if fail { throw IOSLocalTranscriptionError.notDownloaded("Cohere") }
        }

        func release() {
            resume?.resume()
            resume = nil
        }

        func unload() { events.append("unload") }
    }

    private final class Engine: IOSLocalModelPreparing, @unchecked Sendable {
        let loader = Loader()
        let fail: Bool
        init(fail: Bool = false) { self.fail = fail }
        func isInstalled(_ model: LocalTranscriptionModel) -> Bool { true }
        func installedSizeBytes(_ model: LocalTranscriptionModel) -> Int64? { nil }
        func isRecommendedOnThisDevice(_ model: LocalTranscriptionModel) -> Bool { true }
        func install(_ model: LocalTranscriptionModel, progress: @escaping @Sendable (Double) -> Void) async throws {}
        func remove(_ model: LocalTranscriptionModel) throws {}
        func prepare(_ model: LocalTranscriptionModel) async throws { try await loader.load(model.id, fail: fail) }
        func unload() async { await loader.unload() }
        func transcribe(fileAt url: URL, model: LocalTranscriptionModel, language: String?) async throws -> String {
            "Local words"
        }
    }

    private let cohere = FluidAudioLocalModels.cohereTranscribe
    private let nano = FluidAudioLocalModels.cohereTranscribeNano
    private let other = FluidAudioLocalModels.parakeetTDTv3
    private let suite = "IOSLocalModelReadinessTests.\(UUID().uuidString)"
    private var settings: AppSettings!
    private var readiness: IOSLocalModelReadiness!

    override func setUp() async throws {
        try await super.setUp()
        readiness = IOSLocalModelReadiness(safety: IOSCohereSafety(available: { .max }))
        settings = AppSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)), loadsSecureStorage: false)
        settings.selectLocalTranscriptionMode(.streaming)
    }

    override func tearDown() async throws {
        readiness.release()
        settings = nil
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try await super.tearDown()
    }

    private func waitForStart(_ engine: Engine) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while await engine.loader.resume == nil {
            if ContinuousClock.now > deadline { throw URLError(.timedOut) }
            await Task.yield()
        }
    }

    func testInterruptedCohereRun_requiresExplicitRetryAndDoesNotTouchOtherModels() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let terminated = IOSCohereSafety(defaults: defaults, available: { .max })
        try terminated.begin(cohere.id, explicit: true, cold: true)
        let afterRelaunch = IOSCohereSafety(defaults: defaults, available: { .max })
        XCTAssertTrue(afterRelaunch.interrupted(cohere.id))
        XCTAssertThrowsError(try afterRelaunch.begin(cohere.id, explicit: false, cold: true))
        try afterRelaunch.begin(cohere.id, explicit: true, cold: true)
        XCTAssertThrowsError(try afterRelaunch.begin(cohere.id, explicit: false, cold: false))
        afterRelaunch.end()
        XCTAssertFalse(IOSCohereSafety(defaults: defaults).interrupted(cohere.id))
    }

    func testInterruptedNano_doesNotBlockOrGetResetBy2B() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let terminated = IOSCohereSafety(defaults: defaults, available: { .max })
        try terminated.begin(nano.id, explicit: true, cold: true)
        XCTAssertFalse(terminated.interrupted(nano.id))
        let safety = IOSCohereSafety(defaults: defaults, available: { .max })
        XCTAssertTrue(safety.interrupted(nano.id))
        XCTAssertFalse(safety.interrupted(cohere.id))
        try safety.begin(cohere.id, explicit: false, cold: true)
        safety.end()
        safety.resetAfterRemoval(cohere.id)
        XCTAssertThrowsError(try safety.begin(nano.id, explicit: false, cold: true))
        safety.resetAfterRemoval(nano.id)
        XCTAssertFalse(safety.interrupted(nano.id))
    }

    func testNano_hasLowerColdMemoryRequirementAndIsReleasedBeforePolish() async throws {
        let safety = IOSCohereSafety(available: { 600 * 1_024 * 1_024 })
        XCTAssertThrowsError(try safety.begin(cohere.id, explicit: true, cold: true))
        let state = IOSLocalModelReadiness(safety: safety)
        let engine = Engine()
        let use = Task { await state.use(nano, settings: settings, engine: engine) }
        try await waitForStart(engine)
        XCTAssertTrue(safety.active)
        await engine.loader.release()
        await use.value
        XCTAssertFalse(safety.active)
        XCTAssertEqual(settings.transcriptionMode, .batch)
        XCTAssertEqual(settings.selectedRecoveryModel(), nano.id)
        try await state.makeRoomForPolish()
        let events = await engine.loader.events
        XCTAssertEqual(events, [nano.id, "unload"])
        XCTAssertNil(state.phase)
    }

    func testLowMemory_refusesCohereBeforeLoadingOrChangingTheSelection() async {
        let safety = IOSCohereSafety(available: { 64 * 1_024 * 1_024 })
        let state = IOSLocalModelReadiness(safety: safety)
        let engine = Engine()
        await state.use(cohere, settings: settings, engine: engine)
        guard case let .failed(reason) = state.phase else { return XCTFail("Missing memory warning") }
        XCTAssertTrue(reason.contains("memory"))
        XCTAssertEqual(settings.transcriptionMode, .streaming)
        let events = await engine.loader.events
        XCTAssertFalse(events.contains(cohere.id))
        XCTAssertFalse(safety.active)
    }

    func testSwitchingFromCohere_blocksPolishUntilTheSwitchFinishes() async throws {
        let engine = Engine()
        let load = Task { await readiness.use(cohere, settings: settings, engine: engine) }
        try await waitForStart(engine)
        await engine.loader.release()
        await load.value

        let change = Task { await readiness.use(other, settings: settings, engine: engine) }
        try await waitForStart(engine)
        do {
            try await readiness.makeRoomForPolish()
            XCTFail("Polish must wait for the model switch")
        } catch IOSCohereSafety.Failure.busy {
            XCTAssertEqual(readiness.phase(for: other.id), .loading)
        }
        await engine.loader.release()
        await change.value
        try await readiness.makeRoomForPolish()
        XCTAssertEqual(readiness.phase(for: other.id), .ready)
    }

    func testPolish_releasesCohereBeforeLoadingAnotherLargeModel() async throws {
        let engine = Engine()
        let use = Task { await readiness.use(cohere, settings: settings, engine: engine) }
        try await waitForStart(engine)
        await engine.loader.release()
        await use.value
        try await readiness.makeRoomForPolish()
        let events = await engine.loader.events
        XCTAssertEqual(events, [cohere.id, "unload"])
        XCTAssertNil(readiness.phase)
        XCTAssertEqual(settings.selectedRecoveryModel(), cohere.id)
    }

    func testUseOnlyChangesSelectionWhenReadyAndSharesTheColdLoad() async throws {
        let engine = Engine()
        let use = Task { await readiness.use(cohere, settings: settings, engine: engine) }
        try await waitForStart(engine)
        XCTAssertEqual(readiness.phase(for: cohere.id), .loading)
        XCTAssertEqual(settings.transcriptionMode, .streaming)
        XCTAssertTrue(IOSLocalTranscriptionModels.isInUse(cohere.id))
        let anotherScene = Task { try await readiness.prepare(cohere, using: engine) }
        await Task.yield()
        await engine.loader.release()
        await use.value
        try await anotherScene.value
        XCTAssertEqual(settings.batchTranscriptionModel, cohere.id)
        XCTAssertEqual(settings.transcriptionMode, .batch)
        XCTAssertEqual(settings.selectedRecoveryModel(), cohere.id)
        XCTAssertEqual(readiness.phase(for: cohere.id), .ready)
        XCTAssertFalse(IOSLocalTranscriptionModels.isInUse(cohere.id))
        let events = await engine.loader.events
        XCTAssertEqual(events, [cohere.id])
    }

    func testStopWaitsForOtherPaneThenLoadsTheRecordedModelsSnapshot() async throws {
        let engine = Engine()
        settings.selectDownloadedTranscriptionModel(other.id)
        let use = Task { await readiness.use(cohere, settings: settings, engine: engine) }
        try await waitForStart(engine)
        let stop = Task { try await readiness.prepare(other, using: engine) }
        await Task.yield()
        await engine.loader.release()
        await use.value
        try await waitForStart(engine)
        await engine.loader.release()
        try await stop.value
        let events = await engine.loader.events
        XCTAssertEqual(events, [cohere.id, "unload", other.id])
        XCTAssertEqual(settings.batchTranscriptionModel, cohere.id)
        XCTAssertEqual(readiness.phase(for: other.id), .ready)
    }

    func testFailureKeepsSelectionAndAllowsRetryWithoutDownloading() async throws {
        let engine = Engine(fail: true)
        let previous = settings.selectedModel
        let use = Task { await readiness.use(cohere, settings: settings, engine: engine) }
        try await waitForStart(engine)
        await engine.loader.release()
        await use.value
        guard case .failed = readiness.phase(for: cohere.id) else { return XCTFail("No load error") }
        XCTAssertEqual(settings.selectedModel, previous)
        XCTAssertEqual(settings.transcriptionMode, .streaming)
        let retry = Engine()
        let next = Task { await readiness.use(cohere, settings: settings, engine: retry) }
        try await waitForStart(retry)
        await retry.loader.release()
        await next.value
        XCTAssertEqual(readiness.phase(for: cohere.id), .ready)
    }

    func testSwitchingToRemoteWhileLoadingCannotBeUndoneByALateCompletion() async throws {
        let engine = Engine()
        let use = Task { await readiness.use(cohere, settings: settings, engine: engine) }
        try await waitForStart(engine)
        readiness.release()
        settings.selectTranscriptionLocation(.remote)
        await engine.loader.release()
        await use.value
        XCTAssertEqual(settings.transcriptionLocation, .remote)
        XCTAssertNotEqual(readiness.phase(for: cohere.id), .ready)
        XCTAssertFalse(IOSLocalTranscriptionModels.isInUse(cohere.id))
    }

    func testSwitchEvictsPreviousModelAndMemoryPressureDefersUntilIdle() async throws {
        let engine = Engine()
        for candidate in [cohere, other] {
            let use = Task { await readiness.use(candidate, settings: settings, engine: engine) }
            try await waitForStart(engine)
            await engine.loader.release()
            await use.value
        }
        let events = await engine.loader.events
        XCTAssertEqual(events, [cohere.id, "unload", other.id])
        XCTAssertNil(readiness.phase(for: cohere.id))
        IOSLocalTranscriptionModels.beginUse(other.id)
        readiness.beganTranscription()
        readiness.release()
        XCTAssertEqual(readiness.phase(for: other.id), .ready)
        IOSLocalTranscriptionModels.endUse(other.id)
        readiness.finishedTranscription()
        XCTAssertNil(readiness.phase(for: other.id))
    }
}
#endif
