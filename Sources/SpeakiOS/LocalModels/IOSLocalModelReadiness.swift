#if os(iOS)
import Combine
import Foundation
import SpeakCore
import UIKit

/// Installation checks files on disk. Preparation loads the same runtime
/// that the next recording will use. Only the iOS app links these runtimes.
public protocol IOSLocalModelPreparing: IOSLocalTranscriptionEngine {
    func prepare(_ model: LocalTranscriptionModel) async throws
    func unload() async
}

@MainActor
final class IOSLocalModelReadiness: ObservableObject {
    static let shared = IOSLocalModelReadiness()

    enum Phase: Equatable {
        case loading
        case ready
        case failed(String)
    }

    @Published private(set) var model: LocalTranscriptionModel?
    @Published private(set) var phase: Phase?
    @Published private var refused: (id: String, message: String)?
    private var engine: IOSLocalModelPreparing?
    private var loading: Task<Void, Error>?
    private var releasing: Task<Void, Never>?
    private var pendingSelection: UUID?
    private var releaseWhenIdle = false
    private var transcriptions = 0
    private var lastFailure: String?
    private var interruptedByMemoryWarning = false
    private var warning: AnyCancellable?

    init() {
        warning = NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.interruptedByMemoryWarning = true
                self?.release()
            }
    }

    func phase(for identifier: String) -> Phase? {
        if let refused, refused.id == identifier { return .failed(refused.message) }
        return model?.id == identifier ? phase : nil
    }

    /// Keep the previous preference until the new runtime has actually
    /// loaded. A later choice in another scene always wins.
    func use(
        _ candidate: LocalTranscriptionModel, settings: AppSettings,
        engine: IOSLocalTranscriptionEngine? = IOSLocalTranscriptionEngines.current
    ) async {
        guard loading == nil, settings.transcriptionLocation == .local else { return }
        let selection = UUID()
        pendingSelection = selection
        refused = nil
        let previousMode = settings.transcriptionMode
        let previousID = settings.localSelectionID
        defer { if pendingSelection == selection { pendingSelection = nil } }
        do {
            guard let engine = engine as? IOSLocalModelPreparing else {
                throw IOSLocalTranscriptionError.engineUnavailable
            }
            _ = try IOSLocalTranscriptionModels.requireReady(candidate.id, engine: engine)
            try await prepare(candidate, using: engine)
            guard pendingSelection == selection, !Task.isCancelled,
                  settings.transcriptionMode == previousMode, settings.localSelectionID == previousID,
                  engine.isInstalled(candidate) else { return }
            settings.selectDownloadedTranscriptionModel(candidate.id)
        } catch {
            guard pendingSelection == selection else { return }
            if phase(for: candidate.id) == nil {
                refused = (candidate.id, error.localizedDescription)
            }
        }
    }

    /// Settings, the keyboard and the main recorder can all request the same
    /// cold model. A single task owns the load across actor suspension points.
    func prepare(_ candidate: LocalTranscriptionModel, using runtime: IOSLocalModelPreparing) async throws {
        while let loading {
            if model?.id == candidate.id, engine === runtime { return try await loading.value }
            // Another pane began a load while this take was being recorded.
            // Finish that load before preparing the take's original model.
            _ = try? await loading.value
            try Task.checkCancellation()
        }
        if model?.id == candidate.id, engine === runtime, phase == .ready { return }
        if let model, model.id != candidate.id, IOSLocalTranscriptionModels.isInUse(model.id) {
            throw IOSLocalTranscriptionError.modelInUse(model.displayName)
        }

        refused = nil
        let old = engine
        let priorRelease = releasing
        model = candidate
        phase = .loading
        engine = runtime
        releaseWhenIdle = false
        lastFailure = nil
        interruptedByMemoryWarning = false
        IOSLocalTranscriptionModels.beginUse(candidate.id)
        let task = Task { @MainActor in
            defer {
                IOSLocalTranscriptionModels.endUse(candidate.id)
                loading = nil
            }
            await priorRelease?.value
            await old?.unload()
            do {
                try Task.checkCancellation()
                try await runtime.prepare(candidate)
                try Task.checkCancellation()
                phase = .ready
            } catch {
                await runtime.unload()
                engine = nil
                if Task.isCancelled && !interruptedByMemoryWarning {
                    model = nil
                    phase = nil
                } else {
                    phase = .failed(Self.message(for: error, model: candidate))
                }
                throw error
            }
        }
        loading = task
        try await task.value
    }

    func release() {
        pendingSelection = nil
        refused = nil
        // A settings change must not cancel a model already serving a recording.
        if transcriptions > 0 {
            releaseWhenIdle = true
            return
        }
        if let loading {
            loading.cancel()
            return
        }
        if let model, IOSLocalTranscriptionModels.isInUse(model.id) {
            releaseWhenIdle = true
            return
        }
        if let engine {
            releasing = Task { await engine.unload() }
        }
        engine = nil
        phase = nil
        model = nil
        releaseWhenIdle = false
    }

    func beganTranscription() { transcriptions += 1 }

    func finishedTranscription() {
        transcriptions -= 1
        guard transcriptions == 0, releaseWhenIdle, let current = model,
              !IOSLocalTranscriptionModels.isInUse(current.id) else { return }
        release()
        if let lastFailure {
            model = current
            phase = .failed(lastFailure)
            self.lastFailure = nil
        }
    }

    func reportFailure(_ id: String, error: Error) {
        guard let current = model, current.id == id, phase == .ready,
              !(error is CancellationError) else { return }
        releaseWhenIdle = true
        lastFailure = "\(current.displayName) couldn’t transcribe the recording (error \((error as NSError).code)). "
            + "Reload it or choose a smaller model, then retry from Recordings."
    }

    private static func message(for error: Error, model: LocalTranscriptionModel) -> String {
        if error is CancellationError {
            return "Loading stopped. Close other apps and try again, or use a smaller model."
        }
        if let reason = (error as? LocalizedError)?.errorDescription {
            return reason
        }
        return "\(model.displayName) couldn’t load. Try a smaller model or remove and download this one again."
    }
}
#endif
