import Foundation

/// Reads the header of a RIFF/WAVE file without decoding it, so a desktop host
/// can measure a chosen cue's length before its native decoder confirms it plays.
public enum RecordingSoundWAVInspector {
    /// Facts from `data`, the whole file (callers cap the size first).
    public static func facts(of data: Data, fileExtension: String = "wav") throws -> CustomRecordingSoundFacts {
        let bytes = [UInt8](data)
        guard bytes.count >= 12, ascii(bytes, 0) == "RIFF", ascii(bytes, 8) == "WAVE" else {
            throw CustomRecordingSoundError.undecodable("it isn't a WAV file.")
        }
        var offset = 12
        var channels: Int?
        var byteRate: Int?
        var blockAlign: Int?
        var dataBytes: Int?
        while offset + 8 <= bytes.count {
            let identifier = ascii(bytes, offset)
            let size = Int(littleEndian32(bytes, offset + 4))
            let body = offset + 8
            switch identifier {
            case "fmt ":
                guard size >= 16, body + 16 <= bytes.count else {
                    throw CustomRecordingSoundError.undecodable("its format header is incomplete.")
                }
                let format = Int(littleEndian16(bytes, body))
                // PCM, IEEE float and WAVE_FORMAT_EXTENSIBLE; compressed WAV is not reliable everywhere.
                guard [1, 3, 0xFFFE].contains(format) else {
                    throw CustomRecordingSoundError.undecodable("compressed WAV isn't supported; export it as PCM.")
                }
                channels = Int(littleEndian16(bytes, body + 2))
                byteRate = Int(littleEndian32(bytes, body + 8))
                blockAlign = Int(littleEndian16(bytes, body + 12))
            case "data":
                // Streaming writers may leave the size unset; trust the bytes actually present.
                dataBytes = min(size, bytes.count - body)
            default:
                break
            }
            if dataBytes != nil, channels != nil { break }
            // Chunks are word aligned.
            offset = body + size + (size & 1)
        }
        guard let channels, let byteRate, let blockAlign, byteRate > 0, blockAlign > 0 else {
            throw CustomRecordingSoundError.undecodable("it has no format header.")
        }
        guard let dataBytes, dataBytes > 0 else {
            throw CustomRecordingSoundError.undecodable("it has no audio data.")
        }
        let wholeFrames = dataBytes / blockAlign * blockAlign
        return CustomRecordingSoundFacts(
            fileExtension: fileExtension, byteCount: data.count,
            duration: Double(wholeFrames) / Double(byteRate), channelCount: channels
        )
    }

    private static func ascii(_ bytes: [UInt8], _ offset: Int) -> String {
        guard offset + 4 <= bytes.count else { return "" }
        return String(bytes: bytes[offset..<offset + 4], encoding: .ascii) ?? ""
    }

    private static func littleEndian16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
    }

    private static func littleEndian32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[offset + $1]) << (8 * $1) }
    }
}
