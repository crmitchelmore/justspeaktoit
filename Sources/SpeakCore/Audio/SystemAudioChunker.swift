import Foundation

/// Coalesces small audio callbacks (e.g. 512-frame / ~10.6 ms CoreAudio Process
/// Tap renders) into fixed-size chunks (default 4096 frames / ~85.3 ms at 48 kHz)
/// before forwarding to live transcription providers.
///
/// Matching `AVAudioEngine`'s 4096-frame tap cadence keeps WebSocket frame rates
/// around ~11.7 frames/sec so pre-handshake buffering never overflows providers'
/// 256-frame outgoing queue cap (e.g. Deepgram / StreamingProviderSession) and
/// stays above minimum frame-duration limits (e.g. AssemblyAI's 50 ms floor).
public struct SystemAudioChunker: Sendable {
    public static let defaultChunkFrames = 4_096

    public let chunkFrames: Int
    private var buffer: [Float] = []

    public init(chunkFrames: Int = defaultChunkFrames) {
        self.chunkFrames = max(1, chunkFrames)
    }

    /// Appends `samples` and returns zero or more complete `chunkFrames`-sized chunks.
    public mutating func push(_ samples: [Float]) -> [[Float]] {
        guard !samples.isEmpty else { return [] }
        self.buffer.append(contentsOf: samples)
        guard self.buffer.count >= self.chunkFrames else { return [] }

        let chunkCount = self.buffer.count / self.chunkFrames
        var chunks: [[Float]] = []
        chunks.reserveCapacity(chunkCount)
        var offset = 0
        for _ in 0..<chunkCount {
            let end = offset + self.chunkFrames
            chunks.append(Array(self.buffer[offset..<end]))
            offset = end
        }
        self.buffer.removeFirst(offset)
        return chunks
    }

    /// Drains any remaining partial chunk at end of capture.
    public mutating func flush() -> [Float] {
        guard !self.buffer.isEmpty else { return [] }
        let tail = self.buffer
        self.buffer.removeAll(keepingCapacity: false)
        return tail
    }

    /// Discards any buffered samples.
    public mutating func reset() {
        self.buffer.removeAll(keepingCapacity: false)
    }
}
