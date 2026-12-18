#if os(iOS)
import SpeakCore
import SwiftUI

/// Local › Downloaded Model rows on the Transcription page: which downloaded
/// model transcribes recordings, and a warning when it isn't downloaded yet.
struct IOSDownloadedModelPicker: View {
    @ObservedObject private var readiness = IOSLocalModelReadiness.shared
    @ObservedObject private var manager = IOSLocalModelManager.shared
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        Picker("Batch model", selection: selection) {
            ForEach(manager.models(for: .batch), id: \.id) { model in
                HStack {
                    Text(model.displayName)
                    Spacer()
                    if manager.state(for: model) != .installed {
                        Text("Not downloaded").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
                .tag(model.id)
            }
        }
        .pickerStyle(.navigationLink)
        .disabled(readiness.phase == .loading)
        .accessibilityIdentifier("downloadedTranscriptionModelPicker")

        if let model = IOSLocalTranscriptionModels.model(for: settings.batchTranscriptionModel),
           manager.state(for: model) != .installed {
            Label(
                "Download \(model.displayName) in Downloaded Models below before recording.",
                systemImage: "exclamationmark.triangle"
            )
            .foregroundStyle(.orange)
            .font(.caption)
            .accessibilityIdentifier("downloadedModelMissingWarning")
        }

        SettingsFootnote(
            "Transcribes each recording on \(DeviceCopy.thisDevice) when you stop, with no API key. "
                + "If the model isn't downloaded, transcription stops rather than uploading audio."
        )
    }

    private var selection: Binding<String> {
        Binding(
            get: { WhisperKitHuggingFaceModels.normalizedModelID(settings.batchTranscriptionModel) },
            set: { identifier in
                guard let model = manager.models(for: .batch).first(where: { $0.id == identifier }) else { return }
                if manager.state(for: model) == .installed {
                    Task { await readiness.use(model, settings: settings) }
                } else {
                    readiness.release()
                    settings.selectDownloadedTranscriptionModel(identifier)
                }
            }
        )
    }
}

/// Rows of Settings › Transcription › Downloaded Models: every downloadable
/// Whisper model with its size, state and actions, then a Hugging Face import.
struct IOSDownloadedModelsList: View {
    let mode: IOSTranscriptionMode
    @ObservedObject private var readiness = IOSLocalModelReadiness.shared
    @ObservedObject private var manager = IOSLocalModelManager.shared
    @ObservedObject private var settings = AppSettings.shared
    @State private var importRepository = ""
    @State private var importModelName = ""
    @State private var showingImport = false
    @State private var errorMessage: String?

    var body: some View {
        if !manager.engineAvailable {
            Label("Downloaded models aren't available in this build.", systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.orange)
                .accessibilityIdentifier("downloadedModelsUnavailable")
        }

        ForEach(manager.models(for: mode), id: \.id) { model in
            if manager.state(for: model) == .installed {
                IOSDownloadReferenceLabel(identifier: model.id, settings: settings)
            }
            IOSDownloadedModelRow(
                model: model,
                state: manager.state(for: model),
                sizeBytes: manager.installedSizeBytes(model),
                isRecommended: manager.isRecommended(model),
                isSelected: isActive(model),
                isImported: manager.isImported(model),
                preparation: readiness.phase(for: model.id), busy: readiness.phase == .loading,
                actions: actions(for: model)
            )
        }

        if mode == .batch { importer }

        SettingsFootnote(
            mode == .streaming
                ? "Download once, then tap Use. The first load can take a minute. Dictation works offline."
                : "Use loads the model and releases the previous one. Imports must be WhisperKit Core ML models."
        )
        .onAppear { manager.refresh() }
        .alert(
            "Downloaded Models",
            isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }),
            actions: { Button("OK", role: .cancel) {} },
            message: { Text(errorMessage ?? "") }
        )
    }

    private var importer: some View {
        DisclosureGroup("Import from Hugging Face", isExpanded: $showingImport) {
            TextField("Repository, e.g. argmaxinc/whisperkit-coreml", text: $importRepository)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityLabel("Hugging Face repository")
                .accessibilityIdentifier("downloadedModelImportRepository")
            TextField("Model folder, e.g. openai_whisper-base", text: $importModelName)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityLabel("Model folder name")
                .accessibilityIdentifier("downloadedModelImportName")
            Button("Add Model") { importModel() }
                .disabled(
                    importRepository.trimmingCharacters(in: .whitespaces).isEmpty
                        || importModelName.trimmingCharacters(in: .whitespaces).isEmpty
                )
                .accessibilityIdentifier("downloadedModelImportButton")
        }
        .accessibilityIdentifier("downloadedModelImportDisclosure")

    }

    private func isActive(_ model: LocalTranscriptionModel) -> Bool {
        settings.transcriptionMode == mode
            && WhisperKitHuggingFaceModels.normalizedModelID(settings.localSelectionID)
            .caseInsensitiveCompare(model.id) == .orderedSame
    }

    private func actions(for model: LocalTranscriptionModel) -> IOSDownloadedModelRow.Actions {
        IOSDownloadedModelRow.Actions(
            download: { manager.download(model) },
            cancel: { manager.cancelDownload(model) },
            use: { Task { await readiness.use(model, settings: settings) } },
            remove: {
                perform { manager.isImported(model) ? try manager.removeImport(model) : try manager.remove(model) }
            }
        )
    }

    private func importModel() {
        perform {
            let model = try manager.importModel(repoID: importRepository, modelName: importModelName)
            importRepository = ""
            importModelName = ""
            showingImport = false
            AccessibilityNotification.Announcement("Added \(model.displayName)").post()
        }
    }

    private func perform(_ action: () throws -> Void) {
        do {
            try action()
            settings.objectWillChange.send()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// One model: name, size, state and the actions that state allows.
struct IOSDownloadedModelRow: View {
    /// What the row shows of a downloaded transcription or cleanup model.
    struct Model {
        let id: String
        let displayName: String
        let approximateSizeMB: Int
        var isTranscription = false
    }

    struct Actions {
        let download: () -> Void
        let cancel: () -> Void
        let use: () -> Void
        let remove: () -> Void
    }

    let model: Model
    let state: IOSLocalModelInstallState
    let sizeBytes: Int64?
    let isRecommended: Bool
    let isSelected: Bool
    let isImported: Bool
    let actions: Actions
    var preparation: IOSLocalModelReadiness.Phase?
    var busy = false

    init(
        model: Model, state: IOSLocalModelInstallState, sizeBytes: Int64?, isRecommended: Bool, isSelected: Bool,
        isImported: Bool, actions: Actions
    ) {
        self.model = model
        self.state = state
        self.sizeBytes = sizeBytes
        self.isRecommended = isRecommended
        self.isSelected = isSelected
        self.isImported = isImported
        self.actions = actions
    }

    init(
        model: LocalTranscriptionModel, state: IOSLocalModelInstallState, sizeBytes: Int64?, isRecommended: Bool,
        isSelected: Bool, isImported: Bool, preparation: IOSLocalModelReadiness.Phase?, busy: Bool, actions: Actions
    ) {
        self.init(
            model: Model(
                id: model.id, displayName: model.displayName, approximateSizeMB: model.approximateSizeMB,
                isTranscription: true
            ),
            state: state, sizeBytes: sizeBytes, isRecommended: isRecommended, isSelected: isSelected,
            isImported: isImported, actions: actions
        )
        self.preparation = preparation
        self.busy = busy
    }

    /// Stable automation suffix: `local/whisperkit/base` → `local-whisperkit-base`.
    static func identifierSuffix(for model: Model) -> String {
        model.id.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
    }

    private var suffix: String { Self.identifierSuffix(for: model) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.displayName)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(statusIsError ? .red : .secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(model.displayName)
                .accessibilityValue(detail.replacingOccurrences(of: " · ", with: ", "))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityIdentifier("downloadedModelRow.\(suffix)")
                Spacer()
                if isSelected && state == .installed {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.primary)
                        .accessibilityHidden(true)
                }
            }
            if model.id == FluidAudioLocalModels.parakeetEOUID {
                Text("English · Live text, with automatic pauses between phrases.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if model.id == FluidAudioLocalModels.cohereTranscribeNanoID {
                Text("Detects 14 languages on device. Your transcript appears when you stop recording.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if model.id == FluidAudioLocalModels.cohereTranscribeID {
                Text("Cohere 2B needs iOS 18 or later. The first load can take minutes and use a lot of memory. "
                    + "Keep Just Speak open. If memory is tight, try Cohere Nano.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if case let .failed(message) = preparation {
                Text(message).font(.footnote).foregroundStyle(.red)
                    .accessibilityIdentifier("downloadedModelLoadError.\(suffix)")
            }
            if case .downloading(let fraction) = state {
                ProgressView(value: fraction)
                    .accessibilityLabel("Download progress for \(model.displayName)")
                    .accessibilityValue("\(Int((fraction * 100).rounded())) percent")
                    .accessibilityIdentifier("downloadedModelProgress.\(suffix)")
            }
            buttons
        }
        .padding(.vertical, 2)
        .onChange(of: state) { _, newState in
            announce(newState)
        }
        .onChange(of: preparation) { _, phase in
            guard let phase else { return }
            switch phase {
            case .loading: AccessibilityNotification.Announcement("Loading \(model.displayName)").post()
            case .ready: AccessibilityNotification.Announcement("\(model.displayName) is ready").post()
            case let .failed(reason): AccessibilityNotification.Announcement(reason).post()
            }
        }
    }

    @ViewBuilder
    private var buttons: some View {
        HStack(spacing: 16) {
            switch state {
            case .notInstalled, .failed:
                Button("Download") { actions.download() }
                    .accessibilityLabel("Download \(model.displayName)")
                    .accessibilityIdentifier("downloadedModelDownload.\(suffix)")
            case .downloading:
                Button("Cancel") { actions.cancel() }
                    .accessibilityLabel("Cancel downloading \(model.displayName)")
                    .accessibilityIdentifier("downloadedModelCancel.\(suffix)")
            case .installed:
                if preparation == .loading {
                    ProgressView(readinessMessage)
                        .accessibilityLabel("Loading \(model.displayName) into memory")
                        .accessibilityIdentifier("downloadedModelLoading.\(suffix)")
                } else if !isSelected || (model.isTranscription && preparation != .ready) {
                    Button(useTitle) { actions.use() }
                        .disabled(busy)
                        .accessibilityLabel("\(useTitle) \(model.displayName)")
                        .accessibilityIdentifier("downloadedModelUse.\(suffix)")
                }
            }
            if preparation != .loading, state == .installed || (isImported && !isDownloading) {
                Button(isImported ? "Remove Import" : "Remove", role: .destructive) { actions.remove() }
                    .accessibilityLabel("Remove \(model.displayName)")
                    .accessibilityIdentifier("downloadedModelRemove.\(suffix)")
            }
        }
        // Separate tap targets inside one List row.
        .buttonStyle(.borderless)
        .font(.callout)
    }

    private var readinessMessage: String {
        IOSLocalModelReadiness.shared.unloadingName == nil ? "Loading…" : "Switching models…"
    }

    private var useTitle: String {
        if case .failed = preparation { return "Retry loading" }
        return isSelected ? "Load" : "Use"
    }

    private var isDownloading: Bool {
        if case .downloading = state { return true }
        return false
    }

    private var statusIsError: Bool {
        if case .failed = state { return true }
        return false
    }

    private var sizeText: String {
        if let sizeBytes, sizeBytes > 0 {
            return ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
        }
        guard model.approximateSizeMB > 0 else { return "Size unknown" }
        return "About " + ByteCountFormatter.string(
            fromByteCount: Int64(model.approximateSizeMB) * 1_000_000, countStyle: .file
        )
    }

    private var stateText: String {
        switch state {
        case .notInstalled: return "Not downloaded"
        case .downloading(let fraction):
            return fraction >= 1 ? "Verifying files…" : "Downloading \(Int(fraction * 100))%"
        case .installed:
            if preparation == .ready { return isSelected ? "Selected · Ready" : "Ready" }
            if preparation == .loading { return "Loading into memory" }
            if isSelected && !model.isTranscription { return "Selected · Loads when you polish" }
            if isSelected { return "Selected · Not loaded" }
            return "Downloaded"
        case .failed(let message): return "Failed: \(message)"
        }
    }

    private var detail: String {
        var parts = [sizeText, stateText]
        if model.isTranscription {
            parts.insert(IOSLocalTranscriptionModels.mode(for: model.id).displayName, at: 0)
        }
        if !isRecommended { parts.append("May be slow on \(DeviceCopy.thisDevice)") }
        return parts.joined(separator: " · ")
    }

    private func announce(_ newState: IOSLocalModelInstallState) {
        switch newState {
        case .installed:
            AccessibilityNotification.Announcement("\(model.displayName) downloaded").post()
        case .failed:
            AccessibilityNotification.Announcement("\(model.displayName) download failed").post()
        case .notInstalled, .downloading:
            break
        }
    }
}
#endif
