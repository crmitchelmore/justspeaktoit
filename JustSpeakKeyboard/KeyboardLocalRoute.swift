import Foundation
import SpeakCore

/// Kept separate from the older native microphone experiment. A session-only
/// build has no implementation of this interface and cannot start WebKit.
@MainActor
protocol KeyboardLocalRoute: KeyboardDictationEngineProtocol {
    var onPreview: ((String) -> Void)? { get set }
    var skipPolishHere: Bool { get set }
    var onRecognitionChange: ((KeyboardRecognition?) -> Void)? { get set }
    var failureNotice: String? { get }
    var canRetryInKeyboard: Bool { get }
    func choose(_ profile: KeyboardDictationProfileOption, hasSession: Bool) -> KeyboardLocalDictation.Decision
    func releaseResources()
    func memoryWarning()
}

/// Only engines that can retain audio across an explicit boundary expose
/// the keyboard's "and continue" action.
@MainActor
protocol KeyboardSegmenting: KeyboardLocalRoute {
    func continueAfterStop()
    func discardContinuation()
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
        if case let .keyboard(model) = self {
            let polish = profile.polishes ? " · No polish" : ""
            if model == .apple, KeyboardLocalDictation.Model(profile: profile) != .apple {
                return "Apple Speech · Parakeet unavailable\(polish). Tap Speak."
            }
            if model == .apple { return "Apple Speech · Live and final\(polish). Tap Speak." }
            return "Apple live · \(model.displayName) final when ready\(polish)."
        }
        return instruction
    }
}

/// This describes what really ran on one take. It never changes the saved
/// model, which is also used by the app and by later recordings.
struct KeyboardRecognition: Equatable {
    typealias Model = KeyboardLocalDictation.Model

    enum Reason: Equatable {
        case loading, memory, missing, unavailable, busy

        var label: String {
            switch self {
            case .loading: return "Parakeet loading"
            case .memory: return "Low memory"
            case .missing: return "TDT not downloaded"
            case .busy: return "Parakeet busy"
            case .unavailable: return "Parakeet unavailable"
            }
        }
    }

    enum Stage: Equatable {
        case listening, finishing, inserted
    }

    let model: Model
    let appleLive: Bool
    let stage: Stage
    let fallback: Reason?

    var label: String {
        if model == .apple, let fallback {
            let role = stage == .listening ? "Apple live" : "Apple final"
            return "\(role) · \(fallback.label)"
        }
        switch stage {
        case .listening:
            if model == .apple { return "Apple Speech · Live and final" }
            return appleLive ? "Apple live · \(model.displayName) final" : "\(model.displayName) · No preview"
        case .finishing: return "Finishing · \(model.displayName)"
        case .inserted: return "Final · \(model.displayName)"
        }
    }
}

/// Both decoders receive the same samples. A disk failure or memory warning
/// may drop the file branch, but must leave an intact preview and final.
@MainActor
final class KeyboardLocalTake {
    typealias Model = KeyboardLocalDictation.Model
    typealias Reason = KeyboardRecognition.Reason
    struct Result: Equatable {
        let text: String
        let model: Model
        let fallback: Reason?
    }

    let preferred: Model
    private(set) var fallback: Reason?
    private(set) var appleLive = false
    private(set) var started = false
    private var writer: KeyboardPCM16WAVWriter?
    private var received = 0
    private var rate: Double = 0
    private var discarded = false

    init(preferred: Model, fallback: Reason? = nil) {
        self.preferred = preferred
        self.fallback = fallback
    }

    var usesParakeet: Bool { preferred != .apple && fallback == nil && !discarded }
    var canRecord: Bool { !discarded && (usesParakeet || appleLive) }

    func begin(rate: Double, file: URL, apple: Bool) {
        started = true
        self.rate = rate
        appleLive = apple
        guard usesParakeet else { return }
        guard rate.isFinite, (8_000...48_000).contains(rate),
              let fileWriter = try? KeyboardPCM16WAVWriter(url: file, sampleRate: Int(rate.rounded())) else {
            return dropParakeet(.unavailable)
        }
        writer = fileWriter
    }

    func accept(_ samples: [Int16], sendToApple: () -> Bool) {
        guard !discarded else { return }
        received += samples.count
        if appleLive, !sendToApple() { appleLive = false }
        guard let writer else { return }
        let expected = writer.sampleCount + samples.count
        // RIFF encodes the data size in a 32-bit field. Never finalize
        // a truncated prefix if a write would overflow the file format.
        guard expected <= Int(UInt32.max - 36) / 2 else { return dropParakeet(.unavailable) }
        writer.append(samples: samples)
        if writer.sampleCount != expected { dropParakeet(.unavailable) }
    }

    /// Include elapsed audio if a real failure drops the TDT path mid-take.
    var appleOnlyLimit: Int? { usesParakeet ? nil : 120 }

    var appleLimitReached: Bool {
        guard let appleOnlyLimit, appleLive, rate > 0 else { return false }
        return Double(received) >= rate * Double(appleOnlyLimit)
    }

    /// Give each additional five seconds of audio another second to decode
    /// after Stop. No inference timer runs while the user is speaking.
    var extraDecodeSeconds: Int {
        guard let writer else { return 0 }
        return writer.sampleCount / (writer.sampleRate * 5)
    }

    func dropParakeet(_ reason: Reason) {
        guard usesParakeet else { return }
        fallback = reason
        writer?.discard()
        writer = nil
    }

    /// An Apple preview never becomes a result. Only a completed Apple pass
    /// may back up an unavailable, failed, slow or empty Parakeet result.
    func finish(
        confirmedApple: String?,
        transcribe: @MainActor (URL) async throws -> String?
    ) async throws -> Result {
        try Task.checkCancellation()
        guard !discarded else { throw CancellationError() }
        let apple = confirmedApple?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let writer, usesParakeet, writer.finalize() > 0 {
            let parakeet = try? await transcribe(writer.url)?.trimmingCharacters(in: .whitespacesAndNewlines)
            try Task.checkCancellation()
            guard !discarded else { throw CancellationError() }
            if usesParakeet, let parakeet, !parakeet.isEmpty {
                return Result(text: parakeet, model: preferred, fallback: nil)
            }
            if usesParakeet { dropParakeet(.unavailable) }
            if apple == nil, parakeet == "" { return Result(text: "", model: preferred, fallback: nil) }
        }
        guard let apple else { throw AppleLocalModelError.speechTranscriberUnavailable }
        return Result(text: apple, model: .apple, fallback: fallback)
    }

    func discard() {
        discarded = true
        writer?.discard()
        writer = nil
    }
}

/// An offline Apple request may end at a pause. Only a request's final
/// result advances the prefix. The next buffer starts a new request.
struct KeyboardAppleSegments {
    private(set) var active: UUID?
    private(set) var confirmed = ""

    mutating func begin() -> UUID {
        let id = UUID()
        active = id
        return id
    }

    mutating func receive(_ text: String, final: Bool, from id: UUID) -> String? {
        guard active == id else { return nil }
        let suffix = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let combined = [confirmed, suffix].filter { !$0.isEmpty }.joined(separator: " ")
        if final {
            confirmed = combined
            active = nil
        }
        return combined
    }
}
