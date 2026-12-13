#if os(iOS)
import Foundation
import SpeakCore

/// Only the app links the native inference runtime. Downloaded streaming
/// models use its prepared weights, with decoder state scoped to one take.
public protocol IOSLocalStreamingEngine: IOSLocalModelPreparing {
    func makeStream(for model: LocalTranscriptionModel) async throws -> any IOSLocalStreamingSession
}

public protocol IOSLocalStreamingSession: Sendable {
    /// Ordered, mono 16 kHz PCM in [-1, 1]. Return the entire hypothesis,
    /// or an empty string if this chunk produced no update.
    func append(_ samples: [Float]) async throws -> String
    /// Flush the decoder and return all words, including earlier utterances.
    func finish() async throws -> String
    /// Stop an unfinished run. May be invoked while an append is suspended.
    func cancel() async
}

/// Keep the model pinned through the last decoder call, including a cancelled
/// call that is still unwinding. Both capture owners acquire it here.
extension IOSLocalStreamingClient {
    @MainActor
    static func open(
        modelID: String,
        engine: IOSLocalTranscriptionEngine? = IOSLocalTranscriptionEngines.current
    ) async throws -> IOSLocalStreamingClient {
        let (model, installedEngine) = try IOSLocalTranscriptionModels.requireReady(modelID, engine: engine)
        guard model.id == FluidAudioLocalModels.parakeetEOUID, model.supportsLiveStreaming,
              let runtime = installedEngine as? IOSLocalStreamingEngine else {
            throw IOSLocalTranscriptionError.engineUnavailable
        }
        let readiness = IOSLocalModelReadiness.shared
        IOSLocalTranscriptionModels.beginUse(model.id)
        readiness.beganTranscription()
        do {
            try await readiness.prepare(model, using: runtime)
            try Task.checkCancellation()
            let session = try await runtime.makeStream(for: model)
            return IOSLocalStreamingClient(session: session) { error in
                if let error { readiness.reportFailure(model.id, error: error) }
                IOSLocalTranscriptionModels.endUse(model.id)
                readiness.finishedTranscription()
            }
        } catch {
            IOSLocalTranscriptionModels.endUse(model.id)
            readiness.finishedTranscription()
            throw error
        }
    }
}
#endif
