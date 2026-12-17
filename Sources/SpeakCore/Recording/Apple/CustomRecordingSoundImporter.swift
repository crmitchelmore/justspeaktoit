import AVFoundation
import Foundation

/// Validates a chosen file with the system decoder and copies it into the store.
public enum CustomRecordingSoundImporter {
    /// Imports `source` as `sound`'s cue. Returns a note when the sound is
    /// accepted but longer than recommended; throws a user-facing error otherwise.
    @discardableResult
    public static func importSound(
        from source: URL, for sound: RecordingFeedbackSound, into store: CustomRecordingSoundStore
    ) throws -> String? {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let facts = try inspect(source)
        let note = try CustomRecordingSoundPolicy.validate(facts, host: .apple)
        try store.install(source, for: sound)
        return note
    }

    static func inspect(_ url: URL) throws -> CustomRecordingSoundFacts {
        let ext = url.pathExtension.lowercased()
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        // Size and type first, so an oversized file is never decoded.
        try CustomRecordingSoundPolicy.validateFile(fileExtension: ext, byteCount: size, host: .apple)
        do {
            let file = try AVAudioFile(forReading: url)
            let format = file.processingFormat
            guard format.sampleRate > 0 else { throw CustomRecordingSoundError.undecodable("it has no sample rate.") }
            // AVAudioPlayer is what plays cues, so it must open the file too.
            _ = try AVAudioPlayer(contentsOf: url)
            return CustomRecordingSoundFacts(
                fileExtension: ext, byteCount: size,
                duration: Double(file.length) / format.sampleRate, channelCount: Int(format.channelCount)
            )
        } catch let error as CustomRecordingSoundError {
            throw error
        } catch {
            throw CustomRecordingSoundError.undecodable(error.localizedDescription)
        }
    }
}
