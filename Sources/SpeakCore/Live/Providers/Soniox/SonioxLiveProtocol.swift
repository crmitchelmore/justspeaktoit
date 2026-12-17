import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Soniox real-time WebSocket wire contract, kept beside the client (and out of
// its body) so the endpoint, configuration frame and response parsing can be
// unit-tested without a socket, the way `DeepgramLiveProtocol` does for
// Deepgram. Field names are the ones Soniox documents and the app already
// shipped; nothing here is invented.
//
// Primary references (verified 2026-09-22):
//   https://soniox.com/docs/stt/api-reference/websocket-api
//   https://soniox.com/docs/stt/rt/real-time-transcription
//   https://soniox.com/docs/stt/rt/manual-finalization
//   https://soniox.com/docs/stt/rt/endpoint-detection
extension SonioxLiveClient {
    static let webSocketHost = "stt-rt.soniox.com"
    static let webSocketPath = "/transcribe-websocket"
    /// Manual finalization: every pending token is confirmed and `<fin>` follows.
    static let finalizeJSON = #"{"type":"finalize"}"#

    static func webSocketRequest(apiKey: String) -> URLRequest? {
        var components = URLComponents()
        components.scheme = "wss"
        components.host = webSocketHost
        components.path = webSocketPath
        guard let url = components.url else { return nil }
        return SonioxWebSocket.request(to: url, apiKey: apiKey)
    }

    /// The first client frame. Raw PCM streams need `audio_format`,
    /// `sample_rate` and `num_channels`; `language_hints` is optional and, when
    /// present, carries the ISO-639-1 code the provider expects.
    static func configJSON(
        model: String, language: String?, sampleRate: Int, keywords: [String] = [], diarize: Bool = false
    ) -> String? {
        var payload = configPayload(
            model: model, language: language, sampleRate: sampleRate, keywords: keywords
        )
        if diarize { payload["enable_speaker_diarization"] = true }
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    /// Broken out from `configJSON` so tests can assert the exact configuration
    /// fields (model, sample rate, language hint) without decoding JSON.
    static func configPayload(
        model: String, language: String?, sampleRate: Int, keywords: [String] = []
    ) -> [String: Any] {
        var payload: [String: Any] = [
            "model": model,
            "audio_format": "pcm_s16le",
            "sample_rate": sampleRate,
            "num_channels": 1
        ]
        if let language = TranscriptionLanguageCatalog.providerLanguage(for: language ?? "") {
            payload["language_hints"] = [language.localeLanguageCode]
        }
        let terms = TranscriptionKeywordPolicy.budgeted(keywords, maximumBytes: 7_500)
        if !terms.isEmpty { payload["context"] = ["terms": terms] }
        return payload
    }

    /// Decodes one Soniox response frame, or `nil` for a payload that is not a
    /// Soniox response object (a keepalive echo, a fragment, or malformed JSON)
    /// so a stray frame never fails a live recording.
    static func parse(_ json: String) -> SonioxLiveFrame? {
        guard let data = json.data(using: .utf8),
              let response = try? JSONDecoder().decode(SonioxLiveResponse.self, from: data) else {
            return nil
        }
        return SonioxLiveFrame(response)
    }
}

/// One decoded Soniox response, folded into the pieces the client acts on.
///
/// Soniox streams token batches: `is_final` tokens are confirmed and sent
/// exactly once, non-final tokens are provisional and re-sent (revised) on every
/// response until they stabilise. `<fin>` marks a manual finalization completing
/// and `<end>` marks a detected endpoint; both are always final and are signals,
/// not display text. `finished` marks the end-of-stream response, after which
/// the server closes the socket.
struct SonioxLiveFrame: Equatable, Sendable {
    /// Concatenated text of the `is_final` tokens in this frame, excluding the
    /// `<fin>`/`<end>` markers. Tokens carry their own surrounding whitespace.
    var newFinalText = ""
    /// Concatenated text of the non-final tokens in this frame. These replace
    /// the previous frame's non-final tail rather than extending the finals.
    var nonFinalText = ""
    /// The `is_final` and provisional tokens with their speaker, for speaker labels.
    var finalPieces: [SpeakerDiarization.Piece] = []
    var nonFinalPieces: [SpeakerDiarization.Piece] = []
    /// A `<fin>` or `<end>` marker was present: the preceding tokens are now
    /// committed.
    var finalized = false
    /// The end-of-stream response; the server closes the socket after it.
    var finished = false
    /// A provider error frame carried an `error_code`.
    let errorCode: Int?

    init(_ response: SonioxLiveResponse) {
        errorCode = response.errorCode
        for token in response.tokens ?? [] {
            switch token.text {
            case SonioxLiveFrame.finalizeMarker, SonioxLiveFrame.endpointMarker:
                finalized = true
            default:
                let piece = SpeakerDiarization.Piece(speaker: token.speaker, text: token.text)
                if token.isFinal == true {
                    newFinalText.append(token.text)
                    finalPieces.append(piece)
                } else {
                    nonFinalText.append(token.text)
                    nonFinalPieces.append(piece)
                }
            }
        }
        finished = response.finished == true
    }

    /// `{"text":"<fin>","is_final":true}` — a manual `finalize` completed.
    static let finalizeMarker = "<fin>"
    /// `{"text":"<end>","is_final":true}` — a detected endpoint closed a segment.
    static let endpointMarker = "<end>"
}

/// The subset of a Soniox response the live client reads. `tokens` is absent on
/// some control acknowledgements; `finished` only appears on the end-of-stream
/// frame; the `error_*` fields only appear on an error frame.
struct SonioxLiveResponse: Decodable {
    let tokens: [SonioxLiveToken]?
    let finished: Bool?
    let errorCode: Int?

    private enum CodingKeys: String, CodingKey {
        case tokens
        case finished
        case errorCode = "error_code"
    }
}

struct SonioxLiveToken: Decodable {
    let text: String
    let isFinal: Bool?
    /// Present when `enable_speaker_diarization` is on.
    let speaker: String?

    private enum CodingKeys: String, CodingKey {
        case text
        case isFinal = "is_final"
        case speaker
    }
}

/// Streaming errors specific to Soniox. Missing/invalid keys, an unbuildable URL
/// and a stalled transport reuse the shared `StreamingClientError` so the app's
/// alerts stay consistent across providers.
public enum SonioxStreamingError: LocalizedError, Equatable {
    case connectionFailed
    case invalidSampleRate(Int)
    case server(code: Int, message: String)

    public var errorDescription: String? {
        switch self {
        case .connectionFailed:
            return "Failed to establish a streaming connection to Soniox."
        case .invalidSampleRate(let rate):
            return "The Soniox audio sample rate (\(rate) Hz) is invalid."
        case .server(let code, let message):
            return "Soniox reported a streaming error (\(code)): \(message)"
        }
    }
}
