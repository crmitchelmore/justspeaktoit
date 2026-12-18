import Foundation
#if canImport(AVFoundation) && !SPEAK_PORTABLE_CORE
import AVFoundation
#endif

/// Local decoder evidence is not a promise that a remote API accepts this codec.
package struct AudioImportPreview: Sendable {
    package let duration: TimeInterval?
    let channels: Int?
    let codec: String?
    let decodable: Bool

    package init(duration: TimeInterval = 0, channels: Int = 0, codec: String? = nil, decodable: Bool = false) {
        self.duration = duration.isFinite && duration > 0 ? duration : nil
        self.channels = channels > 0 ? channels : nil
        self.codec = codec
        self.decodable = decodable
    }

    #if canImport(AVFoundation) && !SPEAK_PORTABLE_CORE
    package static func inspect(_ url: URL) async -> Self {
        await Task.detached(priority: .userInitiated) {
            guard let file = try? AVAudioFile(forReading: url) else { return Self() }
            let format = file.fileFormat
            var identifier = format.streamDescription.pointee.mFormatID.bigEndian
            let codec = withUnsafeBytes(of: &identifier) { bytes -> String? in
                guard bytes.allSatisfy({ (32...126).contains($0) }) else { return nil }
                return String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .whitespaces)
            }
            return Self(
                duration: Double(file.length) / file.processingFormat.sampleRate,
                channels: Int(format.channelCount), codec: codec, decodable: true
            )
        }.value
    }
    #endif

    func estimate(model: String) -> String {
        if TranscriptionPricing.isFree(model) { return "No on-device usage fee" }
        guard let duration, let micros = TranscriptionPricing.importRateMicrosPerHour(modelID: model) else {
            return "Unknown"
        }
        let cost = Decimal(duration) * Decimal(micros) / 3_600_000_000
        let amount = cost < Decimal(1) / 10_000 ? "<$0.0001" : TranscriptionPricing.formatted(cost)
        return "≈ \(amount) USD"
    }

    package func message(filename: String, file: URL, model: String, cleanup: String? = nil) -> String {
        let ext = file.pathExtension.lowercased()
        let durationText = duration.map { String(format: "%.1f s", $0) } ?? "unknown"
        let container = Self.container(file) ?? "\(ext.uppercased()) (file extension)"
        let format = [container, codec].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        let provider = CloudSharingConsent.request(forModel: model, purpose: .batchTranscription)?.provider.displayName
        let local = TranscriptionPricing.isFree(model)
        let name = ModelCatalog.friendlyName(for: model)
        let destination = local ? "On device" : provider ?? "Cloud"
        var lines = [
            filename,
            "Duration: \(durationText) · Channels: \(channels.map(String.init) ?? "unknown")",
            "Format: \(format.isEmpty ? "unknown" : format)",
            "Local decoding: \(decodable ? "available" : "not verified")",
            "Destination: \(destination) — \(name)",
            compatibility(model: model, file: file),
            "Transcription: \(estimate(model: model)) (list prices reviewed \(TranscriptionPricing.lastReviewed))"
        ]
        if let cleanup {
            let remote = CloudSharingConsent.request(forModel: cleanup, purpose: .postProcessing)
            lines.append(remote.map { "Cleanup: \($0.provider.displayName) — cost unknown" } ?? "Cleanup: on device")
        }
        if !local { lines.append("Minimum charges and extras such as speaker labels are not included.") }
        return lines.joined(separator: "\n")
    }

    /// A short signature check also works when no local decoder is installed.
    private static func container(_ file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 12) else { return nil }
        if data.starts(with: "RIFF".utf8), data.dropFirst(8).starts(with: "WAVE".utf8) { return "WAV" }
        if data.starts(with: "OggS".utf8) { return "Ogg" }
        if data.starts(with: "fLaC".utf8) { return "FLAC" }
        if data.starts(with: "caff".utf8) { return "CAF" }
        if data.starts(with: "FORM".utf8), data.dropFirst(8).starts(with: "AIF".utf8) { return "AIFF" }
        if data.dropFirst(4).starts(with: "ftyp".utf8) { return "MPEG-4" }
        if data.starts(with: [0x1A, 0x45, 0xDF, 0xA3]) { return "WebM / Matroska" }
        if data.starts(with: "ID3".utf8) { return "MPEG audio (ID3)" }
        return nil
    }

    private func compatibility(model: String, file: URL) -> String {
        if TranscriptionPricing.isFree(model) { return "Needs a local decoder; no audio upload." }
        let ext = file.pathExtension.lowercased()
        if let requirement = conversionRequirement(model: model) { return requirement }
        if let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           let limit = uploadLimit(model: model), size > limit {
            return "Incompatible: exceeds the \(limit) byte upload limit."
        }
        let supported: Bool
        if let provider = FileSpeechProvider.provider(for: model) {
            supported = provider.uploadFormats.contains(ext)
        } else if AlibabaSpeechModels.batchIDs.contains(model) {
            supported = AlibabaBatchTranscriptionClient.inputFormats.contains(ext)
        } else if model == XAISpeechToText.batchCatalogID {
            supported = XAISpeechToText.containerMIMETypes[ext] != nil
        } else if OpenRouterTranscriptionSelection.modelID(from: model) != nil {
            supported = OpenRouterAudioClient.inputFormats.contains(ext)
        } else if OpenRouterInlineAudioTranscriptionClient.batchCatalogIDs.contains(model) {
            supported = OpenRouterInlineAudioTranscriptionClient.knownAudioInputFormat(for: file) != nil
        } else {
            return "App can import this container. Provider codec support is unverified."
        }

        return supported ? "Upload format supported; codec unverified."
            : "Incompatible upload format. Choose another file."
    }

    private func uploadLimit(model: String) -> Int? {
        if FileSpeechProvider.provider(for: model) != nil { return FileSpeechBatchClient.maximumAudioBytes }
        if AlibabaSpeechModels.batchIDs.contains(model) { return AlibabaBatchTranscriptionClient.maximumAudioBytes }
        if model == XAISpeechToText.batchCatalogID { return XAISpeechToText.maximumUploadBytes }
        if OpenRouterTranscriptionSelection.modelID(from: model) != nil { return 25 * 1024 * 1024 }
        if OpenRouterInlineAudioTranscriptionClient.batchCatalogIDs.contains(model) {
            return Int(OpenRouterInlineAudioTranscriptionClient.defaultMaximumInlineAudioBytes)
        }
        return nil
    }

    private func conversionRequirement(model: String) -> String? {
        if OpenRouterInlineAudioTranscriptionClient.requiresCanonicalPCM16WAV(model: model) {
            if let duration, duration > 20 * 60 { return "Incompatible: Inkling accepts up to 20 minutes." }
        } else if model == MetaMuseVoiceTranscribe.batchCatalogID || AzureTranscriptionModels.batchIDs.contains(model) {
            if let duration, duration > MetaMuseVoiceTranscribe.maximumAudioDuration {
                return "Incompatible: this route accepts up to 10 minutes."
            }
        } else {
            return nil
        }
        return "This route needs 16 kHz mono PCM WAV or local conversion."
    }
}
