import Foundation
import SpeakCore
import SpeakDesktop
import SpeakDesktopHost
import SpeakLinuxPlatform
import CLinuxSupport

/// One listener owns all dictation keys. Changing the list does not create a
/// second gesture machine or replace the primary with an additional binding.
final class LinuxShortcuts: @unchecked Sendable {
    static let primary = DesktopShortcutLinuxChord(keysym: 0x20, modifiers: 0x4 | 0x8)
    private let lock = NSLock()
    private let worker = DesktopShortcutRegistrationQueue(label: "jsti.linux-shortcuts")
    let actions: LinuxGlobalActionShortcuts
    private let lifetime = DesktopShortcutListenerLifetime()
    private var listener: NativeCallbackContext<LinuxShortcutCallback>?
    private var chords = [primary]
    private var notes: [DesktopShortcutLinuxChord: String]?
    private var currentHint = "Checking the desktop for a global shortcut…"
    var hint: String { lock.withLock { currentHint } }

    init() {
        actions = LinuxGlobalActionShortcuts(worker: worker)
    }

    static var toggleCommand: String {
        let environment = ProcessInfo.processInfo.environment
        if let app = environment["FLATPAK_ID"], !app.isEmpty { return "flatpak run \(app)" }
        return URL(fileURLWithPath: CommandLine.arguments.first ?? "justspeaktoit").lastPathComponent
    }

    /// The initial settings arrive before the window opens. Only real chord
    /// changes should ask a Wayland user for consent again.
    func configure(_ saved: DesktopTranscriptionHotKeys, holder: LinuxEventContext) -> [Int: String] {
        let keys = saved.rows.map { $0.registration?.linuxDictationChord }
        let requested = [Self.primary] + keys.compactMap { $0 }
        return lock.withLock {
            let changed = chords != requested
            if changed {
                chords = requested
                notes = nil
            }
            // An import can swap two grabs. Retire changed actions first; the
            // dictation result refresh below admits their replacements.
            actions.configure(saved.actions, dictationReady: notes != nil, holder: holder)
            if changed, let listener {
                register(requested, listener: listener, holder: holder)
            }
            var result: [Int: String] = [:]
            for (index, key) in keys.enumerated() where saved.rows[index].registration != nil {
                if let key {
                    result[index] = notes?[key] ?? "Checking shortcut availability…"
                } else {
                    result[index] = "No matching Linux key."
                }
            }
            return result
        }
    }

    func start(_ holder: LinuxEventContext) {
        guard lifetime.begin() else { return }
        let context = NativeCallbackContext(LinuxShortcutCallback(holder: holder, lifetime: lifetime))
        guard lifetime.finish(cleanup: { [worker] in
            worker.clean {
                context.value?.stop()
                context.release()
            }
        }) else { return }
        lock.withLock {
            listener = context
            register(chords, listener: context, holder: holder)
        }
    }

    /// Never block GTK, the settings queue or shutdown on a portal dialog.
    func stop() {
        actions.stop()
        lifetime.stop()
    }

    private func register(
        _ keys: [DesktopShortcutLinuxChord], listener: NativeCallbackContext<LinuxShortcutCallback>,
        holder: LinuxEventContext
    ) {
        worker.submit { [weak self, weak holder] in
            guard let self, self.lifetime.acceptsCallbacks, self.lock.withLock({ self.chords == keys }),
                  let callback = listener.value else { return }
            let result = callback.register(keys, context: listener.pointer)
            guard let holder else { return }
            self.lifetime.publish {
                self.lock.withLock {
                    guard self.chords == keys else { return }
                    LinuxHostPlatform.shortcutName = result.name
                    self.currentHint = result.hint
                    self.notes = result.notes
                    holder.enqueueSettings {
                        guard self.lifetime.acceptsCallbacks,
                              self.lock.withLock({ self.chords == keys }) else { return }
                        let options = await holder.controller.textOutputOptions()
                        LinuxWindow.textOutput(options, hint: result.hint)
                        do {
                            try await LinuxWindow.configureActionShortcuts(holder)
                        } catch {
                            LinuxHostPlatform.update("Could not show shortcuts: \(error.localizedDescription)")
                        }
                    }
                }
            }
        }
    }
}

struct LinuxShortcutAssignment {
    let assigned: Bool
    let detail: String

    static func bind(
        _ keys: [DesktopShortcutLinuxChord], x11: Bool, callback: @escaping jsti_hotkey_fn,
        context: UnsafeMutableRawPointer
    ) throws -> [Self] {
        var rows = keys.map {
            JSTIDictationShortcut(keysym: $0.keysym, modifiers: $0.modifiers, assigned: 0, detail: nil)
        }
        defer { for row in rows { jsti_free(row.detail) } }
        try LinuxNative.call { error, capacity in
            rows.withUnsafeMutableBufferPointer {
                if x11 {
                    return jsti_x11_hotkey_start($0.baseAddress, $0.count, callback, context, error, capacity)
                }
                return jsti_shortcuts_start($0.baseAddress, $0.count, callback, context, error, capacity)
            }
        }
        return rows.map { Self(assigned: $0.assigned != 0, detail: $0.detail.map { String(cString: $0) } ?? "") }
    }
}

private final class LinuxShortcutCallback: @unchecked Sendable {
    private weak var holder: LinuxEventContext?
    private weak var lifetime: DesktopShortcutListenerLifetime?
    private let session = LinuxHostPlatform.session
    // Only the registration worker changes this hold.
    private var resource: SystemResourceToken?

    init(holder: LinuxEventContext, lifetime: DesktopShortcutListenerLifetime) {
        self.holder = holder
        self.lifetime = lifetime
    }

    struct Report: Sendable {
        let name: String
        let hint: String
        let notes: [DesktopShortcutLinuxChord: String]
    }

    func register(_ keys: [DesktopShortcutLinuxChord], context: UnsafeMutableRawPointer) -> Report {
        let x11 = session.displayServer == .x11
        let fallback = "`\(LinuxShortcuts.toggleCommand) --toggle`"
        let assignments: [LinuxShortcutAssignment]
        do {
            guard x11 || LinuxPortal.version(of: LinuxPortal.globalShortcuts) != nil else {
                throw DesktopHostError(message: "This desktop does not offer the GlobalShortcuts portal.")
            }
            assignments = try LinuxShortcutAssignment.bind(
                keys, x11: x11, callback: linuxShortcutPressed, context: context
            )
        } catch {
            let refused = LinuxShortcutAssignment(assigned: false, detail: error.localizedDescription)
            assignments = Array(repeating: refused, count: keys.count)
        }
        var notes: [DesktopShortcutLinuxChord: String] = [:]
        var active: [String] = []
        for (key, assignment) in zip(keys, assignments) {
            if assignment.assigned {
                let name = x11 ? key.displayName : assignment.detail
                active.append(name.isEmpty ? "Desktop shortcut" : name)
                notes[key] = x11 ? "All apps (X11)" : name.isEmpty ? "Assigned by desktop" : "Desktop: \(name)"
            } else {
                notes[key] = "Not registered: \(assignment.detail)"
            }
        }
        resource?.end()
        resource = active.isEmpty ? nil : LinuxSystemResources.acquireHotKey(
            name: active.joined(separator: ", "),
            mechanism: x11 ? "X11 key grabs" : "the desktop's GlobalShortcuts portal"
        )
        guard let primary = assignments.first, primary.assigned else {
            let detail = assignments.first?.detail ?? "No shortcut was assigned."
            return Report(name: fallback, hint: "Primary shortcut unavailable (\(detail)) Bind \(fallback) "
                + "in your desktop's keyboard settings.", notes: notes)
        }
        let name = x11 ? LinuxShortcuts.primary.displayName : primary.detail
        return Report(
            name: name.isEmpty ? "the dictation shortcut" : name,
            hint: x11 ? session.shortcutAdvice(command: LinuxShortcuts.toggleCommand)
                : (name.isEmpty ? "Your desktop's dictation shortcut" : name)
                    + " starts or stops dictation. Change it in your desktop's keyboard settings.",
            notes: notes
        )
    }

    func stop() {
        if session.displayServer == .x11 { jsti_x11_hotkey_stop() } else { jsti_shortcuts_stop() }
        resource?.end()
    }

    func receive(_ event: Int32) {
        guard let lifetime, let holder, lifetime.acceptsCallbacks else { return }
        if event < 0 {
            lifetime.admitCallback { holder.gestures.cancel() }
        } else {
            holder.shortcutKey(pressed: event == 1, lifetime: lifetime)
        }
    }
}

private func linuxShortcutPressed(_ event: Int32, _ context: UnsafeMutableRawPointer?) {
    NativeCallbackContext<LinuxShortcutCallback>.resolve(context)?.receive(event)
}
