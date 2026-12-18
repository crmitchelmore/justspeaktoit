import SpeakCore

extension TranscriptionManager {
    // This receipt observes the configured Switching controller call only. Its
    // internal provider/backend/fallback is opaque, including injected controllers.
    static func performLiveInvocation(
        model: String, language: String?, onDiagnostic: ((TranscriptionDiagnosticReceipt) -> Void)?,
        start: () async throws -> Void
    ) async throws {
        try Task.checkCancellation()
        onDiagnostic?(.handoff(RequestDiagnosticContext(
            provenance: .observedHandoff, model: .project(model), mode: .live, language: .project(language)
        )))
        do {
            try await start()
        } catch {
            onDiagnostic?(.failure(TranscriptionDiagnostics.failure(error, stage: .request)))
            throw error
        }
    }
}
