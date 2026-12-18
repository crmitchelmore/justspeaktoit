import Foundation
import SpeakCore
import SpeakDesktop
import CWindowsSupport

extension WindowsNative {
    static func configureProfiles(
        _ snapshot: WindowsProfilesCoordinator.Snapshot, coordinator: WindowsProfilesCoordinator
    ) throws {
        let strings = WindowsProfileStrings()
        let catalogue = snapshot.catalogue
        let transcription = (catalogue.batchModels.map { "Batch: " + $0.displayName }
            + catalogue.liveModels.map { "Live: " + $0.displayName }).map(strings.add)
        let polish = catalogue.polishModels.map { strings.add($0.displayName) }
        let languages = catalogue.languages.map { strings.add($0.displayName) }
        let warnings = ProfileResolver(profiles: snapshot.profiles).matcherWarnings(for: .windowsExecutablePath)
        let drafts = snapshot.profiles.map { profile in
            let draft = DesktopProfileEditing.draft(for: profile, catalogue: catalogue)
            let notes = profileNotes(draft.notes, warnings: warnings[profile.id] ?? [])
            let transcription: Int32
            switch draft.transcription {
            case .appSetting: transcription = -1
            case .preserved: transcription = -2
            case .batch(let index): transcription = Int32(index)
            case .live(let index): transcription = Int32(catalogue.batchModels.count + index)
            }
            return JSTIProfileDraft(
                id: strings.add(profile.id.uuidString), name: strings.add(draft.name),
                paths: strings.add(draft.executablePaths.joined(separator: "\r\n")),
                prompt: strings.add(draft.polishPrompt), output_language: strings.add(draft.polishOutputLanguage),
                notes: strings.add(notes), transcription: transcription,
                polish_mode: draft.polishMode == .appSetting ? 0 : (draft.polishMode == .disabled ? 1 : 2),
                polish_model: profileIndex(draft.polishModel), language: profileIndex(draft.language)
            )
        }
        let status = drafts.withUnsafeBufferPointer { drafts in
            transcription.withUnsafeBufferPointer { transcription in
                polish.withUnsafeBufferPointer { polish in
                    languages.withUnsafeBufferPointer { languages in
                        jsti_window_set_profiles(
                            drafts.baseAddress, drafts.count, transcription.baseAddress, transcription.count,
                            polish.baseAddress, polish.count, languages.baseAddress, languages.count,
                            strings.add(snapshot.notice), profilesEvent,
                            coordinator.callbacks.pointer
                        )
                    }
                }
            }
        }
        withExtendedLifetime(strings) {}
        guard status == 0 else { throw WindowsNativeError(message: "App profiles could not be displayed.") }
    }

    private static func profileNotes(_ notes: [String], warnings: [String]) -> String {
        let text = (warnings.map { "At open: " + $0 } + notes).joined(separator: "\n")
        guard text.utf16.count > 65_535 else { return text }
        return String(decoding: text.utf16.prefix(65_534), as: UTF16.self) + "…"
    }

    private static func profileIndex(_ choice: DesktopProfileEditing.CatalogueChoice) -> Int32 {
        switch choice {
        case .appSetting: return -1
        case .preserved: return -2
        case .index(let value): return Int32(value)
        }
    }
}

private final class WindowsProfileStrings {
    private var pointers: [UnsafeMutablePointer<CChar>] = []
    func add(_ value: String) -> UnsafePointer<CChar>? {
        let bytes = Array(value.utf8CString)
        let pointer = UnsafeMutablePointer<CChar>.allocate(capacity: bytes.count)
        pointer.initialize(from: bytes, count: bytes.count)
        pointers.append(pointer)
        return UnsafePointer(pointer)
    }
    deinit { pointers.forEach { $0.deallocate() } }
}
