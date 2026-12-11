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

    /// Minimum free memory required before loading a Neural Engine ASR model
    /// (Parakeet / Cohere) inside the keyboard extension (96 MiB).
    static let neuralEngineModelMinimumBytes: Int = 96 * 1024 * 1024

    static var availableBytes: Int {
        #if os(iOS)
        Int(os_proc_available_memory())
        #else
        // On macOS test hosts there is no jetsam extension ceiling.
        512 * 1024 * 1024
        #endif
    }

    static var hasDirectCaptureHeadroom: Bool {
        availableBytes >= directCaptureMinimumBytes
    }

    static var hasNeuralEngineModelHeadroom: Bool {
        availableBytes >= neuralEngineModelMinimumBytes
    }
}
