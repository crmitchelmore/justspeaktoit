import SpeakCore

/// A plain value type that captures the current capture-health state for HUD display.
/// Owned by `HUDManager` and updated by `MainManager` on event-driven triggers.
struct CaptureHealthSnapshot: Equatable {
    enum MicrophonePermission: Equatable {
        case granted
        case denied
        case notDetermined

        var isGranted: Bool { self == .granted }
    }

    var microphonePermission: MicrophonePermission
    /// `true` when CoreAudio reports zero input devices with usable channels — e.g. a Mac Mini with no mic attached.
    var noInputDevicesAvailable: Bool
    /// Resolved microphone preference, not a measurement of the live audio route.
    var inputDeviceName: String
    var providerLabel: String
    var latencyTier: LatencyTier
    var initialInput: ObservedMicrophone?

    var inputLabel: String {
        if noInputDevicesAvailable { return "No microphone connected" }
        return initialInput?.caption ?? "Preferred: \(inputDeviceName)"
    }

    var inputHelp: String {
        if noInputDevicesAvailable { return "No microphone connected. Connect a microphone to record." }
        return initialInput?.caption
            ?? "Preferred microphone: \(inputDeviceName). Changes apply to new recording sessions."
    }

    static let empty = CaptureHealthSnapshot(
        microphonePermission: .notDetermined,
        noInputDevicesAvailable: false,
        inputDeviceName: "Unknown",
        providerLabel: "Unknown",
        latencyTier: .medium
    )
}
