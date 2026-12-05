import Foundation
import SpeakCore
import SpeakDesktop
import SpeakDesktopHost
import XCTest

final class DesktopHostHandsFreeDeliveryTests: XCTestCase {
    private var directory: URL!
    private var controller: DesktopHostController<FakePlatform>!
    private var effects: TailEffects!
    private var index = 0

    override func setUp() async throws {
        FakeLog.shared.reset()
        DesktopHostModels.configure(streamingQualified: true)
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("delivery-\(UUID().uuidString)")
        effects = TailEffects()
        controller = try DesktopHostController.consented(
            directory: directory, effects: effects, shutdownGrace: .milliseconds(50))
        await controller.markReadyForSelfTest()
        index = try XCTUnwrap(DesktopHostModels.all.firstIndex { DesktopTranscription.provider(for: $0.id) != nil })
        let provider = try XCTUnwrap(DesktopHostModels.provider(for: DesktopHostModels.all[index].id))
        FakeLog.shared.setKey("synthetic", name: provider.apiKeyIdentifier)
        let configuration = try DesktopConfiguration(values: [
            "handsFreeDictationEnabled": AnyCodable(.bool(true)),
            "silenceDuration": AnyCodable(.double(0.5)),
            "postRecordingTailDuration": AnyCodable(.double(0))
        ])
        try await controller.saveConfiguration(configuration.entries)
    }

    override func tearDown() async throws {
        effects.targetGate.release()
        effects.transcriptionGate.release()
        effects.outputGate.release()
        await controller.close()
        try FileManager.default.removeItem(at: directory)
    }

    private func shortcut(copy: Bool = false) async {
        await controller.shortcut(.init(
            input: .press, style: .pressToToggle, recognisedAt: ProcessInfo.processInfo.systemUptime,
            target: "arming-field", targetExecutablePath: nil,
            textOutput: Task { FakeTextOutput(label: copy ? "copy" : "default") }, modelIndex: index, deviceID: ""
        ))
    }

    private func emit(_ sample: Int16, frames: Int = 1) throws {
        let capture = try XCTUnwrap(effects.capture)
        for _ in 0..<frames {
            [Int16](repeating: sample, count: 1_600).withUnsafeBufferPointer {
                capture.context.receive($0.baseAddress!, count: $0.count)
            }
        }
    }

    private func wait(_ condition: @escaping () async -> Bool) async throws {
        for _ in 0..<1_000 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        XCTFail("Delivery lifecycle condition timed out.")
        throw DesktopHostError(message: "Delivery lifecycle condition timed out.")
    }

    private func utterance() async throws {
        try emit(2_000, frames: 6)
        // Wait for the utterance sink, not just the machine's speech-start transition.
        try await wait { await self.controller.recording != nil }
        try emit(0, frames: 12)
    }

    func testEachUtteranceCapturesFreshTarget_AndRetainsItAcrossTranscription() async throws {
        await shortcut()
        effects.target = "first-field"
        effects.transcriptionGate.hold()
        try await utterance()
        try await wait { !self.effects.transcriptions.isEmpty }
        effects.target = "second-field"
        effects.transcriptionGate.release()
        try await wait { await self.controller.handsFreeState() == .armed && self.effects.outputCount == 1 }
        XCTAssertEqual(effects.outputJobs.map(\.target), ["first-field"])
        try await utterance()
        try await wait { await self.controller.handsFreeState() == .armed && self.effects.outputCount == 2 }
        XCTAssertEqual(effects.outputJobs.map(\.target), ["first-field", "second-field"])
        XCTAssertEqual(effects.targetRequestCount, 2)
    }

    func testUnconfirmedInsertion_DisarmsWithoutRetryAndRetainsTranscript() async throws {
        effects.delivery = DesktopTextOutputResult(.unconfirmedInsertion, status: "Keys sent, not confirmed.")
        await shortcut()
        try await utterance()
        try await wait { await self.controller.handsFreeState() == .off }
        let records = try await controller.store.records()
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.displayText, "Batch tail transcript")
        XCTAssertEqual(effects.outputCount, 1)
        XCTAssertEqual(effects.capture?.stopCount, 1)
        try emit(2_000, frames: 6)
        XCTAssertEqual(effects.outputCount, 1)
        XCTAssertTrue(FakeLog.shared.allStatuses.last?.contains("Check the original field") == true)
    }

    func testFailedAndRecoveryCopyDelivery_DoNotPermitAutomaticResume() {
        for disposition in [
            DesktopTextOutputResult.Disposition.failed, .cancelled, .recoveryCopy, .unconfirmedInsertion
        ] {
            XCTAssertFalse(DesktopTextOutputResult(disposition, status: "Delivered.").permitsAutomaticResume)
        }
    }

    func testFailedOutput_DisarmsAndRetainsTheCompletedTranscript() async throws {
        try await refusesResume(.failed)
    }

    func testFallbackCopy_DisarmsInsteadOfAcknowledgingRequestedInsertion() async throws {
        try await refusesResume(.recoveryCopy)
    }

    private func refusesResume(_ disposition: DesktopTextOutputResult.Disposition) async throws {
        effects.delivery = DesktopTextOutputResult(disposition, status: "Synthetic output refusal.")
        await shortcut()
        try await utterance()
        try await wait { await self.controller.handsFreeState() == .off }
        let records = try await controller.store.records()
        XCTAssertEqual(records.first?.displayText, "Batch tail transcript")
        XCTAssertEqual(effects.outputCount, 1)
    }

    func testDisarmWhileOutputPending_RejectsLateSuccessAndDoesNotRearm() async throws {
        effects.outputGate.hold()
        await shortcut()
        try await utterance()
        try await wait { self.effects.outputCount == 1 }
        await shortcut()
        effects.outputGate.release()
        try await Task.sleep(for: .milliseconds(20))
        let state = await controller.handsFreeState()
        XCTAssertEqual(state, .off)
        XCTAssertEqual(effects.outputCount, 1)
        XCTAssertEqual(effects.capture?.stopCount, 1)
        let records = try await controller.store.records()
        XCTAssertEqual(records.first?.displayText, "Batch tail transcript")
    }

    func testExplicitClipboardCopy_RearmsWithoutCapturingAField() async throws {
        effects.target = nil
        effects.delivery = DesktopTextOutputResult(.copied, status: "Copied.")
        await shortcut(copy: true)
        try await utterance()
        try await wait { await self.controller.handsFreeState() == .armed && self.effects.outputCount == 1 }
        XCTAssertEqual(effects.targetRequestCount, 0)
        XCTAssertNil(effects.outputJobs.first?.target)
    }

    func testMissingTarget_DisarmsWithoutStartingProviderOrCreatingHistory() async throws {
        effects.target = nil
        await shortcut()
        try emit(2_000, frames: 6)
        try await wait { await self.controller.handsFreeState() == .off }
        let records = try await controller.store.records()
        XCTAssertTrue(records.isEmpty)
        XCTAssertTrue(effects.transcriptions.isEmpty)
        XCTAssertEqual(effects.outputCount, 0)
    }

    func testCloseDuringTargetCapture_RejectsLateCaptureAndOutput() async throws {
        effects.targetGate.hold()
        await shortcut()
        try emit(2_000, frames: 6)
        try await wait { self.effects.targetRequestCount == 1 }
        await controller.close()
        effects.targetGate.release()
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(effects.outputCount, 0)
        XCTAssertTrue(effects.transcriptions.isEmpty)
        XCTAssertEqual(effects.capture?.stopCount, 1)
    }
}

extension DesktopHostHandsFreeDeliveryTests {
    private func profile(_ name: String, path: String, model: String, language: String) -> DictationProfile {
        DictationProfile(
            name: name, matchers: [.windowsExecutablePath(path)],
            transcriptionModelID: model, polishEnabled: false,
            languageIdentifier: language, transcriptionRouting: .remoteBatch
        )
    }

    func testEachUtteranceResolvesCurrentAppProfile_ThenRestoresAppDefaults() async throws {
        let models = DesktopHostModels.visible.filter {
            !DesktopHostModels.isLive($0.id) && DesktopTranscription.provider(for: $0.id) != nil
        }
        XCTAssertGreaterThanOrEqual(models.count, 2)
        for model in models {
            if let provider = DesktopHostModels.provider(for: model.id) {
                FakeLog.shared.setKey("synthetic", name: provider.apiKeyIdentifier)
            }
        }
        let first = #"C:\Apps\first.exe"#
        let second = #"C:\Apps\second.exe"#
        await controller.saveProfiles([
            profile("First", path: first, model: models[0].id, language: "fr"),
            profile("Second", path: second, model: models[1].id, language: "de")
        ])
        await shortcut()
        effects.executablePath = first
        try await utterance()
        try await wait { await self.controller.handsFreeState() == .armed && self.effects.outputCount == 1 }
        effects.executablePath = second
        try await utterance()
        try await wait { await self.controller.handsFreeState() == .armed && self.effects.outputCount == 2 }
        effects.executablePath = #"C:\Apps\unmatched.exe"#
        try await utterance()
        try await wait { await self.controller.handsFreeState() == .armed && self.effects.outputCount == 3 }
        XCTAssertEqual(effects.transcriptions.map(\.model), [
            models[0].id, models[1].id, DesktopHostModels.all[index].id
        ])
        XCTAssertEqual(effects.transcriptions.map(\.language), ["fr", "de", nil])
        let records = try await controller.store.records()
        XCTAssertEqual(Set(records.compactMap(\.profileName)), Set(["First", "Second"]))
        let preferences = await controller.preferredModelIDs()
        XCTAssertEqual(preferences.batch, DesktopHostModels.all[index].id)
        XCTAssertEqual(effects.contextRequestCount, 3)
    }

    func testClipboardOnlyStillResolvesFreshAppIdentity_WithoutAnInsertionTarget() async throws {
        let path = #"C:\Apps\clipboard.exe"#
        await controller.saveProfiles([
            profile("Clipboard", path: path, model: DesktopHostModels.all[index].id, language: "de")
        ])
        effects.target = nil
        effects.executablePath = path
        effects.delivery = DesktopTextOutputResult(.copied, status: "Copied.")
        await shortcut(copy: true)
        try await utterance()
        try await wait { await self.controller.handsFreeState() == .armed && self.effects.outputCount == 1 }
        XCTAssertEqual(effects.transcriptions.first?.language, "de")
        XCTAssertEqual(effects.targetRequestCount, 0)
        XCTAssertEqual(effects.contextRequestCount, 1)
        XCTAssertNil(effects.outputJobs.first?.target)
    }

    func testCapturedAppAndProfileRemainFixed_DuringTranscription() async throws {
        let first = #"C:\Apps\first.exe"#
        let second = #"C:\Apps\second.exe"#
        let model = DesktopHostModels.all[index].id
        await controller.saveProfiles([
            profile("First", path: first, model: model, language: "fr"),
            profile("Second", path: second, model: model, language: "de")
        ])
        await shortcut()
        effects.executablePath = first
        effects.transcriptionGate.hold()
        try await utterance()
        try await wait { self.effects.transcriptions.count == 1 }
        effects.executablePath = second
        effects.transcriptionGate.release()
        try await wait { await self.controller.handsFreeState() == .armed && self.effects.outputCount == 1 }
        let records = try await controller.store.records()
        XCTAssertEqual(records.first?.profileName, "First")
        XCTAssertEqual(records.first?.languageIdentifier, "fr")
        XCTAssertEqual(effects.transcriptions.first?.language, "fr")
    }

    func testUnavailableProfileRefusesRecording_WithoutProviderFallback() async throws {
        let path = #"C:\Apps\unsupported.exe"#
        await controller.saveProfiles([
            profile("Unavailable", path: path, model: "apple/local/unsupported", language: "fr")
        ])
        await shortcut()
        effects.executablePath = path
        try emit(2_000, frames: 6)
        try await wait { await self.controller.handsFreeState() == .off }
        let records = try await controller.store.records()
        XCTAssertTrue(records.isEmpty)
        XCTAssertTrue(effects.transcriptions.isEmpty)
        XCTAssertEqual(effects.outputCount, 0)
        XCTAssertTrue(FakeLog.shared.allStatuses.last?.contains("not available") == true)
    }

    func testDifferentRateProfileDisarms_BeforeRelabelingDetectorPCM() async throws {
        let route = try XCTUnwrap(DesktopHostModels.live.first {
            DesktopLiveTranscription.route(forID: $0.id)?.sampleRate != PCMRecordingFile.sampleRate
        })
        let path = #"C:\Apps\rate.exe"#
        await controller.saveProfiles([DictationProfile(
            name: "Different rate", matchers: [.windowsExecutablePath(path)],
            transcriptionModelID: route.id, transcriptionRouting: .remoteStreaming
        )])
        await shortcut()
        effects.executablePath = path
        try emit(2_000, frames: 6)
        try await wait { await self.controller.handsFreeState() == .off }
        let records = try await controller.store.records()
        XCTAssertTrue(records.isEmpty)
        XCTAssertTrue(effects.transcriptions.isEmpty)
        XCTAssertEqual(effects.live.frameCount, 0)
        XCTAssertTrue(FakeLog.shared.allStatuses.last?.contains("arm a new detector") == true)
    }

    func testRecordingKeepsItsProviderConfiguration_WhenCurrentSettingsChange() async throws {
        let original = try DesktopConfiguration(values: [
            "handsFreeDictationEnabled": AnyCodable(.bool(true)),
            "silenceDuration": AnyCodable(.double(0.5)),
            "postRecordingTailDuration": AnyCodable(.double(0)),
            "transcriptionKeywords": AnyCodable(.string("original"))
        ])
        await controller.replaceConfigurationForSnapshotTest(original, endpoint: "https://original.example")
        await shortcut()
        try emit(2_000, frames: 6)
        try await wait { await self.controller.recording != nil }
        let current = await controller.recording
        let active = try XCTUnwrap(current)
        var values = original.values
        values["transcriptionKeywords"] = AnyCodable(.string("changed"))
        let changed = try DesktopConfiguration(values: values)
        await controller.replaceConfigurationForSnapshotTest(changed, endpoint: "https://changed.example")
        XCTAssertEqual(active.options.configuration?.liveOptions.keywords, ["original"])
        XCTAssertEqual(active.options.azureEndpoint, "https://original.example")
        try emit(0, frames: 12)
        try await wait { await self.controller.handsFreeState() == .armed && self.effects.outputCount == 1 }
        XCTAssertEqual(effects.transcriptions.first?.azureEndpoint, "https://original.example")
    }

    func testProfilePolishChoicesRemainRecordBound_WithoutMutatingAppDefaults() async throws {
        let path = #"C:\Apps\polish.exe"#
        await controller.saveProfiles([DictationProfile(
            name: "Polish", matchers: [.windowsExecutablePath(path)],
            transcriptionModelID: DesktopHostModels.all[index].id,
            polishEnabled: true, polishPrompt: "Profile instruction", polishOutputLanguage: "de",
            transcriptionRouting: .remoteBatch
        )])
        await shortcut()
        effects.executablePath = path
        try emit(2_000, frames: 6)
        try await wait { await self.controller.recording != nil }
        let current = await controller.recording
        let active = try XCTUnwrap(current)
        XCTAssertEqual(active.profile.postProcessing.mode, .remote)
        XCTAssertEqual(active.profile.postProcessing.customPrompt, "Profile instruction")
        XCTAssertEqual(active.profile.postProcessing.outputLanguage, "de")
        let appOptions = await controller.settings.postProcessing
        XCTAssertNotEqual(appOptions?.customPrompt, "Profile instruction")
        await shortcut()
        XCTAssertTrue(effects.transcriptions.isEmpty)
    }

    func testDelayedContextKeepsItsCapturedApp_DespiteLaterFocusChanges() async throws {
        let first = #"C:\Apps\first.exe"#
        let second = #"C:\Apps\second.exe"#
        let model = DesktopHostModels.all[index].id
        await controller.saveProfiles([
            profile("First", path: first, model: model, language: "fr"),
            profile("Second", path: second, model: model, language: "de")
        ])
        await shortcut()
        effects.executablePath = first
        effects.targetGate.hold()
        try emit(2_000, frames: 6)
        try await wait { self.effects.contextRequestCount == 1 }
        effects.executablePath = second
        effects.targetGate.release()
        try await wait { await self.controller.recording != nil }
        let current = await controller.recording
        XCTAssertEqual(current?.profile.profileName, "First")
        XCTAssertEqual(current?.profile.language, "fr")
        try emit(0, frames: 12)
        try await wait { await self.controller.handsFreeState() == .armed && self.effects.outputCount == 1 }
        XCTAssertEqual(effects.transcriptions.first?.language, "fr")
    }
}

private extension DesktopHostController where Platform == FakePlatform {
    func replaceConfigurationForSnapshotTest(_ configuration: DesktopConfiguration, endpoint: String) {
        settings.configuration = configuration
        settings.azureSpeechResourceEndpoint = endpoint
    }
}
