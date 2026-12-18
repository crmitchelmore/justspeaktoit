#if os(iOS)
import Foundation
import SpeakCore

/// One run owns feedback from the prepared recording route through a successful drain.
/// The task-local follows the startup operation, including a borrowed keyboard engine.
@MainActor
final class IOSRecordingCues {
    @TaskLocal static var current: IOSRecordingCues?
    static let store = CustomRecordingSoundStore.applicationSupport(appFolder: ReleaseTrain.current.supportDirectory)
    private static let player = RecordingSoundPlayer(customSounds: store)
    private static weak var owner: IOSRecordingCues?
    private static weak var detector: HandsFreeDetectorCapture?
    private let start: @MainActor () async throws -> Void
    private let stop: @MainActor () -> Void
    private var prepared = false
    private var observedInput = false
    private var cancelled = false

    init(start: @escaping @MainActor () async throws -> Void, stop: @escaping @MainActor () -> Void) {
        self.start = start
        self.stop = stop
    }

    static func begin(settings: AppSettings, handsFree: Bool) -> IOSRecordingCues {
        // Never let a preview or the preceding stop leak into a rapid restart.
        owner?.cancel()
        player.stopAll()
        let enabled = settings.recordingSoundsEnabled && !handsFree
        let volume = Float(settings.recordingSoundVolume)
        let profile = settings.recordingSoundProfile
        let run = IOSRecordingCues {
            guard enabled else { return }
            player.profile = profile
            player.preload()
            try await player.playBeforeCapture(volume: volume)
        } stop: {
            guard enabled, settings.recordingSoundsEnabled else { return }
            player.play(.stop, volume: volume)
        }
        owner = run
        return run
    }

    static func preview(_ sound: RecordingFeedbackSound, settings: AppSettings) -> Bool {
        guard owner == nil, detector?.hasEngine != true else { return false }
        player.stopAll()
        player.profile = settings.recordingSoundProfile
        player.play(sound, volume: Float(settings.recordingSoundVolume))
        return true
    }

    static func prepareDetector(_ detector: HandsFreeDetectorCapture) {
        player.stopAll()
        self.detector = detector
    }

    func beforeInput() async throws {
        try Task.checkCancellation()
        guard !cancelled else { throw CancellationError() }
        guard !prepared else { return }
        try await start()
        try Task.checkCancellation()
        guard !cancelled else { throw CancellationError() }
        prepared = true
    }

    func noteInput() { observedInput = prepared }

    func cancel() {
        cancelled = true
        if Self.owner === self {
            Self.player.stopAll()
            Self.owner = nil
        }
    }

    func finish() {
        defer {
            cancelled = true
            if Self.owner === self { Self.owner = nil }
        }
        guard !cancelled, observedInput, !Task.isCancelled else { return }
        stop()
    }
}
#endif
