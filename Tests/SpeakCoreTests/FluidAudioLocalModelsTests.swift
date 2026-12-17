import SpeakCore
import XCTest

final class FluidAudioLocalModelsTests: XCTestCase {
    func testParakeetRealtime_hasAnIndependentLocalStreamingIdentity() {
        let realtime = FluidAudioLocalModels.parakeetEOU
        XCTAssertTrue(realtime.supportsLiveStreaming)
        XCTAssertEqual(ModelCatalog.iOSStreamingDownloads.map(\.id), [realtime.id])
        XCTAssertFalse(ModelCatalog.iOSLocalTranscription.contains { $0.id == realtime.id })
        XCTAssertEqual(ModelCatalog.iOSTranscriptionDisplayName(for: realtime.id, isBatch: false), realtime.displayName)
        XCTAssertEqual(ModelCredentialResolver.requirement(for: realtime.id, purpose: .liveTranscription), .notRequired)
        XCTAssertEqual(LiveTranscriptionPlacement(modelID: realtime.id), .onDevice)
        XCTAssertEqual(CaptureParameterResolution.model(from: realtime.id), realtime.id)
        XCTAssertFalse(CaptureParameterResolution.requiresBatchMode(realtime.id))
        XCTAssertTrue(ModelRouting.family(for: realtime.id).isDownloadedLocal)
        XCTAssertNil(LiveTranscriptionRouting.route(for: realtime.id))
    }

    func testParakeetModels_appearInIOSAndMacOSCatalogues() {
        let iOSIDs = Set(ModelCatalog.iOSLocalTranscription.map(\.id))
        XCTAssertTrue(iOSIDs.contains(FluidAudioLocalModels.parakeetTDTv2ID))
        XCTAssertTrue(iOSIDs.contains(FluidAudioLocalModels.parakeetTDTv3ID))

        let macSupport = LocalModelHostSupport.macOS(channel: .direct, isAppleSilicon: true)
        let macIDs = Set(macSupport.executableModels(in: ModelCatalog.localTranscription).map(\.id))
        XCTAssertTrue(macIDs.contains(FluidAudioLocalModels.parakeetTDTv2ID))
        XCTAssertTrue(macIDs.contains(FluidAudioLocalModels.parakeetTDTv3ID))
    }

    func testParakeetModels_useTheDesktopDecoderWithoutExposingCoreMLOrRealtime() {
        for host in [LocalModelHostSupport.windows, .linux] {
            for model in [FluidAudioLocalModels.parakeetTDTv2, FluidAudioLocalModels.parakeetTDTv3] {
                XCTAssertEqual(host.preferredBackend(for: model), .whisperCppGGML)
            }
            XCTAssertFalse(host.canExecute(.fluidAudioCoreML))
            XCTAssertFalse(host.canExecute(model: FluidAudioLocalModels.parakeetEOU))
        }
    }

    func testModelRouting_classifiesFluidAudioAsDownloadedLocal() {
        XCTAssertEqual(
            ModelRouting.family(for: FluidAudioLocalModels.parakeetTDTv2ID),
            .downloadedLocal(engine: .fluidAudio)
        )
        XCTAssertEqual(
            FluidAudioLocalModels.kind(for: FluidAudioLocalModels.parakeetTDTv2ID),
            .parakeetTDTv2
        )
        XCTAssertEqual(
            FluidAudioLocalModels.kind(for: FluidAudioLocalModels.parakeetTDTv3ID),
            .parakeetTDTv3
        )
        XCTAssertEqual(
            FluidAudioLocalModels.kind(for: FluidAudioLocalModels.cohereTranscribeID),
            .cohereTranscribe
        )
    }

    func testCohereNano_hasIndependentBatchOnlyIOSIdentity() {
        let identifier = FluidAudioLocalModels.cohereTranscribeNanoID
        XCTAssertNotEqual(identifier, FluidAudioLocalModels.cohereTranscribeID)
        XCTAssertTrue(FluidAudioLocalModels.isCohere(identifier))
        XCTAssertTrue(FluidAudioLocalModels.isCohere(FluidAudioLocalModels.cohereTranscribeID))
        XCTAssertFalse(FluidAudioLocalModels.isCohere(FluidAudioLocalModels.parakeetTDTv2ID))
        XCTAssertFalse(ModelCatalog.iOSStreamingDownloads.contains { $0.id == identifier })
        #if os(iOS)
        let nano = FluidAudioLocalModels.cohereTranscribeNano
        XCTAssertTrue(ModelCatalog.iOSLocalTranscription.contains(nano))
        XCTAssertEqual(FluidAudioLocalModels.kind(for: identifier), .cohereTranscribeNano)
        XCTAssertNotEqual(nano.modelName, FluidAudioLocalModels.cohereTranscribe.modelName)
        XCTAssertLessThan(nano.approximateSizeMB, FluidAudioLocalModels.cohereTranscribe.approximateSizeMB)
        XCTAssertFalse(nano.supportsLiveStreaming)
        XCTAssertTrue(CaptureParameterResolution.requiresBatchMode(identifier))
        #else
        XCTAssertNil(FluidAudioLocalModels.kind(for: identifier))
        XCTAssertFalse(ModelCatalog.localTranscription.contains { $0.id == identifier })
        #endif
    }

    func testCohereLanguageDetection_keepsSupportedLocalesAndLetsNanoDetectTheRest() {
        XCTAssertEqual(FluidAudioLocalModels.supportedCohereLanguageCode(for: " FR-ca "), "fr")
        XCTAssertEqual(FluidAudioLocalModels.supportedCohereLanguageCode(for: "zh_Hans"), "zh")
        for value in [nil, "", "auto", "sv-SE"] {
            XCTAssertNil(FluidAudioLocalModels.supportedCohereLanguageCode(for: value))
            XCTAssertEqual(FluidAudioLocalModels.resolvedCohereLanguageCode(for: value), "en")
        }
    }

    func testCohereTranscribe_appearsInIOSAndMacOSCataloguesAndResolvesLanguages() {
        let iOSIDs = Set(ModelCatalog.iOSLocalTranscription.map(\.id))
        XCTAssertTrue(iOSIDs.contains(FluidAudioLocalModels.cohereTranscribeID))

        let macSupport = LocalModelHostSupport.macOS(channel: .direct, isAppleSilicon: true)
        let macIDs = Set(macSupport.executableModels(in: ModelCatalog.localTranscription).map(\.id))
        XCTAssertTrue(macIDs.contains(FluidAudioLocalModels.cohereTranscribeID))

        XCTAssertEqual(FluidAudioLocalModels.resolvedCohereLanguageCode(for: "fr-CA"), "fr")
        XCTAssertEqual(FluidAudioLocalModels.resolvedCohereLanguageCode(for: "zh_Hans"), "zh")
        XCTAssertEqual(FluidAudioLocalModels.resolvedCohereLanguageCode(for: "sv-SE"), "en")
        XCTAssertEqual(FluidAudioLocalModels.resolvedCohereLanguageCode(for: nil), "en")
    }
}
