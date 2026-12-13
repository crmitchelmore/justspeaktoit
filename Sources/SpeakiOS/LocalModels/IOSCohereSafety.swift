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
                return "The last Cohere operation was interrupted. Tap Load to try again, or choose Parakeet."
            case .insufficientMemory:
                return "Not enough memory for Cohere right now. Close other apps or choose Parakeet. "
                    + "Your download is still available."
            case .busy:
                return "Wait for the current transcription or polish to finish before using Cohere."
            }
        }
    }

    // A termination cannot run defer. Preserve just the fact that the process
    // left a prediction unfinished, never audio, text, filenames or device data.
    private static let marker = "ios.cohere.operationInProgress"
    private let defaults: UserDefaults?
    private let available: () -> Int
    private(set) var interrupted: Bool
    private(set) var active = false

    init(defaults: UserDefaults? = nil, available: @escaping () -> Int = {
        #if targetEnvironment(simulator)
        Int.max
        #else
        Int(os_proc_available_memory())
        #endif
    }) {
        self.defaults = defaults
        self.available = available
        interrupted = defaults?.bool(forKey: Self.marker) == true
    }

    func begin(explicit: Bool, cold: Bool) throws {
        guard !active, !IOSLocalCleanupModels.all.contains(where: { IOSLocalCleanupModels.isInUse($0.catalogueID) })
        else { throw Failure.busy }
        guard explicit || !interrupted else { throw Failure.interrupted }
        // Reserve headroom for the first prediction and decoder. The Core ML
        // files are memory mapped, so the download size is not a RAM estimate.
        let minimum = (cold ? 768 : 256) * 1_024 * 1_024
        guard available() >= minimum else { throw Failure.insufficientMemory }
        interrupted = false
        active = true
        defaults?.set(true, forKey: Self.marker)
    }

    func end() {
        active = false
        defaults?.removeObject(forKey: Self.marker)
    }

    func resetAfterRemoval() {
        guard !active else { return }
        interrupted = false
        defaults?.removeObject(forKey: Self.marker)
    }
}
#endif
