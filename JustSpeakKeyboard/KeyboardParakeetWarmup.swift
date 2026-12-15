#if IOS_KEYBOARD_WEB_CAPTURE
import Foundation
import SpeakCore

/// Loading weights is independent of microphone ownership. A short first
/// take can use Apple's final while the next one gets a warm Parakeet.
@available(iOS 26, *)
@MainActor
final class KeyboardParakeetWarmup {
    typealias Model = KeyboardLocalDictation.Model
    private let parakeet = KeyboardParakeet.shared
    private(set) var task: Task<Void, Never>?
    private var loading: Model?
    private var generation = UUID()

    func start(_ model: Model, completion: @escaping @MainActor (KeyboardRecognition.Reason?) -> Void) {
        guard model != .apple, loading != model, !parakeet.isReady(modelID: model.identifier) else { return }
        let replacing = Model.allCases.contains {
            $0 != .apple && $0 != model && parakeet.isReady(modelID: $0.identifier)
        }
        if loading != nil || replacing { release(retireRuntime: true) }
        guard mayPrepare(model, replacing: replacing),
              let directory = KeyboardLocalDictation.directory(for: model) else { return }
        let token = UUID()
        generation = token
        loading = model
        task = Task { [weak self, parakeet] in
            await Task.yield()
            guard !Task.isCancelled else { return }
            let reason = await Self.prepare(model: model, directory: directory, runtime: parakeet)
            guard let self, self.generation == token else { return }
            self.loading = nil
            self.task = nil
            completion(reason)
        }
    }

    func isPendingOrReady(_ model: Model) -> Bool {
        loading == model || parakeet.isPreparing(modelID: model.identifier)
            || parakeet.isReady(modelID: model.identifier)
    }

    func release(retireRuntime: Bool) {
        generation = UUID()
        if retireRuntime {
            task?.cancel()
            parakeet.release()
        }
        task = nil
        loading = nil
    }

    private func mayPrepare(_ model: Model, replacing: Bool) -> Bool {
        guard KeyboardLocalDictation.isPublished(model) else { return false }
        return replacing || parakeet.isPreparing(modelID: model.identifier) || KeyboardParakeet.hasLoadHeadroom
    }

    private static func prepare(
        model: Model, directory: URL, runtime: KeyboardParakeet
    ) async -> KeyboardRecognition.Reason? {
        if runtime.isPreparing(modelID: model.identifier) {
            await runtime.waitUntilPrepared(modelID: model.identifier)
            return runtime.isReady(modelID: model.identifier) ? nil : .unavailable
        }
        do {
            try await runtime.prepare(modelID: model.identifier, directory: directory)
            return nil
        } catch KeyboardParakeetError.memory {
            return .memory
        } catch KeyboardParakeetError.busy {
            return .busy
        } catch {
            return .unavailable
        }
    }
}
#endif
