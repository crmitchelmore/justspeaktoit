#if os(iOS)
import AVFoundation
import Foundation

/// A private WAV copy for cloud batch uploads of locally retained PCM CAF recordings.
struct IOSBatchUploadCopy {
    let url: URL

    init(source: URL, in temporaryRoot: URL) throws {
        try Task.checkCancellation()
        let directory = temporaryRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        url = directory.appendingPathComponent(source.deletingPathExtension().lastPathComponent)
            .appendingPathExtension("wav")
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
            )
            do {
                try Self.writeWAV(from: source, to: url)
            } catch {
                discard()
                throw error
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw IOSBatchTranscriptionError.jobFailed(
                "Batch transcription", "The recording could not be converted for upload."
            )
        }
    }

    func discard() {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    private static func writeWAV(from source: URL, to destination: URL) throws {
        let input = try AVAudioFile(forReading: source)
        let format = input.processingFormat
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        guard input.length > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65_536) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let output = try AVAudioFile(
            forWriting: destination, settings: settings, commonFormat: format.commonFormat,
            interleaved: format.isInterleaved
        )
        while input.framePosition < input.length {
            try Task.checkCancellation()
            try input.read(into: buffer)
            guard buffer.frameLength > 0 else { throw CocoaError(.fileReadCorruptFile) }
            try output.write(from: buffer)
        }
        try Task.checkCancellation()
    }
}
#endif
