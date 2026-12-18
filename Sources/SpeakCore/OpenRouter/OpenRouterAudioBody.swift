import Foundation

/// Only the final, replayable JSON body grows with the file. Encode the small envelope
/// normally so that quotes and escapes in provider identifiers or prompts stay intact.
enum OpenRouterAudioBody {
    case transcription(model: String, language: String?)
    case chat(model: String, prompt: String)

    func encode(
        format: String, limit: Int64, chunkSize: Int = 64 * 1024,
        read: (Int) throws -> Data?
    ) throws -> Data {
        let marker = UUID().uuidString
        let envelope = try envelope(format: format, marker: marker)
        guard let slot = envelope.range(of: Data(marker.utf8)) else { throw OpenRouterAudioError.invalidInput }
        var body = Data(envelope[..<slot.lowerBound])
        var tail = Data()
        let total = try Self.forEachChunk(limit: limit, chunkSize: chunkSize, read: read) { chunk in
            // A short read need not end on a Base64 triplet. Only pad once, at EOF.
            tail.append(chunk)
            let end = tail.count - tail.count % 3
            body.append(tail.prefix(end).base64EncodedData())
            tail = Data(tail.dropFirst(end))
        }
        if case .transcription = self, total == 0 {
            throw OpenRouterAudioError.invalidInput
        }
        body.append(tail.base64EncodedData())
        body.append(envelope[slot.upperBound...])
        return body
    }

    private func envelope(format: String, marker: String) throws -> Data {
        switch self {
        case .transcription(let model, let language):
            return try JSONEncoder().encode(OpenRouterTranscriptionRequest(
                model: model, inputAudio: .init(data: marker, format: format), language: language
            ))
        case .chat(let model, let prompt):
            return try JSONEncoder().encode(OpenRouterAudioTranscriptionRequest(
                model: model, temperature: 0,
                messages: [.init(role: "user", content: [.text(prompt), .inputAudio(data: marker, format: format)])],
                stream: false
            ))
        }
    }

    @discardableResult static func forEachChunk(
        limit: Int64, chunkSize: Int = 64 * 1024,
        read: (Int) throws -> Data?, consume: (Data) -> Void
    ) throws -> Int64 {
        guard limit >= 0 else { throw OpenRouterClientError.audioFileTooLarge(fileSize: 0, limit: limit) }
        var total: Int64 = 0
        while true {
            try Task.checkCancellation()
            let remaining = limit - total
            // Read one extra byte at the limit, even if the file grew after stat.
            let count = remaining >= chunkSize ? chunkSize : Int(remaining) + 1
            guard let chunk = try read(count), !chunk.isEmpty else { return total }
            total += Int64(chunk.count)
            guard total <= limit else {
                throw OpenRouterClientError.audioFileTooLarge(fileSize: total, limit: limit)
            }
            consume(chunk)
        }
    }
}
