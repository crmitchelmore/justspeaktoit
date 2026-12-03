#if os(iOS)
import AVFoundation
import Foundation

/// The AAC file one recording is written to: its name in the recordings
/// directory and the encoder settings it is opened with.
enum RecordingOutputFile {
    /// `Recording-<ISO 8601 start>-<8 hex>.m4a`; the library lists every file
    /// in the directory, so the name only needs to be unique and sortable.
    static func fileName(startedAt: Date, id: UUID) -> String {
        let timestamp = ISO8601DateFormatter().string(from: startedAt)
        return "Recording-\(timestamp)-\(id.uuidString.prefix(8)).m4a"
    }

    /// AAC at 128 kbit/s in the capture's own sample rate and channel count.
    static func settings(for format: AVAudioFormat) -> [String: Any] {
        [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVEncoderBitRateKey: 128_000,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
        ]
    }

    /// Opens a new file in `directory` that accepts `format`'s PCM buffers and
    /// encodes them to AAC on write.
    static func create(
        for format: AVAudioFormat, in directory: URL, now: Date = Date()
    ) throws -> (url: URL, file: AVAudioFile) {
        let url = directory.appendingPathComponent(fileName(startedAt: now, id: UUID()))
        if supportsAAC(sampleRate: format.sampleRate) {
            do {
                return (url, try open(url, settings: settings(for: format), format: format))
            } catch {
                try? FileManager.default.removeItem(at: url)
            }
        }
        // AVAudioFile can defer AAC validation to the first write. Use the
        // native PCM format when the encoder cannot accept its sample rate.
        let fallback = url.deletingPathExtension().appendingPathExtension("caf")
        do {
            return (fallback, try open(fallback, settings: format.settings, format: format))
        } catch {
            try? FileManager.default.removeItem(at: fallback)
            throw error
        }
    }

    private static func supportsAAC(sampleRate: Double) -> Bool {
        var codec = kAudioFormatMPEG4AAC
        let property = kAudioFormatProperty_AvailableEncodeSampleRates
        let codecSize = UInt32(MemoryLayout.size(ofValue: codec))
        let rangeSize = UInt32(MemoryLayout<AudioValueRange>.stride)
        var size: UInt32 = 0
        guard AudioFormatGetPropertyInfo(property, codecSize, &codec, &size) == noErr, size >= rangeSize else {
            return false
        }
        var rates = [AudioValueRange](repeating: AudioValueRange(), count: Int(size / rangeSize))
        let didRead = rates.withUnsafeMutableBytes { bytes in
            guard let address = bytes.baseAddress else { return false }
            return AudioFormatGetProperty(property, codecSize, &codec, &size, address) == noErr
        }
        return didRead && rates.prefix(Int(size / rangeSize)).contains {
            sampleRate >= $0.mMinimum && sampleRate <= $0.mMaximum
        }
    }

    private static func open(_ url: URL, settings: [String: Any], format: AVAudioFormat) throws -> AVAudioFile {
        try AVAudioFile(
            forWriting: url, settings: settings, commonFormat: format.commonFormat, interleaved: format.isInterleaved
        )
    }
}
#endif
