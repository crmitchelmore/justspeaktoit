import Foundation

/// Where a custom recording cue will be played. Each host accepts only the
/// containers its native player decodes reliably.
public enum CustomRecordingSoundHost: String, CaseIterable, Sendable {
    case apple
    case android
    case windows
    case linux

    /// Lowercased file extensions, without the dot, in the order the picker lists them.
    public var supportedExtensions: [String] {
        switch self {
        case .apple: return ["wav", "aiff", "aif", "caf", "m4a", "mp3"]
        case .android: return ["wav", "ogg", "mp3"]
        case .windows, .linux: return ["wav"]
        }
    }

    /// The formats as people name them, e.g. "WAV, AIFF, CAF, M4A or MP3".
    public var formatList: String {
        let names = supportedExtensions.filter { $0 != "aif" }.map { $0.uppercased() }
        guard names.count > 1 else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " or " + (names.last ?? "")
    }
}

/// What an importer learned about a chosen file, from the file system and the
/// platform's own decoder.
public struct CustomRecordingSoundFacts: Equatable, Sendable {
    public let fileExtension: String
    public let byteCount: Int
    public let duration: TimeInterval
    public let channelCount: Int

    public init(fileExtension: String, byteCount: Int, duration: TimeInterval, channelCount: Int) {
        self.fileExtension = fileExtension.lowercased()
        self.byteCount = byteCount
        self.duration = duration
        self.channelCount = channelCount
    }
}

public enum CustomRecordingSoundError: LocalizedError, Equatable, Sendable {
    case unsupportedFormat(fileExtension: String, host: CustomRecordingSoundHost)
    case empty
    case tooLarge(byteCount: Int)
    case tooShort(duration: TimeInterval)
    case tooLong(duration: TimeInterval)
    case unsupportedChannels(Int)
    case undecodable(String)
    case storage(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let fileExtension, let host):
            let shown = fileExtension.isEmpty ? "This file" : "A .\(fileExtension) file"
            return "\(shown) can't be used. Choose a \(host.formatList) file."
        case .empty:
            return "This file is empty. Choose a short sound."
        case .tooLarge(let byteCount):
            return "This file is \(CustomRecordingSoundPolicy.sizeLabel(byteCount)). "
                + "Keep it under \(CustomRecordingSoundPolicy.sizeLabel(CustomRecordingSoundPolicy.maximumByteCount))."
        case .tooShort:
            return "This sound is too short to hear. Use one at least "
                + "\(CustomRecordingSoundPolicy.secondsLabel(CustomRecordingSoundPolicy.minimumDuration)) long."
        case .tooLong(let duration):
            return "This sound lasts \(CustomRecordingSoundPolicy.secondsLabel(duration)). "
                + "Keep it to \(CustomRecordingSoundPolicy.secondsLabel(CustomRecordingSoundPolicy.maximumDuration)) "
                + "or less so it never delays recording."
        case .unsupportedChannels(let count):
            return "This sound has \(count) channels. Use a mono or stereo file."
        case .undecodable(let reason):
            return "This sound couldn't be decoded: \(reason)"
        case .storage(let reason):
            return "This sound couldn't be saved: \(reason)"
        }
    }
}

/// Limits and guidance for user-chosen start/stop cues, shared by every platform.
///
/// A cue plays as capture begins and again after it ends, so it must be short:
/// a long start cue lands on the user's first words (Android records silence
/// over it in Cloud mode, which delays capture by its length). The caps match
/// the native desktop decoders' own 1 MiB file bound.
public enum CustomRecordingSoundPolicy {
    /// Longest accepted cue.
    public static let maximumDuration: TimeInterval = 2
    /// Longest cue that never overlaps the start of speech in practice.
    public static let recommendedDuration: TimeInterval = 1
    /// Shorter than this is inaudible or a click.
    public static let minimumDuration: TimeInterval = 0.05
    /// Largest accepted file; 2 s of 48 kHz 16-bit stereo WAV is about 375 KB.
    public static let maximumByteCount = 1_048_576
    public static let maximumChannelCount = 2

    /// Inline guidance shown next to the picker.
    public static func guidance(for host: CustomRecordingSoundHost) -> String {
        "Use a \(host.formatList) file up to \(secondsLabel(maximumDuration)) and "
            + "\(sizeLabel(maximumByteCount)); under \(secondsLabel(recommendedDuration)) works best. "
            + "Trim leading silence and normalise the volume first. "
            + "Custom sounds stay on this device and aren't synced."
    }

    /// Checks the cheap facts before decoding: the extension and file size.
    public static func validateFile(
        fileExtension: String, byteCount: Int, host: CustomRecordingSoundHost
    ) throws {
        let ext = fileExtension.lowercased()
        guard host.supportedExtensions.contains(ext) else {
            throw CustomRecordingSoundError.unsupportedFormat(fileExtension: ext, host: host)
        }
        guard byteCount > 0 else { throw CustomRecordingSoundError.empty }
        guard byteCount <= maximumByteCount else { throw CustomRecordingSoundError.tooLarge(byteCount: byteCount) }
    }

    /// Validates the decoded facts. Returns a note when the cue is accepted but
    /// longer than recommended.
    @discardableResult
    public static func validate(
        _ facts: CustomRecordingSoundFacts, host: CustomRecordingSoundHost
    ) throws -> String? {
        try validateFile(fileExtension: facts.fileExtension, byteCount: facts.byteCount, host: host)
        guard facts.duration.isFinite, facts.duration > 0 else {
            throw CustomRecordingSoundError.undecodable("it has no playable audio.")
        }
        guard facts.duration >= minimumDuration else {
            throw CustomRecordingSoundError.tooShort(duration: facts.duration)
        }
        // Allow a few milliseconds of encoder padding past the cap.
        guard facts.duration <= maximumDuration + 0.005 else {
            throw CustomRecordingSoundError.tooLong(duration: facts.duration)
        }
        guard (1...maximumChannelCount).contains(facts.channelCount) else {
            throw CustomRecordingSoundError.unsupportedChannels(facts.channelCount)
        }
        guard facts.duration > recommendedDuration + 0.005 else { return nil }
        return "This sound lasts \(secondsLabel(facts.duration)). "
            + "Under \(secondsLabel(recommendedDuration)) keeps it clear of your first words."
    }

    static func secondsLabel(_ seconds: TimeInterval) -> String {
        if seconds < 0.1 { return String(format: "%.2f seconds", seconds) }
        let rounded = (seconds * 10).rounded() / 10
        let text = rounded == rounded.rounded() ? String(Int(rounded)) : String(format: "%.1f", rounded)
        return rounded == 1 ? "\(text) second" : "\(text) seconds"
    }

    static func sizeLabel(_ bytes: Int) -> String {
        if bytes >= 1_048_576 {
            let mebibytes = Double(bytes) / 1_048_576
            return mebibytes == mebibytes.rounded()
                ? "\(Int(mebibytes)) MB" : String(format: "%.1f MB", mebibytes)
        }
        return "\(max(1, Int((Double(bytes) / 1_024).rounded()))) KB"
    }
}
