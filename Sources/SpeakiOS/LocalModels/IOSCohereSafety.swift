#if os(iOS)
import Darwin
import Foundation
import SpeakCore

/// A snapshot of the app's remaining memory allowance is more useful than
/// total device RAM. It cannot guarantee that a Core ML load will succeed.
@MainActor
final class IOSCohereSafety {
    enum Failure: LocalizedError {
        case interrupted, insufficientMemory, busy

        var errorDescription: String? {
            switch self {
            case .interrupted:
                return "Cohere was interrupted. Tap Retry loading or choose Parakeet."
            case .insufficientMemory:
                return "Not enough memory for Cohere right now. Close other apps or choose Parakeet. "
                    + "Your download is still available."
            case .busy:
                return "Wait for the current model to finish loading, transcribing or polishing."
            }
        }
    }

    // A termination cannot run defer. Preserve just the fact that the process
    // left a prediction unfinished, never audio, text, filenames or device data.
    // Keep the original 2B key so an interrupted load survives an upgrade.
    private static func marker(for modelID: String) -> String {
        modelID == FluidAudioLocalModels.cohereTranscribeNanoID
            ? "ios.cohere.nano.operationInProgress" : "ios.cohere.operationInProgress"
    }

    private let defaults: UserDefaults?
    private let available: () -> Int
    private var activeMarker: String?
    var active: Bool { activeMarker != nil }

    init(defaults: UserDefaults? = nil, available: @escaping () -> Int = {
        #if targetEnvironment(simulator)
        Int.max
        #else
        Int(os_proc_available_memory())
        #endif
    }) {
        self.defaults = defaults
        self.available = available
    }

    func interrupted(_ modelID: String) -> Bool {
        guard FluidAudioLocalModels.isCohere(modelID) else { return false }
        let marker = Self.marker(for: modelID)
        return marker != activeMarker && defaults?.bool(forKey: marker) == true
    }

    func begin(_ modelID: String, explicit: Bool, cold: Bool) throws {
        guard !active, !IOSLocalCleanupModels.all.contains(where: { IOSLocalCleanupModels.isInUse($0.catalogueID) })
        else { throw Failure.busy }
        guard explicit || !interrupted(modelID) else { throw Failure.interrupted }
        // Reserve headroom for the first prediction and decoder. The Core ML
        // files are memory mapped, so the download size is not a RAM estimate.
        let coldHeadroomMB = modelID == FluidAudioLocalModels.cohereTranscribeNanoID ? 512 : 768
        let minimum = (cold ? coldHeadroomMB : 256) * 1_024 * 1_024
        guard available() >= minimum else { throw Failure.insufficientMemory }
        let marker = Self.marker(for: modelID)
        activeMarker = marker
        defaults?.set(true, forKey: marker)
    }

    func end() {
        guard let activeMarker else { return }
        defaults?.removeObject(forKey: activeMarker)
        self.activeMarker = nil
    }

    func resetAfterRemoval(_ modelID: String) {
        let marker = Self.marker(for: modelID)
        guard marker != activeMarker else { return }
        defaults?.removeObject(forKey: marker)
    }
}
#endif
