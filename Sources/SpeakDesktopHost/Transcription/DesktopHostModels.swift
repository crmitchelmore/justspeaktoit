import Foundation
import SpeakCore
import SpeakDesktop

/// The process-wide model slots every desktop host presents. Slot indices are
/// stable for the life of the process, so native callbacks may carry them.
package enum DesktopHostModels {
    private final class Storage: @unchecked Sendable {
        let lock = NSLock()
        var streamingQualified = true
        var local: [ModelCatalog.Option] = []
        var localLive: [ModelCatalog.Option] = []
        var slots = DesktopModelSlots(live: DesktopLiveTranscription.liveModels)
        /// Install state shown after each local model's name.
        var localLabels: [String: String] = [:]
    }
    private static let storage = Storage()

    /// Whether this host's live WebSocket transport passed its runtime probes.
    /// Unqualified hosts offer batch models only.
    package static var streamingQualified: Bool { storage.lock.withLock { storage.streamingQualified } }

    /// Call once at startup, before anything reads the catalogue. `local` lists
    /// the on-device models this host's runtime can serve and `localLive` the
    /// ones it can stream; nil keeps the current list (none by default).
    package static func configure(
        streamingQualified: Bool, local: [ModelCatalog.Option]? = nil, localLive: [ModelCatalog.Option]? = nil
    ) {
        storage.lock.withLock {
            storage.streamingQualified = streamingQualified
            if let local { storage.local = local }
            if let localLive { storage.localLive = localLive }
            storage.slots = DesktopModelSlots(
                live: streamingQualified ? DesktopLiveTranscription.liveModels : [], local: storage.local,
                localLive: storage.localLive
            )
        }
    }

    package static var live: [ModelCatalog.Option] { streamingQualified ? DesktopLiveTranscription.liveModels : [] }
    /// On-device models; empty on hosts without a local runtime.
    package static var local: [ModelCatalog.Option] { storage.lock.withLock { storage.local } }
    /// On-device models this host streams in process; empty unless configured.
    /// They need no network, so they do not depend on `streamingQualified`.
    package static var localLive: [ModelCatalog.Option] { storage.lock.withLock { storage.localLive } }

    /// Stable global slot order for captured native callbacks. Use visible for pickers.
    package static var all: [ModelCatalog.Option] { snapshot.entries.map(\.option) }
    package static var visible: [ModelCatalog.Option] {
        let state = snapshot
        return state.visibleIndices.map { state.entries[$0].option }
    }
    package static var snapshot: DesktopModelSlots { storage.lock.withLock { storage.slots } }
    /// The global slots of the saved Local batch and live choices, or -1 when
    /// a choice is not a Local slot of that kind.
    package static func localPreferenceSlots(batch: String?, live: String?) -> (batch: Int32, live: Int32) {
        let entries = snapshot.entries
        func index(_ identifier: String?, live: Bool) -> Int32 {
            guard let identifier, let index = entries.firstIndex(where: {
                $0.option.id == identifier && $0.isLocal && $0.isLive == live
            }) else { return -1 }
            return Int32(index)
        }
        return (index(batch, live: false), index(live, live: true))
    }
    /// The slots and the local install labels, read together.
    package static var labelledSnapshot: (DesktopModelSlots, [String: String]) {
        storage.lock.withLock { (storage.slots, storage.localLabels) }
    }

    /// Replaces the install state shown after local model names.
    package static func setLocalLabels(_ labels: [String: String]) {
        storage.lock.withLock { storage.localLabels = labels }
    }

    package static func appendLocal(_ options: [ModelCatalog.Option]) throws {
        try storage.lock.withLock {
            try storage.slots.appendLocal(options)
            let known = Set(storage.local.map(\.id))
            storage.local += options.filter { !known.contains($0.id) }
        }
    }

    package static func update(discovered: [OpenRouterAudioModel], retaining: [String]) throws {
        let slots = try storage.lock.withLock {
            try storage.slots.update(discovered: discovered, retaining: retaining)
            return storage.slots
        }
        DesktopHostOpenRouterBrowser.publish(.transcription(discovered: discovered, slots: slots))
    }

    package static func provider(for model: String) -> TranscriptionProviderMetadata? {
        DesktopTranscription.provider(for: model) ?? DesktopLiveTranscription.provider(forID: model)
    }

    package static func isLive(_ model: String) -> Bool { live.contains { $0.id == model } }

    /// Downloaded batch or live models; both run without a key or network.
    package static func isLocal(_ model: String) -> Bool {
        local.contains { $0.id == model } || isLocalLive(model)
    }

    package static func isLocalLive(_ model: String) -> Bool { localLive.contains { $0.id == model } }

    // Provider metadata is untrusted UI text. Bound native control labels and
    // replace embedded controls without changing canonical model identifiers.
    package static func uiText(_ value: String) -> String {
        String(String.UnicodeScalarView(value.unicodeScalars.prefix(1024).map {
            CharacterSet.controlCharacters.contains($0) ? " " : $0
        }))
    }

    /// A remote batch route through OpenRouter reads "OpenRouter › Model", as on Mac and iPhone.
    package static func label(for entry: DesktopModelSlots.Entry, localLabels: [String: String] = [:]) -> String {
        let trimmed = uiText(entry.option.displayName).trimmingCharacters(in: .whitespacesAndNewlines)
        let name = trimmed.isEmpty ? entry.option.id : trimmed
        let speakers = SpeakerDiarization.supports(modelID: entry.option.id)
            ? " \u{00B7} \(SpeakerDiarization.badge)" : ""
        let suffix = entry.isLocal ? localLabels[entry.option.id].map { " \u{2014} \($0)" } ?? ""
            : speakers + (entry.isAvailable ? "" : " (not in current catalogue)")
        return (isOpenRouterBatch(entry) ? OpenRouterModelBrowserCatalog.selectionLabel(name: name) : name) + suffix
    }

    /// Picker position of each visible global slot: direct routes first, then
    /// OpenRouter routes, each in catalogue order.
    package static func displayOrder(_ state: DesktopModelSlots) -> [Int: Int] {
        let direct = state.visibleIndices.filter { !isOpenRouterBatch(state.entries[$0]) }
        let openRouter = state.visibleIndices.filter { isOpenRouterBatch(state.entries[$0]) }
        return Dictionary(uniqueKeysWithValues: (direct + openRouter).enumerated().map { ($0.element, $0.offset) })
    }

    private static func isOpenRouterBatch(_ entry: DesktopModelSlots.Entry) -> Bool {
        !entry.isLive && !entry.isLocal
            && ModelPickerGrouping.isOpenRouter(entry.option.id, purpose: .batchTranscription)
    }
}

/// Imported audio accepted by every desktop host.
package enum DesktopHostImport {
    package static let maxAudioFileBytes = 25_000_000

    package static func validate(_ source: URL) throws {
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw DesktopHostError(message: "Choose a regular audio file to import.")
        }
        guard let size = values.fileSize, size > 0, size <= maxAudioFileBytes else {
            throw DesktopHostError(message: "Choose a non-empty audio file no larger than 25 MB.")
        }
        guard ["wav", "mp3", "mp4", "m4a", "aac", "flac", "ogg", "opus", "webm"]
            .contains(source.pathExtension.lowercased()) else {
            throw DesktopHostError(message: "Choose a WAV, MP3, MP4, M4A, AAC, FLAC, OGG, Opus or WebM audio file.")
        }
    }
}

/// Saved model choices for the Source and Mode pickers.
package struct DesktopHostModelPreferences: Sendable {
    package let batch: String?
    package let live: String?
    package let local: String?
    package let localLive: String?

    package init(batch: String?, live: String?, local: String?, localLive: String? = nil) {
        self.batch = batch
        self.live = live
        self.local = local
        self.localLive = localLive
    }
}
