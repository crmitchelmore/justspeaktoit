import Foundation

/// Metadata describing an in-keyboard dictation recording that was interrupted
/// mid-capture (for example by screen lock, app switch, or keyboard dismissal)
/// and persisted to disk for transcription on next keyboard appearance.
public struct KeyboardInterruptedRecordingMetadata: Codable, Equatable, Sendable {
    public let recordingID: UUID
    public let audioFilename: String
    public let sampleRate: Int
    public let sampleCount: Int
    public let localeIdentifier: String
    public let documentIdentifier: UUID?
    public let savedAt: Date

    public init(
        recordingID: UUID = UUID(),
        audioFilename: String,
        sampleRate: Int,
        sampleCount: Int,
        localeIdentifier: String,
        documentIdentifier: UUID?,
        savedAt: Date = Date()
    ) {
        self.recordingID = recordingID
        self.audioFilename = audioFilename
        self.sampleRate = sampleRate
        self.sampleCount = sampleCount
        self.localeIdentifier = localeIdentifier
        self.documentIdentifier = documentIdentifier
        self.savedAt = savedAt
    }

    public var durationSeconds: Double {
        guard sampleRate > 0, sampleCount > 0 else { return 0 }
        return Double(sampleCount) / Double(sampleRate)
    }

    public func isExpired(now: Date = Date(), maxAge: TimeInterval = 30 * 60) -> Bool {
        now.timeIntervalSince(savedAt) > maxAge
    }

    /// True when the user returned to the same text field within the quick
    /// recovery window, so the recovered transcript can be inserted directly
    /// instead of requiring a pickup chip tap.
    public func shouldAutoInsert(
        into targetDocument: UUID?,
        now: Date = Date(),
        window: TimeInterval = 30
    ) -> Bool {
        guard let documentIdentifier, let targetDocument else { return false }
        guard documentIdentifier == targetDocument else { return false }
        let elapsed = now.timeIntervalSince(savedAt)
        return elapsed >= 0 && elapsed <= window
    }
}

/// Streams mono 16-bit little-endian PCM samples into a RIFF/WAVE file on disk
/// without requiring AVFoundation, so recovery recordings remain portable and
/// low-memory inside the keyboard extension.
public final class KeyboardPCM16WAVWriter {
    public let url: URL
    public let sampleRate: Int
    public private(set) var sampleCount: Int = 0

    private var fileHandle: FileHandle?
    private var isClosed = false

    public init(url: URL, sampleRate: Int) throws {
        self.url = url
        self.sampleRate = max(1, sampleRate)
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        self.fileHandle = handle
        try handle.write(contentsOf: Self.makeHeader(sampleRate: self.sampleRate, dataByteCount: 0))
    }

    deinit {
        try? fileHandle?.close()
    }

    public func append(samples: [Int16]) {
        guard !isClosed, let fileHandle, !samples.isEmpty else { return }
        var littleEndianSamples = samples.map { $0.littleEndian }
        let byteCount = littleEndianSamples.count * MemoryLayout<Int16>.size
        let data = littleEndianSamples.withUnsafeMutableBytes { Data(bytes: $0.baseAddress!, count: byteCount) }
        do {
            try fileHandle.write(contentsOf: data)
            sampleCount += samples.count
        } catch {
            // Stop writing on I/O errors so we never corrupt the header.
        }
    }

    /// Patches the RIFF/WAVE header with the exact byte counts written so far
    /// and closes the handle.
    @discardableResult
    public func finalize() -> Int {
        guard !isClosed else { return sampleCount }
        isClosed = true
        defer {
            try? fileHandle?.close()
            fileHandle = nil
        }
        guard let fileHandle else { return sampleCount }
        let dataBytes = UInt32(min(UInt64(UInt32.max - 36), UInt64(sampleCount) * 2))
        let header = Self.makeHeader(sampleRate: sampleRate, dataByteCount: dataBytes)
        try? fileHandle.seek(toOffset: 0)
        try? fileHandle.write(contentsOf: header)
        return sampleCount
    }

    public func discard() {
        if !isClosed {
            isClosed = true
            try? fileHandle?.close()
            fileHandle = nil
        }
        try? FileManager.default.removeItem(at: url)
    }

    public static func makeHeader(sampleRate: Int, dataByteCount: UInt32) -> Data {
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate = UInt32(sampleRate) * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        let riffChunkSize = 36 &+ dataByteCount

        var data = Data(capacity: 44)
        data.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
        data.appendLittleEndian(riffChunkSize)
        data.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"
        data.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
        data.appendLittleEndian(UInt32(16)) // PCM subchunk size
        data.appendLittleEndian(UInt16(1)) // PCM format
        data.appendLittleEndian(channels)
        data.appendLittleEndian(UInt32(sampleRate))
        data.appendLittleEndian(byteRate)
        data.appendLittleEndian(blockAlign)
        data.appendLittleEndian(bitsPerSample)
        data.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
        data.appendLittleEndian(dataByteCount)
        return data
    }
}

private extension Data {
    mutating func appendLittleEndian<T: FixedWidthInteger>(_ value: T) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { bytes in
            append(contentsOf: bytes)
        }
    }
}

/// Manages the single pending interrupted keyboard recording in a shared
/// directory (typically the App Group container on iOS).
public final class KeyboardInterruptedRecordingStore {
    public struct ActiveSession {
        public let writer: KeyboardPCM16WAVWriter
        public let localeIdentifier: String
        public let documentIdentifier: UUID?
    }

    public static let minimumRecoverableDuration: TimeInterval = 0.4
    private static let metadataFilename = "interrupted-dictation.json"
    private static let audioFilename = "interrupted-dictation.wav"
    private static let stagingAudioFilename = "active-dictation.wav"

    public let directoryURL: URL
    private let fileManager: FileManager

    public init(directoryURL: URL, fileManager: FileManager = .default) {
        self.directoryURL = directoryURL
        self.fileManager = fileManager
    }

    public static func appGroupRecoveryDirectory(
        appGroupIdentifier: String = "group.com.justspeaktoit.ios",
        fileManager: FileManager = .default
    ) -> URL? {
        #if canImport(Darwin)
        fileManager
            .containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier)?
            .appendingPathComponent("KeyboardRecovery", isDirectory: true)
        #else
        nil
        #endif
    }

    public func beginRecording(
        sampleRate: Int,
        localeIdentifier: String,
        documentIdentifier: UUID?
    ) -> ActiveSession? {
        let stagingURL = directoryURL.appendingPathComponent(Self.stagingAudioFilename)
        try? fileManager.removeItem(at: stagingURL)
        guard let writer = try? KeyboardPCM16WAVWriter(url: stagingURL, sampleRate: sampleRate) else {
            return nil
        }
        return ActiveSession(
            writer: writer,
            localeIdentifier: localeIdentifier,
            documentIdentifier: documentIdentifier
        )
    }

    @discardableResult
    public func saveInterrupted(
        _ session: ActiveSession,
        now: Date = Date()
    ) -> KeyboardInterruptedRecordingMetadata? {
        let sampleCount = session.writer.finalize()
        let metadata = KeyboardInterruptedRecordingMetadata(
            audioFilename: Self.audioFilename,
            sampleRate: session.writer.sampleRate,
            sampleCount: sampleCount,
            localeIdentifier: session.localeIdentifier,
            documentIdentifier: session.documentIdentifier,
            savedAt: now
        )
        guard metadata.durationSeconds >= Self.minimumRecoverableDuration else {
            session.writer.discard()
            return nil
        }
        let targetAudioURL = directoryURL.appendingPathComponent(Self.audioFilename)
        let metadataURL = directoryURL.appendingPathComponent(Self.metadataFilename)
        do {
            try fileManager.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            if fileManager.fileExists(atPath: targetAudioURL.path) {
                try fileManager.removeItem(at: targetAudioURL)
            }
            try fileManager.moveItem(at: session.writer.url, to: targetAudioURL)
            let encoded = try JSONEncoder().encode(metadata)
            try encoded.write(to: metadataURL, options: .atomic)
            return metadata
        } catch {
            session.writer.discard()
            return nil
        }
    }

    public func loadPending(
        now: Date = Date()
    ) -> (metadata: KeyboardInterruptedRecordingMetadata, audioURL: URL)? {
        let metadataURL = directoryURL.appendingPathComponent(Self.metadataFilename)
        guard let data = try? Data(contentsOf: metadataURL),
              let metadata = try? JSONDecoder().decode(KeyboardInterruptedRecordingMetadata.self, from: data) else {
            return nil
        }
        let audioURL = directoryURL.appendingPathComponent(metadata.audioFilename)
        guard !metadata.isExpired(now: now), fileManager.fileExists(atPath: audioURL.path) else {
            clear()
            return nil
        }
        return (metadata, audioURL)
    }

    public func clear() {
        try? fileManager.removeItem(at: directoryURL.appendingPathComponent(Self.metadataFilename))
        try? fileManager.removeItem(at: directoryURL.appendingPathComponent(Self.audioFilename))
        try? fileManager.removeItem(at: directoryURL.appendingPathComponent(Self.stagingAudioFilename))
    }
}
