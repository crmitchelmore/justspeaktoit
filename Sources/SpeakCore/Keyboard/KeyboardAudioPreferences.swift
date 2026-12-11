import Foundation

/// How long Instant Dictation keeps the containing app's microphone warm
/// after being activated in the foreground.
public enum KeyboardWarmMicDuration: Int, CaseIterable, Codable, Identifiable, Sendable {
    case off = 0
    case fiveMinutes = 300
    case fifteenMinutes = 900
    case oneHour = 3600

    public var id: Int { rawValue }

    public var timeInterval: TimeInterval {
        TimeInterval(rawValue)
    }

    public var displayName: String {
        switch self {
        case .off: return "Off"
        case .fiveMinutes: return "5 minutes"
        case .fifteenMinutes: return "15 minutes"
        case .oneHour: return "1 hour"
        }
    }
}

/// Audio capture and on-device post-processing preferences shared between the
/// iOS app and keyboard extension via the App Group.
public struct KeyboardAudioPreferences: Codable, Equatable, Sendable {
    public var warmMicDuration: KeyboardWarmMicDuration
    public var voiceIsolationEnabled: Bool
    public var onDeviceFoundationCleanupEnabled: Bool

    public init(
        warmMicDuration: KeyboardWarmMicDuration = .fiveMinutes,
        voiceIsolationEnabled: Bool = false,
        onDeviceFoundationCleanupEnabled: Bool = false
    ) {
        self.warmMicDuration = warmMicDuration
        self.voiceIsolationEnabled = voiceIsolationEnabled
        self.onDeviceFoundationCleanupEnabled = onDeviceFoundationCleanupEnabled
    }

    public static let `default` = KeyboardAudioPreferences()
}
