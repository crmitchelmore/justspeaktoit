import SpeakCore
import SpeakDesktop

/// Actor-confined by the desktop host. A file can hold the native Whisper lock for minutes,
/// while a live client can buffer only three windows. Check both directions before using it.
final class DesktopLocalFileAdmission {
    final class LiveUse {
        var preparing = true
        weak var session: DesktopLiveSession?

        var active: Bool {
            if preparing { return true }
            guard let session else { return false }
            switch session.snapshot().phase {
            case .idle, .recording, .finishing: return true
            case .finished, .cancelled, .failed: return false
            }
        }
    }

    private var liveUses: [LiveUse] = []
    private var files = 0

    func beginFile() throws {
        liveUses.removeAll { !$0.active }
        guard liveUses.isEmpty else {
            throw AutomationError(
                code: .transcriptionFailed, message: "Finish live on-device dictation before transcribing a local file."
            )
        }
        files += 1
    }

    func endFile() { files -= 1 }

    func requireLiveAvailable() throws {
        guard files == 0 else {
            throw AutomationError(
                code: .transcriptionFailed,
                message: "Wait for local file transcription to finish before starting live dictation."
            )
        }
    }

    func beginLive() throws -> LiveUse {
        try requireLiveAvailable()
        liveUses.removeAll { !$0.active }
        let use = LiveUse()
        liveUses.append(use)
        return use
    }
}
