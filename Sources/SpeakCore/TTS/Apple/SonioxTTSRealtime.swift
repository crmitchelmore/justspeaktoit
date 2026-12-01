import Foundation

/// Canonical start message for one Soniox real-time TTS stream.
public struct SonioxTTSRealtimeConfiguration: Encodable, Equatable, Sendable {
    public let streamID: String
    public let model: String
    public let language: String
    public let voice: String
    public let audioFormat: String
    public let sampleRate: Int
    public let speed: Double

    public init(
        streamID: String,
        model: SonioxTTSModel = SonioxTTSCatalog.defaultModel,
        language: String,
        voice: String,
        sampleRate: Int = 24_000,
        speed: Double = 1.0
    ) {
        self.streamID = streamID
        self.model = model.rawValue
        self.language = SonioxTTSCatalog.requiredLanguageCode(language)
        self.voice = voice
        self.audioFormat = "pcm_s16le"
        self.sampleRate = SonioxTTSAPI.supportedSampleRates.contains(sampleRate) ? sampleRate : 24_000
        self.speed = min(max(speed, SonioxTTSAPI.speedRange.lowerBound), SonioxTTSAPI.speedRange.upperBound)
    }

    @available(*, deprecated, message: "Authenticate the WebSocket request before sending this configuration.")
    public init(
        apiKey _: String,
        streamID: String,
        model: SonioxTTSModel = SonioxTTSCatalog.defaultModel,
        language: String,
        voice: String,
        sampleRate: Int = 24_000,
        speed: Double = 1.0
    ) {
        self.init(
            streamID: streamID, model: model, language: language, voice: voice,
            sampleRate: sampleRate, speed: speed
        )
    }

    enum CodingKeys: String, CodingKey {
        case model, language, voice, speed
        case streamID = "stream_id"
        case audioFormat = "audio_format"
        case sampleRate = "sample_rate"
    }
}

public struct SonioxTTSRealtimeText: Encodable, Equatable, Sendable {
    public let text: String
    public let textEnd: Bool
    public let streamID: String

    public init(text: String, textEnd: Bool, streamID: String) {
        self.text = text
        self.textEnd = textEnd
        self.streamID = streamID
    }

    enum CodingKeys: String, CodingKey {
        case text
        case textEnd = "text_end"
        case streamID = "stream_id"
    }
}

public struct SonioxTTSRealtimeCancel: Encodable, Equatable, Sendable {
    public let streamID: String
    public let cancel = true

    public init(streamID: String) {
        self.streamID = streamID
    }

    enum CodingKeys: String, CodingKey {
        case cancel
        case streamID = "stream_id"
    }
}

/// Connection-scoped keepalive.
///
/// Soniox closes a real-time socket that stays idle. Send this message every 20
/// to 30 seconds while the socket is open. The message applies to the whole
/// connection, so it carries no stream ID.
///
/// A keepalive does not replace speech generation. Soniox also closes a
/// connection that generates no audio for more than 3 minutes, even when
/// keepalives continue.
public struct SonioxTTSRealtimeKeepAlive: Encodable, Equatable, Sendable {
    /// Send a keepalive at this interval, or more frequently.
    public static let recommendedInterval: TimeInterval = 20
    /// Soniox closes a connection that generates no audio for this long.
    public static let generationCap: TimeInterval = 180

    public let keepAlive = true

    public init() {}

    enum CodingKeys: String, CodingKey {
        case keepAlive = "keep_alive"
    }
}

/// Server events are scoped by stream ID so late events cannot affect a replacement stream.
public enum SonioxTTSRealtimeEvent: Equatable, Sendable {
    case audio(streamID: String, data: Data, isFinal: Bool)
    case terminated(streamID: String)
    case failure(streamID: String, failure: SonioxTTSFailure)

    public var streamID: String {
        switch self {
        case .audio(let streamID, _, _), .terminated(let streamID), .failure(let streamID, _): streamID
        }
    }
}

extension SonioxTTSRealtimeEvent: Decodable {
    private enum CodingKeys: String, CodingKey {
        case audio, terminated
        case streamID = "stream_id"
        case audioEnd = "audio_end"
        case errorCode = "error_code"
        case errorType = "error_type"
    }

    private static func failureType(_ raw: String?, code: Int?) -> SonioxTTSFailureType {
        let type = SonioxTTSFailureType(rawValue: raw)
        guard case .unknown = type else { return type }
        switch code {
        case 400: return .invalidRequest
        case 401, 403: return .unauthenticated
        case 429: return .rateLimited
        default: return .unknown("unknown")
        }
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let code = try values.decodeIfPresent(Int.self, forKey: .errorCode)
        let errorType = try values.decodeIfPresent(String.self, forKey: .errorType)
        if code != nil || errorType != nil {
            let failure = SonioxTTSFailure(
                statusCode: code ?? 0, type: Self.failureType(errorType, code: code),
                message: SonioxWebSocket.failureMessage(code: code ?? 0), requestID: nil
            )
            guard let streamID = try values.decodeIfPresent(String.self, forKey: .streamID) else {
                throw SonioxTTSAPIError.apiFailure(failure)
            }
            self = .failure(streamID: streamID, failure: failure)
            return
        }
        let streamID = try values.decode(String.self, forKey: .streamID)
        if try values.decodeIfPresent(Bool.self, forKey: .terminated) == true {
            self = .terminated(streamID: streamID)
            return
        }
        let isAudioEnd = try values.decodeIfPresent(Bool.self, forKey: .audioEnd) ?? false
        if let encodedAudio = try values.decodeIfPresent(String.self, forKey: .audio) {
            guard let audio = Data(base64Encoded: encodedAudio) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .audio,
                    in: values,
                    debugDescription: "Soniox audio chunk is not valid base64"
                )
            }
            self = .audio(streamID: streamID, data: audio, isFinal: isAudioEnd)
            return
        }
        // Soniox can close the audio phase with a frame that carries no samples.
        // Keep the handshake, and give the player an empty final chunk.
        if isAudioEnd {
            self = .audio(streamID: streamID, data: Data(), isFinal: true)
            return
        }
        throw DecodingError.dataCorruptedError(
            forKey: .streamID,
            in: values,
            debugDescription: "Unknown Soniox TTS event"
        )
    }
}

/// Tracks the required text_end -> audio_end -> terminated normal-completion contract.
public struct SonioxTTSRealtimeLifecycle: Equatable, Sendable {
    public private(set) var sentTextEnd = false
    public private(set) var receivedAudioEnd = false
    public private(set) var receivedFailure = false
    public private(set) var isCancelling = false
    public private(set) var isTerminated = false

    public init() {}

    public mutating func recordTextEnd() { sentTextEnd = true }
    public mutating func recordCancel() { isCancelling = true }

    public mutating func record(_ event: SonioxTTSRealtimeEvent) throws {
        switch event {
        case .audio(_, _, let isFinal):
            guard !isTerminated else { throw SonioxTTSRealtimeProtocolError.eventAfterTermination }
            if isFinal { receivedAudioEnd = true }
        case .failure:
            receivedFailure = true
        case .terminated:
            guard isCancelling || receivedFailure || (sentTextEnd && receivedAudioEnd) else {
                throw SonioxTTSRealtimeProtocolError.incompleteFinalHandshake
            }
            isTerminated = true
        }
    }
}

public enum SonioxTTSRealtimeProtocolError: Error, Equatable, Sendable {
    case incompleteFinalHandshake
    case eventAfterTermination
}

public enum SonioxTTSRealtimeTextChunker {
    public static func chunks(_ text: String, maximumCharacters: Int = 240) -> [String] {
        guard maximumCharacters > 0 else { return [] }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var chunks: [String] = []
        var remaining = trimmed[...]
        while !remaining.isEmpty {
            let end = remaining.index(remaining.startIndex, offsetBy: maximumCharacters, limitedBy: remaining.endIndex)
                ?? remaining.endIndex
            var split = end
            if end != remaining.endIndex,
               let whitespace = remaining[..<end].lastIndex(where: { $0.isWhitespace }) {
                split = remaining.index(after: whitespace)
            }
            chunks.append(String(remaining[..<split]))
            remaining = remaining[split...]
        }
        return chunks
    }
}
