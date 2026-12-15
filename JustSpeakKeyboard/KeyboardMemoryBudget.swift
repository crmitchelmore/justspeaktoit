import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Queries remaining process memory inside the keyboard extension so direct
/// capture and on-device models can degrade gracefully before jetsam kills
/// the extension.
enum KeyboardMemoryBudget {
    /// Minimum free memory required before starting WebKit + SpeechAnalyzer
    /// capture in the keyboard extension (32 MiB).
    static let directCaptureMinimumBytes: Int = 32 * 1024 * 1024

    static var availableBytes: Int {
        #if os(iOS) && !targetEnvironment(simulator)
        // Zero on a device means we cannot admit any more work.
        Int(os_proc_available_memory())
        #else
        // Simulator and macOS test hosts have no extension jetsam limit.
        // os_proc_available_memory can return zero there even at launch.
        512 * 1024 * 1024
        #endif
    }

    @MainActor
    static func waitForRecovery(
        ready: () -> Bool = { hasDirectCaptureHeadroom },
        sleep: () async -> Void = { try? await Task.sleep(for: .milliseconds(50)) }
    ) async {
        for _ in 0..<10 {
            guard !Task.isCancelled, !ready() else { return }
            await sleep()
        }
    }

    static var hasDirectCaptureHeadroom: Bool {
        availableBytes >= directCaptureMinimumBytes
    }
}
