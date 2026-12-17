#if canImport(CWindowsSupport)
import CWindowsSupport
#else
import CLinuxSupport
#endif
import Foundation
import SpeakCore
import SpeakDesktop
import SpeakDesktopHost

/// Native editors select a key, not a global key recorder: the desktop may
/// already be grabbing the very chord the user wants to change.
package final class DesktopNativeTranscriptionEditor: @unchecked Sendable {
    private let lock = NSLock()
    private var snapshot: DesktopTranscriptionHotKeys?
    private var revision: UInt64 = 0

    package init() {}

    package func reserves(_ chord: DesktopShortcutWindowsChord) -> Bool {
        lock.withLock { snapshot?.rows.contains { $0.registration == chord } == true }
    }

    package func present(
        _ saved: DesktopTranscriptionHotKeys, notes: [Int: String] = [:],
        context: UnsafeMutableRawPointer, callback: @escaping JSTITranscriptionEditCallback
    ) -> Bool {
        let version = lock.withLock {
            if snapshot != saved {
                snapshot = saved
                revision &+= 1
            }
            return revision
        }
        let strings = DesktopNativeStrings()
        let rows = saved.rows.enumerated().map { index, row in
            let note = row.refusal ?? notes[index]
            return JSTITranscriptionHotKey(
                title: strings.add(row.title + (note.map { " — \($0)" } ?? "")),
                modifiers: row.chord?.modifiers ?? 0, virtual_key: row.chord?.virtualKey ?? 0,
                enabled: row.registration == nil ? 0 : 1
            )
        }
        let keys = DesktopShortcutWindowsChord.transcriptionKeys.map { key in
            let name = DesktopShortcutWindowsChord(modifiers: 0, virtualKey: key).keyName
            return JSTITranscriptionHotKey(title: strings.add(name), modifiers: 0, virtual_key: key, enabled: 1)
        }
        return withExtendedLifetime(strings) {
            jsti_window_set_transcription_hotkeys(
                version, rows, rows.count, keys, keys.count, callback, context
            ) == 0
        }
    }

    /// Check immediately so a refused edit stays in the native editor. The
    /// controller checks the snapshot again when the ordered save runs.
    package func submit<Holder: DesktopNativeEventHolder>(
        _ edit: JSTITranscriptionEdit, holder: Holder, error buffer: UnsafeMutablePointer<CChar>?, capacity: Int,
        refresh: @escaping @Sendable () async throws -> Void
    ) -> Int32 {
        do {
            guard let base = lock.withLock({ revision == edit.revision ? snapshot : nil }) else {
                throw DesktopHostError(message: "Saved shortcuts changed. Reopen the editor before saving.")
            }
            let value = try base.editing(
                index: Int(edit.index), modifiers: edit.modifiers, virtualKey: edit.virtual_key
            )
            let controller = holder.controller
            holder.enqueueSettings {
                do {
                    try await controller.saveTranscriptionHotKeys(value, replacing: base)
                    Holder.Platform.update("Additional transcription hotkeys saved.")
                } catch {
                    Holder.Platform.update("Could not save transcription hotkeys: \(error.localizedDescription)")
                }
                do {
                    try await refresh()
                } catch {
                    Holder.Platform.update("Could not refresh transcription hotkeys: \(error.localizedDescription)")
                }
            }
            return 0
        } catch {
            DesktopNativeStrings.copy(error.localizedDescription, into: buffer, capacity: capacity)
            return -1
        }
    }
}
