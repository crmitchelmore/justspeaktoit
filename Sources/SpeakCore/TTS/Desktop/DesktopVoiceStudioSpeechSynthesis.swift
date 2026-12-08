import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Desktop playback adapter for a local voice studio.
///
/// The studio protocol and its errors live in `VoiceStudioAPI`. This records
/// usage and returns the WAV the host plays.
struct DesktopVoiceStudioSpeechSynthesis: Sendable {
    let session: URLSession

    func synthesize(
        _ source: VoiceOutputSourceSnapshot,
        voice: VoiceStudioVoice,
        configuration: VoiceStudioConfiguration?,
        language: String?,
        credential: @Sendable () async throws -> String
    ) async throws -> Data {
        try Task.checkCancellation()
        guard let configuration else { throw VoiceStudioError.disabled }
        let apiKey = try await credential()
        try Task.checkCancellation()
        let capture = VoiceSynthesisUsage.capture
        let desktopVoice = DesktopSpeechVoice.studio(voice)
        let ticket = capture.map {
            $0.begin(voice: desktopVoice, inputCharacters: source.text.unicodeScalars.count, usesSSML: false)
        }
        do {
            let wav = try await VoiceStudioAPI.synthesizeReading(
                text: source.text, voice: voice, configuration: configuration,
                apiKey: apiKey, language: language, session: session)
            try Task.checkCancellation()
            let audio: DeepgramSpeechAudio
            do {
                audio = try DeepgramSpeechWAV.canonical(wav, sampleRate: VoiceStudioWAV.canonicalSampleRate)
            } catch {
                throw VoiceStudioError.invalidResponse(
                    kind: voice.studioKind, detail: "Read Aloud could not play the studio audio.")
            }
            if let ticket { capture?.finish(ticket, outcome: .completed, audioDuration: audio.duration) }
            return audio.wav
        } catch {
            if let ticket {
                capture?.finish(ticket, outcome: error is CancellationError ? .cancelled : .failed)
            }
            throw error
        }
    }
}
