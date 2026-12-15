import Foundation
import SpeakCore

/// Kept separate from the older native microphone experiment. A session-only
/// build has no implementation of this interface and cannot start WebKit.
@MainActor
protocol KeyboardLocalRoute: KeyboardDictationEngineProtocol {
    var onPreview: ((String) -> Void)? { get set }
    var failureNotice: String? { get }
    var canRetryInKeyboard: Bool { get }
    func choose(_ profile: KeyboardDictationProfileOption, hasSession: Bool) -> KeyboardLocalDictation.Decision
    func releaseResources()
    func memoryWarning()
}

extension KeyboardLocalRoute {
    var failureNotice: String? { nil }
    var canRetryInKeyboard: Bool { false }
}

extension KeyboardLocalDictation.Decision {
    var recordsHere: Bool {
        if case .keyboard = self { return true }
        return false
    }

    func idleLabel(for profile: KeyboardDictationProfileOption?) -> String {
        guard let profile else { return instruction }
        let name = profile.keyboardName
        let mode = profile.transcriptionMode == .batch ? "Batch" : "Streaming"
        if case .keyboard = self {
            let polish = profile.polishes ? " · No polish" : ""
            return "\(name) · \(mode)\(polish). Tap Speak."
        }
        return instruction
    }
}
