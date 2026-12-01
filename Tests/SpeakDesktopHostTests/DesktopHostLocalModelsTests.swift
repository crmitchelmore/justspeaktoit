import Foundation
import XCTest
import SpeakCore
import SpeakDesktop
import SpeakDesktopHost

// The shared on-device model workflow (downloads, readiness, recognition and
// removal ownership) driven through a fake local platform: no network, disk
// digest or speech runtime. Windows and Linux both run this code.

final class DesktopHostLocalModelsTests: XCTestCase {
    private var directory: URL!
    private var controller: DesktopHostController<FakeLocalPlatform>!
    private let tiny = DesktopLocalTranscription.model(for: "local/whisperkit/tiny", host: .linux)!

    override func setUp() async throws {
        FakeLog.shared.reset()
        FakeLocalState.shared.reset()
        FakeLocalState.shared.pinnedDigest = tiny.artifact.sha256
        DesktopHostModels.configure(streamingQualified: false, local: DesktopLocalTranscription.options(host: .linux))
        DesktopHostModels.setLocalLabels([:])
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("local-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        controller = try DesktopHostController<FakeLocalPlatform>.consented(
            directory: directory, effects: LocalEffects())
        await controller.markReadyForSelfTest()
        await controller.configureLocalModels()
    }

    override func tearDown() async throws {
        await controller.close()
        try? FileManager.default.removeItem(at: directory)
        DesktopHostModels.configure(streamingQualified: true, local: [], localLive: [])
        DesktopHostModels.setLocalLabels([:])
    }

    private func waitFor(_ description: String, _ condition: () async throws -> Bool) async throws {
        for _ in 0..<1_000 {
            if try await condition() { return }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTFail("Timed out waiting for \(description)")
    }

    private var tinyIndex: Int { DesktopLocalTranscription.models(host: .linux).firstIndex(of: tiny)! }

    private func row(_ model: WhisperCppModel) -> DesktopHostLocalModelRow? {
        FakeLocalState.shared.rows.first { $0.name == model.displayName }
    }

    private func download(_ model: WhisperCppModel) async throws {
        FakeLocalState.shared.pinnedDigest = model.artifact.sha256
        let index = DesktopLocalTranscription.models(host: .linux).firstIndex(of: model)!
        await controller.localModelAction(.download, index: index)
        try await waitFor("\(model.displayName) to download") { self.row(model)?.state == .downloaded }
    }

    private func wave(_ samples: [Int16]) throws -> URL {
        let url = directory.appendingPathComponent("\(UUID().uuidString).wav")
        let pcm = samples.withUnsafeBufferPointer { Data(buffer: $0) }
        try XCTUnwrap(PCMWaveWriter.wavData(pcm: pcm, sampleRate: 16_000)).write(to: url)
        return url
    }

    func testEveryPinnedModelIsListedAndLabelledInThePicker() throws {
        let rows = FakeLocalState.shared.rows
        XCTAssertEqual(rows.map(\.name), WhisperCppModels.all.map(\.displayName))
        XCTAssertTrue(rows.allSatisfy { $0.state == .notDownloaded && $0.detail.hasSuffix("Not downloaded") })
        XCTAssertTrue(rows.allSatisfy { $0.about.contains("pinned by SHA-256") })
        let (slots, labels) = DesktopHostModels.labelledSnapshot
        let entry = try XCTUnwrap(slots.entries.first { $0.option.id == tiny.catalogueID })
        XCTAssertTrue(entry.isLocal)
        XCTAssertEqual(
            DesktopHostModels.label(for: entry, localLabels: labels),
            "Whisper Tiny (on-device) \u{2014} download in Local models"
        )
        XCTAssertTrue(FakeLocalState.shared.status.hasPrefix("Fake runtime ready. 0 of \(rows.count)"))
    }

    func testReadinessNamesWhatIsMissing() async throws {
        FakeLocalState.shared.runtimeMissing = "No runtime in this build."
        var readiness = await controller.localReadiness(tiny.catalogueID)
        XCTAssertEqual(readiness, "No runtime in this build.")
        FakeLocalState.shared.runtimeMissing = nil
        readiness = await controller.localReadiness(tiny.catalogueID)
        XCTAssertEqual(readiness, "Whisper Tiny is not downloaded yet. Open Local models to download it.")
        readiness = await controller.localReadiness("local/whisperkit/distil-large-v3")
        XCTAssertEqual(readiness, "This on-device model is not available in this Test build.")
        try await download(tiny)
        readiness = await controller.localReadiness(tiny.catalogueID)
        XCTAssertNil(readiness)
        XCTAssertEqual(FakeLog.shared.allStatuses.last, "Whisper Tiny downloaded and verified. Choose it in tests.")
        XCTAssertEqual(DesktopHostModels.labelledSnapshot.1[tiny.catalogueID], nil, "A downloaded model has no label")
    }

    func testCancelledDownloadPausesAndResumesFromItsBytes() async throws {
        let transport = HeldTransport(pauseAfter: 8 << 20)
        FakeLocalState.shared.transport = transport
        await controller.localModelAction(.download, index: tinyIndex)
        try await waitFor("the download to stall") {
            transport.offsets == [0] && self.row(self.tiny)?.state == .downloading
        }
        await controller.localModelAction(.cancel, index: tinyIndex)
        try await waitFor("the download to pause") { self.row(self.tiny)?.state == .paused }
        XCTAssertEqual(
            FakeLog.shared.allStatuses.last, "Whisper Tiny: Download paused. Choose Resume download to continue."
        )
        XCTAssertEqual(DesktopHostModels.labelledSnapshot.1[tiny.catalogueID], "download paused")
        XCTAssertTrue(row(tiny)?.detail.hasSuffix("downloaded, paused") == true, row(tiny)?.detail ?? "")
        let ownership = await controller.ownershipForTests
        XCTAssertFalse(ownership.isDownloading(tiny.catalogueID), "A paused download gave its files back")

        transport.resume.release()
        await controller.localModelAction(.download, index: tinyIndex)
        try await waitFor("the resumed download") { self.row(self.tiny)?.state == .downloaded }
        XCTAssertEqual(transport.offsets.count, 2)
        XCTAssertGreaterThanOrEqual(transport.offsets[1], 8 << 20, "The second request resumed the kept bytes")
    }

    func testLocalRecordingNeedsNoKeyAndStoresTheCatalogueModel() async throws {
        try await download(tiny)
        let slot = try XCTUnwrap(DesktopHostModels.all.firstIndex { $0.id == tiny.catalogueID })
        await controller.toggle(
            target: nil, modelIndex: slot, deviceID: "", targetExecutablePath: nil, textOutput: FakeTextOutput()
        )
        await controller.toggle(
            target: nil, modelIndex: slot, deviceID: "", targetExecutablePath: nil, textOutput: FakeTextOutput()
        )
        let records = try await DesktopRecordingStore(directory: directory.appendingPathComponent("History"))
            .recoverInterruptedRecordings().records
        let record = try XCTUnwrap(records.first)
        XCTAssertEqual(record.modelIdentifier, tiny.catalogueID)
        XCTAssertEqual(record.result?.text, "Local words from Whisper Tiny.")
        XCTAssertEqual(DesktopHistorySearch.modelDisplayName(for: record.modelIdentifier), "Whisper Tiny (on-device)")
        XCTAssertTrue(FakeLog.shared.allStatuses.contains {
            $0.hasPrefix("Transcribing on this computer with Whisper Tiny")
        })
        let ownership = await controller.ownershipForTests
        XCTAssertFalse(ownership.isInUse(tiny.catalogueID), "A finished recording let its model go")
    }

    func testLocalLiveRecordingStreamsTheDownloadedModelWithoutAKey() async throws {
        DesktopHostModels.configure(
            streamingQualified: false, localLive: DesktopLocalStreaming.options(host: .linux)
        )
        let live = DesktopLocalStreaming.liveModelID(for: tiny)
        XCTAssertTrue(DesktopHostModels.isLocalLive(live))
        XCTAssertTrue(DesktopHostModels.isLocal(live), "A local live model needs no key")
        XCTAssertFalse(DesktopHostModels.isLive(live), "Remote live routes never see it")
        var readiness = await controller.localReadiness(live)
        XCTAssertEqual(readiness, "Whisper Tiny is not downloaded yet. Open Local models to download it.")
        try await download(tiny)
        readiness = await controller.localReadiness(live)
        XCTAssertNil(readiness)
        let slot = try XCTUnwrap(DesktopHostModels.all.firstIndex { $0.id == live })
        await controller.toggle(
            target: nil, modelIndex: slot, deviceID: "", targetExecutablePath: nil, textOutput: FakeTextOutput()
        )
        await controller.toggle(
            target: nil, modelIndex: slot, deviceID: "", targetExecutablePath: nil, textOutput: FakeTextOutput()
        )
        let records = try await DesktopRecordingStore(directory: directory.appendingPathComponent("History"))
            .recoverInterruptedRecordings().records
        let record = try XCTUnwrap(records.first)
        XCTAssertEqual(record.modelIdentifier, live)
        XCTAssertNil(record.failure)
        XCTAssertTrue(record.result?.text.contains("Local words from Whisper Tiny.") == true, record.result?.text ?? "")
        XCTAssertEqual(
            DesktopHistorySearch.modelDisplayName(for: record.modelIdentifier), "Whisper Tiny (on-device, live)"
        )
        XCTAssertEqual(FakeLocalState.shared.runtime.request?.model, tiny.catalogueID)
        let ownership = await controller.ownershipForTests
        XCTAssertFalse(ownership.isInUse(tiny.catalogueID), "A finished live recording let its model go")
    }

    func testSilenceStaysEmptyWithoutRunningTheModel() async throws {
        try await download(tiny)
        let silent = try wave([Int16](repeating: 0, count: 16_000))
        let result = try await controller.transcribeLocally(silent, model: tiny.catalogueID, language: "en")
        XCTAssertEqual(result.text, "")
        XCTAssertTrue(result.segments.isEmpty)
        XCTAssertEqual(FakeLocalState.shared.runtime.recognitions, 0)
    }

    func testRemovalWaitsForTheTranscriptionHoldingItsModel() async throws {
        try await download(tiny)
        let runtime = FakeLocalState.shared.runtime
        runtime.hold()
        let speech = try wave((0..<16_000).map { Int16(($0 % 40) * 400 - 8_000) })
        let transcribing = Task {
            try await self.controller.transcribeLocally(speech, model: self.tiny.catalogueID, language: nil)
        }
        try await waitFor("the held recognition") { runtime.recognitions == 1 }
        await controller.localModelAction(.remove, index: tinyIndex)
        XCTAssertEqual(FakeLog.shared.allStatuses.last,
                       "Whisper Tiny is in use. Remove it after the current recording finishes.")
        var ownership = await controller.ownershipForTests
        XCTAssertTrue(ownership.isInUse(tiny.catalogueID) && !ownership.isRemoving(tiny.catalogueID))

        runtime.release()
        _ = try await transcribing.value
        ownership = await controller.ownershipForTests
        XCTAssertFalse(ownership.isInUse(tiny.catalogueID))
        await controller.localModelAction(.remove, index: tinyIndex)
        try await waitFor("the removal") { self.row(self.tiny)?.state == .notDownloaded }
        XCTAssertEqual(FakeLog.shared.allStatuses.last, "Whisper Tiny removed from this computer.")
        let file = LocalModelInstaller(
            root: directory.appendingPathComponent("LocalModels"), digests: FakeLocalPlatform.localModelDigests,
            transport: HeldTransport()
        ).fileURL(for: .init(tiny))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(runtime.releasedPaths, [file.path], "The runtime freed only the removed model")
    }

    func testARuntimeThatCannotStartIsReportedAndOpenedAgainOnTheNextUse() async throws {
        try await download(tiny)
        FakeLocalState.shared.runtimeOpenFailure = "libwhisper.so.1 is damaged."
        let speech = try wave((0..<16_000).map { Int16(($0 % 40) * 400 - 8_000) })
        let failure = "The on-device speech runtime could not start: libwhisper.so.1 is damaged."
        for _ in 0..<2 {
            do {
                _ = try await controller.transcribeLocally(speech, model: tiny.catalogueID, language: nil)
                XCTFail("A runtime that could not start transcribed")
            } catch {
                XCTAssertEqual(error.localizedDescription, failure)
            }
            XCTAssertTrue(FakeLocalState.shared.status.hasPrefix(failure))
        }

        // Repaired, as by an install that finished: the next use opens it
        // without a restart, and Local models stops showing the failure.
        FakeLocalState.shared.runtimeOpenFailure = nil
        let readiness = await controller.localReadiness(tiny.catalogueID)
        XCTAssertNil(readiness, "A failed start refused every later use")
        let result = try await controller.transcribeLocally(speech, model: tiny.catalogueID, language: nil)
        XCTAssertEqual(result.text, "Local words from Whisper Tiny.")
        XCTAssertFalse(FakeLocalState.shared.status.contains("could not start"))
    }

    func testTheGPUChoiceIsSaved() async throws {
        XCTAssertTrue(FakeLocalState.shared.useGPU, "The GPU is allowed until the user turns it off")
        await controller.setLocalUseGPU(false)
        XCTAssertFalse(FakeLocalState.shared.useGPU)
        XCTAssertEqual(FakeLog.shared.allStatuses.last, "GPU preference saved.")
        let saved = try JSONSerialization.jsonObject(
            with: Data(contentsOf: directory.appendingPathComponent("settings.json"))
        ) as? [String: Any]
        XCTAssertEqual(saved?["localUseGPU"] as? Bool, false)
    }
}

extension DesktopHostLocalModelsTests {
    func testFileCommandKeepsOnDeviceAudioLocalWithARememberedRemoteBatchModel() async throws {
        try await download(tiny)
        DesktopHostModels.configure(
            streamingQualified: true, local: DesktopLocalTranscription.options(host: .linux),
            localLive: DesktopLocalStreaming.options(host: .linux)
        )
        let remote = try XCTUnwrap(DesktopTranscription.batchModels.first).id
        let file = try wave((0..<16_000).map { Int16(($0 % 40) * 400 - 8_000) })
        for model in [remote, DesktopLocalStreaming.liveModelID(for: tiny), tiny.catalogueID] {
            let slot = try XCTUnwrap(DesktopHostModels.all.firstIndex { $0.id == model })
            let selected = await controller.selectModel(slot)
            XCTAssertTrue(selected)
            if model == remote { continue }
            let result = try await controller.automationTranscribeFile(at: file)
            XCTAssertEqual(result.model, tiny.catalogueID)
            XCTAssertEqual(result.text, "Local words from Whisper Tiny.")
        }
    }

    func testLinuxBatchAndLiveChoicesSurviveRestartInFourSeparateSlots() async throws {
        DesktopHostModels.configure(
            streamingQualified: true, local: DesktopLocalTranscription.options(host: .linux),
            localLive: DesktopLocalStreaming.options(host: .linux)
        )
        let batch = try XCTUnwrap(DesktopTranscription.batchModels.first).id
        let remoteLive = try XCTUnwrap(DesktopHostModels.live.first).id
        let localLive = DesktopLocalStreaming.liveModelID(for: tiny)
        for identifier in [batch, remoteLive, tiny.catalogueID, localLive] {
            let slot = try XCTUnwrap(DesktopHostModels.all.firstIndex { $0.id == identifier })
            let saved = await controller.selectModel(slot)
            XCTAssertTrue(saved)
        }
        let preferences = await controller.preferredModelIDs()
        XCTAssertEqual(preferences.batch, batch)
        XCTAssertEqual(preferences.live, remoteLive)
        XCTAssertEqual(preferences.local, tiny.catalogueID)
        XCTAssertEqual(preferences.localLive, localLive)
        await controller.close()
        controller = try DesktopHostController<FakeLocalPlatform>.consented(
            directory: directory, effects: LocalEffects())
        let restored = await controller.preferredModelIDs()
        XCTAssertEqual(restored.batch, batch)
        XCTAssertEqual(restored.live, remoteLive)
        XCTAssertEqual(restored.local, tiny.catalogueID)
        XCTAssertEqual(restored.localLive, localLive)
        let selected = await controller.selectedIndex()
        XCTAssertEqual(DesktopHostModels.all[selected].id, localLive)
        XCTAssertTrue(DesktopHostModels.isLocal(localLive))
        XCTAssertFalse(DesktopHostModels.isLive(localLive), "The remote transport must never receive local audio")
    }
}
