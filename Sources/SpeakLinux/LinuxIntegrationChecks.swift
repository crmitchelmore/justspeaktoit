import Foundation
import SpeakCore
import SpeakDesktop
import SpeakDesktopHost
import SpeakLinuxPlatform
import CLinuxSupport

/// End-to-end checks of the native adapters against real services, run by
/// scripts/linux/linux-integration-checks.sh inside a disposable session: a private
/// bus, an unlocked keyring, PipeWire with a test tone source, an X server with
/// a window manager and a fake XDG portal. Each check fails loudly when its
/// service is missing; nothing is skipped.
enum LinuxIntegrationChecks {
    static func require(_ condition: Bool, _ message: @autoclosure () -> String) throws {
        if !condition { throw DesktopHostError(message: "Integration check failed: \(message())") }
    }

    static func environment(_ name: String) throws -> String {
        guard let value = ProcessInfo.processInfo.environment[name], !value.isEmpty else {
            throw DesktopHostError(message: "Integration check needs \(name).")
        }
        return value
    }

    /// Keyring round trip under a throwaway identifier.
    static func keyring() throws {
        let name = "jsti-integration-\(UUID().uuidString)"
        try LinuxCredentialStore.save("  secret-ключ-🔑  ", name: name)
        try require(try LinuxCredentialStore.read(name: name) == "secret-ключ-🔑", "the saved key did not round-trip")
        try LinuxCredentialStore.save("", name: name)
        try require(try LinuxCredentialStore.read(name: name).isEmpty, "an empty save did not remove the key")
        print("Keyring: saved, read and removed a Unicode key.")
        try syncVault()
    }

    /// iCloud sync's vault: a long web auth token replaced as it rotates,
    /// then removed as signing out does.
    private static func syncVault() throws {
        let vault = LinuxCredentialVault()
        let name = "jsti-integration-\(UUID().uuidString)"
        let first = String(repeating: "A1b2_-", count: 700)
        let rotated = String(repeating: "Z9y8_-", count: 700)
        try vault.writeCredential(first, name: name)
        try vault.writeCredential(rotated, name: name)
        try require(try vault.readCredential(name) == rotated, "the rotated web auth token did not replace the first")
        try vault.deleteCredential(name)
        try require(try vault.readCredential(name) == nil, "signing out did not remove the web auth token")
        print("Keyring: the iCloud sync vault replaced and removed a \(rotated.utf8.count)-byte token.")
    }

    /// Records from the test source and checks framing and signal.
    static func capture() throws {
        let source = try environment("JSTI_TEST_SOURCE")
        let devices = try LinuxAudioCapture.devices()
        try require(!devices.contains { $0.id.hasSuffix(".monitor") }, "speaker monitors were listed as microphones")
        final class Collected: @unchecked Sendable {
            let lock = NSLock()
            var frames: [Int] = []
            var peak: Int16 = 0
            var failure: String?
        }
        let collected = Collected()
        let capture = try LinuxAudioCapture(
            device: source, sampleRate: 16_000, frameMilliseconds: 100,
            audio: { samples in
                let peak = samples.map { $0 == Int16.min ? Int16.max : abs($0) }.max() ?? 0
                collected.lock.withLock {
                    collected.frames.append(samples.count)
                    collected.peak = max(collected.peak, peak)
                }
            },
            failure: { message in collected.lock.withLock { collected.failure = message } }
        )
        try capture.start()
        Thread.sleep(forTimeInterval: 1.5)
        try capture.stop()
        capture.destroy()
        let (frames, peak, failure) = collected.lock.withLock { (collected.frames, collected.peak, collected.failure) }
        try require(failure == nil, "capture reported \(failure ?? "")")
        let total = frames.reduce(0, +)
        try require(total >= 16_000, "only \(total) samples arrived in 1.5 s")
        try require(frames.dropLast().allSatisfy { $0 == 1_600 }, "frames were not exactly 100 ms: \(frames)")
        try require(peak > 1_000, "the captured audio was silent (peak \(peak))")
        print("Capture: \(total) samples in \(frames.count) frames from \(source), peak \(peak).")
        try deviceMonitor()
        try playback()
    }

    /// Hotplug: adding a sink adds its monitor source, a source event.
    private static func deviceMonitor() throws {
        final class Changes: @unchecked Sendable {
            let lock = NSLock()
            var count = 0
        }
        let changes = Changes()
        try NativeCallbackContext.withScoped(changes) { context in
            try LinuxNative.call {
                jsti_audio_device_monitor_start({ context in
                    guard let changes = NativeCallbackContext<Changes>.resolve(context) else { return }
                    changes.lock.withLock { changes.count += 1 }
                }, context, $0, $1)
            }
            let pactl = Process()
            pactl.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            pactl.arguments = ["pactl", "load-module", "module-null-sink", "sink_name=jsti_hotplug"]
            pactl.standardOutput = FileHandle.nullDevice
            try pactl.run()
            pactl.waitUntilExit()
            for _ in 0..<300 where changes.lock.withLock({ changes.count }) == 0 { Thread.sleep(forTimeInterval: 0.01) }
            jsti_audio_device_monitor_stop()
        }
        try require(changes.lock.withLock { changes.count } > 0, "no device change was reported for a new source")
        print("Device monitor: a new source was reported.")
    }

    /// Playback: half a second of tone through the default output drains.
    private static func playback() throws {
        let tone = (0..<8_000).map { Int16(8_000 * sin(Double($0) * 2 * .pi * 440 / 16_000)) }
        var error = [CChar](repeating: 0, count: 256)
        guard let player = tone.withUnsafeBufferPointer({
            jsti_player_create($0.baseAddress, $0.count, 16_000, &error, error.count)
        }) else { throw DesktopHostError(message: "Integration check: \(String(cString: error))") }
        defer { jsti_player_destroy(player) }
        var state = jsti_player_state(player)
        for _ in 0..<300 where state == Int32(JSTI_PLAYER_PLAYING) {
            Thread.sleep(forTimeInterval: 0.01)
            state = jsti_player_state(player)
        }
        try require(state == Int32(JSTI_PLAYER_FINISHED), "playback ended in state \(state)")
        try require(abs(jsti_player_position(player) - 0.5) < 0.01, "playback position was not the whole tone")
        print("Playback: a 0.5 s tone played to the end.")
        try speech()
    }

    /// Read aloud: one segment in the WAV format synthesized speech is
    /// rewritten to (24 kHz mono PCM16) plays to the end through the History
    /// player's speech mode.
    private static func speech() throws {
        var pcm = Data()
        for index in 0..<7_200 {
            let sample = UInt16(bitPattern: Int16(8_000 * sin(Double(index) * 2 * .pi * 330 / 24_000)))
            pcm.append(UInt8(truncatingIfNeeded: sample))
            pcm.append(UInt8(truncatingIfNeeded: sample >> 8))
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("jsti-speech-\(UUID().uuidString).wav")
        let wav = PCMWaveWriter.wavData(pcm: pcm, sampleRate: 24_000)
        try require(wav != nil, "the speech segment could not be encoded")
        try wav?.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let playback = LinuxAudioPlayback()
        let played = try blocking { () -> TimeInterval in
            let speech = try playback.beginSpeech(recordID: UUID())
            let played = try await playback.playToCompletion(speech, path: file.path)
            playback.endSpeech(speech)
            try await playback.close()
            return played
        }
        try require(abs(played - 0.3) < 0.01, "the speech segment reported \(played) s")
        print("Read aloud: a 0.3 s segment at 24 kHz played to the end through the History player.")
    }

    /// X11 paste into a real window, with focus re-verification and clipboard
    /// restore. Runs inside the GTK loop, which serves the clipboard.
    static func x11() throws {
        let raw = try environment("JSTI_TEST_TARGET_WINDOW")
        guard let expected = UInt64(raw) else { throw DesktopHostError(message: "Bad JSTI_TEST_TARGET_WINDOW \(raw)") }
        // The script raises the target once this app's window has appeared.
        var target: LinuxInsertionTarget?
        for _ in 0..<500 {
            if let captured = LinuxX11.captureTarget(), captured.kind == .x11Window(expected) {
                target = captured
                break
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        guard let target else { throw DesktopHostError(message: "Integration check: the target never became active.") }
        try LinuxClipboard.write("previous clipboard")
        let session = LinuxDesktopSession()
        guard let plan = LinuxOutputPlan.make(
            options: .init(), target: target, session: session, portalAvailable: false
        ) else { throw DesktopHostError(message: "Integration check: no plan for an X11 target.") }
        let status = LinuxOutputJob(plan: plan, native: LinuxOutputNativeAdapter()).perform("X11 dictation ✓")
        try require(status.contains("restored"), "X11 paste reported: \(status)")
        try require(try LinuxClipboard.read() == "previous clipboard", "the clipboard was not restored")
        let moved = LinuxOutputJob(
            plan: .x11Paste(window: expected &+ 99_991, shift: false, restoreClipboard: true),
            native: LinuxOutputNativeAdapter()
        ).perform("must not paste")
        try require(moved.contains("focused window changed"), "a stale target was pasted into: \(moved)")
        try LinuxNative.call { jsti_clipboard_ownership_self_test($0, $1) }
        print("X11: pasted and restored owned text; refused stale targets, "
            + "same-text copies and another client's selection.")
    }

    /// GlobalShortcuts and RemoteDesktop/Clipboard against the fake portal.
    static func portal() throws {
        try require(LinuxPortal.version(of: LinuxPortal.globalShortcuts) != nil, "GlobalShortcuts is not offered")
        try require(LinuxPortal.version(of: LinuxPortal.remoteDesktop) != nil, "RemoteDesktop is not offered")
        try portalHotkeys()

        // First run: no token, consent, a new token saved to the keyring.
        try? LinuxCredentialStore.save("", name: LinuxOutputNativeAdapter.restoreTokenCredential)
        let job = LinuxOutputJob(plan: .portalPaste(shift: false), native: LinuxOutputNativeAdapter())
        let delivery = job.performResult("Portal dictation ✓")
        try require(
            delivery.disposition == .unconfirmedInsertion && !delivery.permitsAutomaticResume,
            "portal keys must not acknowledge field insertion: \(delivery.status)"
        )
        let token = try LinuxCredentialStore.read(name: LinuxOutputNativeAdapter.restoreTokenCredential)
        try require(token == "fake-restore-token-1", "the restore token was not saved (\(token))")
        // The target asks for the selection after the keystroke; keep the
        // session open long enough to serve it, as a running app does.
        Thread.sleep(forTimeInterval: 0.3)
        LinuxPortal.stopRemoteDesktop()
        // Second run resumes with the saved token.
        let shifted = LinuxOutputJob(plan: .portalPaste(shift: true), native: LinuxOutputNativeAdapter())
        let resumed = shifted.performResult("Second")
        try require(
            resumed.disposition == .unconfirmedInsertion && !resumed.permitsAutomaticResume,
            "resumed portal keys must not acknowledge field insertion: \(resumed.status)"
        )
        Thread.sleep(forTimeInterval: 0.3)
        LinuxPortal.stopRemoteDesktop()
        print("RemoteDesktop: submitted paste keys through the shared clipboard "
              + "and resumed with the saved restore token.")
        try backgroundPortal()
    }

    /// Launch at login inside Flatpak: the fake portal grants the first
    /// request, removes the entry on the second and refuses the third, as a
    /// desktop does once the user has said no.
    private static func backgroundPortal() throws {
        try require(LinuxLoginItem.portalAvailable, "Background is not offered")
        let answers = try [true, false, true].map {
            try LinuxLoginItem.requestThroughPortal($0, command: "justspeaktoit")
        }
        try require(answers == [.enabled, .disabled, .disabledBySystem], "the portal answered \(answers)")
        print("Background: Launch at login was granted, removed, then refused as the desktop's own choice.")
    }
}

extension LinuxIntegrationChecks {
    private final class Presses: @unchecked Sendable {
        private let lock = NSLock()
        private var received: [Int32] = []
        var events: [Int32] { lock.withLock { received } }
        func append(_ event: Int32) { lock.withLock { received.append(event) } }
    }

    private static func portalHotkeys() throws {
        let presses = Presses()
        try NativeCallbackContext.withScoped(presses) { context in
            let keys = [
                LinuxShortcuts.primary, .init(keysym: 0xFFD5, modifiers: 0), .init(keysym: 0xFFD2, modifiers: 0)
            ]
            let bound = try LinuxShortcutAssignment.bind(keys, x11: false, callback: { event, context in
                NativeCallbackContext<Presses>.resolve(context)?.append(event)
            }, context: context)
            defer { jsti_shortcuts_stop() }
            try require(bound.map(\.assigned) == [true, true, false], "portal partial assignment was not reported")
            try require(
                bound[0].detail == "Ctrl+Alt+Space" && bound[1].detail == "Ctrl+F24" && !bound[2].detail.isEmpty,
                "the portal's actual triggers or refusal were lost"
            )
            for _ in 0..<200 where presses.events.count < 4 { Thread.sleep(forTimeInterval: 0.01) }
            try require(presses.events == [1, 0, 1, 0], "portal shortcut events were \(presses.events)")
        }
        print("GlobalShortcuts: combined overlapping keys, ignored an unassigned key and received a separate tap.")
    }

    /// The X11 Ctrl+Alt+Space grab: the script presses the key with XTest once
    /// the grab is in place (signalled by creating JSTI_TEST_READY_FILE).
    static func x11Hotkey(lockStates: Bool = false) throws {
        let readyFile = try environment("JSTI_TEST_READY_FILE")
        let presses = Presses()
        try NativeCallbackContext.withScoped(presses) { context in
            let primary = LinuxShortcuts.primary
            let extra = DesktopShortcutLinuxChord(keysym: 0x6A, modifiers: primary.modifiers)
            func bind(_ keys: [DesktopShortcutLinuxChord]) throws -> [LinuxShortcutAssignment] {
                try LinuxShortcutAssignment.bind(keys, x11: true, callback: { event, context in
                    NativeCallbackContext<Presses>.resolve(context)?.append(event)
                }, context: context)
            }
            let bound = try bind(lockStates ? [primary] : [primary, extra, extra])
            defer { jsti_x11_hotkey_stop() }
            try require(bound.map(\.assigned) == (lockStates ? [true] : [true, true, false]),
                        "X11 did not register the available shortcuts independently")
            try Data().write(to: URL(fileURLWithPath: readyFile), options: .atomic)
            if lockStates {
                for phase in 0...5 {
                    try x11HotkeyPhase(phase, prefix: readyFile) { presses.events }
                }
            } else {
                try x11Overlap(readyFile, presses: presses)
                try require(try bind([primary]).first?.assigned == true, "removing the extra lost the primary")
                try Data().write(to: URL(fileURLWithPath: readyFile + ".removed"), options: .atomic)
                for _ in 0..<1_000 where presses.events.count < 6 { Thread.sleep(forTimeInterval: 0.01) }
            }
        }
        let events = presses.events
        let expected: [Int32] = Array([[Int32]](repeating: [1, 0], count: lockStates ? 5 : 3).joined())
        try require(events == expected, "the grab reported \(events), expected \(expected)")
        print(lockStates
            ? "X11 shortcut: extra Shift refused; five exact presses/releases survived CapsLock/NumLock states."
            : "X11 shortcuts: overlapping hold, extra tap and primary after removal worked.")
    }

    private static func x11Overlap(_ prefix: String, presses: Presses) throws {
        let held = prefix + ".held"
        for _ in 0..<1_000 where !FileManager.default.fileExists(atPath: held) { Thread.sleep(forTimeInterval: 0.01) }
        try require(FileManager.default.fileExists(atPath: held), "the overlapping key was not pressed")
        for _ in 0..<100 where presses.events.isEmpty { Thread.sleep(forTimeInterval: 0.01) }
        Thread.sleep(forTimeInterval: 0.08)
        try require(presses.events == [1], "the first release ended the overlapping hold: \(presses.events)")
        try Data().write(to: URL(fileURLWithPath: prefix + ".ack"), options: .atomic)
        for _ in 0..<1_000 where presses.events.count < 4 { Thread.sleep(forTimeInterval: 0.01) }
        try require(presses.events == [1, 0, 1, 0], "the extra tap was not delivered: \(presses.events)")
    }

    /// Exchange two live X11 grabs in a single import, with no intermediate unbound configuration.
    static func x11HotkeyTransfer(_ holder: LinuxEventContext, directory: URL) async throws {
        try require(LinuxHostPlatform.session.displayServer == .x11, "shortcut transfers need X11")
        let controller = holder.controller
        let first = DesktopShortcutBinding(keyCode: 38, modifiers: [.command, .option]) // Ctrl+Alt+J
        let second = DesktopShortcutBinding(keyCode: 40, modifiers: [.command, .option]) // Ctrl+Alt+K
        func stage(dictation: DesktopShortcutBinding, action: DesktopShortcutBinding) async throws {
            guard let chord = dictation.windowsChord else {
                throw DesktopHostError(message: "The test dictation shortcut has no desktop equivalent.")
            }
            var bindings = DesktopShortcutBindings(preset: .off)
            try await controller.saveShortcutBindings(bindings)
            let saved = await controller.transcriptionHotKeys
            let edited = try saved.editing(index: saved.rows.isEmpty ? -1 : 0,
                                           modifiers: chord.modifiers, virtualKey: chord.virtualKey)
            try await controller.saveTranscriptionHotKeys(edited, replacing: saved)
            bindings[.speakClipboard] = action
            try await controller.saveShortcutBindings(bindings)
        }

        let path = directory.appendingPathComponent("swap.json").path
        let original = directory.appendingPathComponent("original.json").path
        try await stage(dictation: first, action: second)
        try await controller.exportConfiguration(path: path)
        try await stage(dictation: second, action: first)
        try await controller.exportConfiguration(path: original)
        try await LinuxWindow.configureActionShortcuts(holder)
        holder.shortcuts.start(holder)
        try await requireGrabs(holder, dictation: second, action: first)
        for _ in 0..<3 {
            try await holder.performConfigurationAction(1, values: [path], editorID: nil)
            try await requireGrabs(holder, dictation: first, action: second)
            try await holder.performConfigurationAction(1, values: [original], editorID: nil)
            try await requireGrabs(holder, dictation: second, action: first)
        }
        print("X11 shortcuts: importing settings swapped the dictation and global action grabs.")
    }

    private static func requireGrabs(
        _ holder: LinuxEventContext, dictation: DesktopShortcutBinding, action: DesktopShortcutBinding
    ) async throws {
        let saved = await holder.controller.transcriptionHotKeys
        try require(saved.rows.map(\.registration) == [dictation.windowsChord]
            && saved.actions[.speakClipboard] == action, "the shortcut configuration did not round-trip")
        for _ in 0..<500 {
            let note = holder.shortcuts.actions.notes(for: saved.actions)[.speakClipboard] ?? ""
            if !note.isEmpty && !note.hasPrefix("Checking") {
                try require(note.hasPrefix("All apps (X11)"), "global action: \(note)")
                let extra = holder.shortcuts.configure(saved, holder: holder)[0] ?? ""
                try require(extra == "All apps (X11)", "additional dictation key: \(extra)")
                await holder.finishSettings()
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw DesktopHostError(message: "Timed out waiting for the X11 shortcut registrations.")
    }

    private static func x11HotkeyPhase(_ phase: Int, prefix: String, events: () -> [Int32]) throws {
        let produced = "\(prefix).phase-\(phase)"
        for _ in 0..<1_000 where !FileManager.default.fileExists(atPath: produced) {
            Thread.sleep(forTimeInterval: 0.01)
        }
        try require(FileManager.default.fileExists(atPath: produced), "X11 key producer never finished phase \(phase)")
        let expected: [Int32] = Array([[Int32]](repeating: [1, 0], count: phase).joined())
        if phase == 0 {
            // Test-only quiet window: a rejected extra modifier must emit nothing.
            for _ in 0..<25 {
                try require(events().isEmpty, "extra Shift triggered the shortcut: \(events())")
                Thread.sleep(forTimeInterval: 0.01)
            }
        } else {
            for _ in 0..<1_000 where events().count < expected.count { Thread.sleep(forTimeInterval: 0.01) }
        }
        try require(events() == expected, "X11 phase \(phase) reported \(events()), expected \(expected)")
        try Data().write(to: URL(fileURLWithPath: "\(prefix).ack-\(phase)"), options: .atomic)
    }
}
