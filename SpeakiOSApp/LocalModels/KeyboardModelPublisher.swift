#if IOS_KEYBOARD_WEB_CAPTURE
import AVFoundation
import FluidAudio
import Foundation
import SpeakCore
import SpeakiOSLib

/// Publish only completed Parakeet downloads. An APFS copy can share disk
/// blocks with the original. A failed copy leaves the app download intact.
actor KeyboardModelPublisher {
    static let shared = KeyboardModelPublisher()

    @MainActor
    static func foreground() {
        guard #available(iOS 26, *) else { return }
        let granted = AVAudioApplication.shared.recordPermission == .granted
        if KeyboardLocalDictation.microphoneGranted != granted {
            KeyboardLocalDictation.microphoneGranted = granted
            KeyboardHandoffSignal.postStatusChanged()
        }
        Task(priority: .utility) { await shared.refresh() }
    }

    func refresh() {
        for model in KeyboardLocalDictation.Model.allCases where model != .apple {
            guard let target = KeyboardLocalDictation.directory(for: model) else { continue }
            let descriptor = model == .parakeetV2
                ? FluidAudioLocalModels.parakeetTDTv2 : FluidAudioLocalModels.parakeetTDTv3
            guard let engine = IOSLocalTranscriptionEngines.current else { return }
            if !engine.isInstalled(descriptor) {
                try? FileManager.default.removeItem(at: target)
                continue
            }
            guard !KeyboardLocalDictation.isPublished(model) else { continue }
            let folder = model == .parakeetV2 ? Repo.parakeetV2.folderName : Repo.parakeetV3.folderName
            let source = IOSLocalModelsDirectory.root().appendingPathComponent("FluidAudio", isDirectory: true)
                .appendingPathComponent(folder, isDirectory: true)
            publish(model, from: source, to: target, stillInstalled: { engine.isInstalled(descriptor) })
        }
    }

    private func publish(
        _ model: KeyboardLocalDictation.Model, from source: URL, to target: URL,
        stillInstalled: () -> Bool
    ) {
        let parent = target.deletingLastPathComponent()
        let staging = parent.appendingPathComponent(".stage-" + model.rawValue, isDirectory: true)
        let manager = FileManager.default
        do {
            try IOSLocalModelsDirectory.prepare(parent)
            try? manager.removeItem(at: staging)
            try manager.copyItem(at: source, to: staging)
            defer { try? manager.removeItem(at: staging) }
            guard stillInstalled() else { return }
            try Data(model.identifier.utf8).write(to: staging.appendingPathComponent("installed.id"), options: .atomic)
            if manager.fileExists(atPath: target.path) { try manager.removeItem(at: target) }
            try manager.moveItem(at: staging, to: target)
            KeyboardHandoffSignal.postStatusChanged()
        } catch {
            try? manager.removeItem(at: staging)
            // The next foreground entry retries. In the meantime the keyboard
            // can still use the app session or the separate Apple profile.
        }
    }

    nonisolated static func invalidate(_ descriptor: LocalTranscriptionModel) {
        guard let model = KeyboardLocalDictation.Model.allCases.first(where: { $0.identifier == descriptor.id }),
              let target = KeyboardLocalDictation.directory(for: model) else { return }
        try? FileManager.default.removeItem(at: target.appendingPathComponent("installed.id"))
        KeyboardHandoffSignal.postStatusChanged()
        Task(priority: .utility) { await shared.refresh() }
    }
}
#endif
