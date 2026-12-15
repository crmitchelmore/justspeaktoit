import Foundation
import SpeakCore
import SpeakiOSLib

/// Dispatches downloaded local transcription models on iOS to the runtime that
/// owns their `LocalTranscriptionEngine` (WhisperKit or FluidAudio).
final class CompositeIOSLocalTranscriptionEngine: IOSLocalStreamingEngine, @unchecked Sendable {
    private let whisperKit: IOSLocalModelPreparing
    private let fluidAudio: IOSLocalModelPreparing
    private let streaming = ParakeetStreamingEngine()

    init(
        whisperKit: IOSLocalModelPreparing = WhisperKitLocalTranscriptionEngine(),
        fluidAudio: IOSLocalModelPreparing = FluidAudioLocalTranscriptionEngine()
    ) {
        self.whisperKit = whisperKit
        self.fluidAudio = fluidAudio
    }

    private func engine(for model: LocalTranscriptionModel) -> IOSLocalModelPreparing {
        if model.id == FluidAudioLocalModels.parakeetEOUID { return streaming }
        switch model.engine {
        case .fluidAudio:
            return fluidAudio
        default:
            return whisperKit
        }
    }

    func isInstalled(_ model: LocalTranscriptionModel) -> Bool {
        engine(for: model).isInstalled(model)
    }

    func installedSizeBytes(_ model: LocalTranscriptionModel) -> Int64? {
        engine(for: model).installedSizeBytes(model)
    }

    func isRecommendedOnThisDevice(_ model: LocalTranscriptionModel) -> Bool {
        engine(for: model).isRecommendedOnThisDevice(model)
    }

    func install(_ model: LocalTranscriptionModel, progress: @escaping @Sendable (Double) -> Void) async throws {
        try await engine(for: model).install(model, progress: progress)
        #if IOS_KEYBOARD_WEB_CAPTURE
        if #available(iOS 26, *) { await KeyboardModelPublisher.shared.refresh() }
        #endif
    }

    func prepare(_ model: LocalTranscriptionModel) async throws {
        try await engine(for: model).prepare(model)
    }

    func unload() async {
        await whisperKit.unload()
        await fluidAudio.unload()
        await streaming.unload()
    }

    func makeStream(for model: LocalTranscriptionModel) async throws -> any IOSLocalStreamingSession {
        try await streaming.makeStream(for: model)
    }

    func remove(_ model: LocalTranscriptionModel) throws {
        try engine(for: model).remove(model)
        #if IOS_KEYBOARD_WEB_CAPTURE
        KeyboardModelPublisher.invalidate(model)
        #endif
    }

    func transcribe(fileAt url: URL, model: LocalTranscriptionModel, language: String?) async throws -> String {
        try await engine(for: model).transcribe(fileAt: url, model: model, language: language)
    }
}
