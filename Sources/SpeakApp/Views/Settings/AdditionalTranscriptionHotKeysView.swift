import SpeakHotKeys
import SwiftUI

struct AdditionalTranscriptionHotKeysView: View {
    @ObservedObject var settings: AppSettings
    let hotKeys: HotKeyManager
    @ObservedObject var shortcuts: ShortcutManager
    @ObservedObject var engine: HotKeyEngine
    @State private var isAdding = false
    @State private var draft = HotKey.custom(keyCode: 49, modifiers: .option)
    @State private var errorMessage: String?

    var body: some View {
        SettingsCard(title: "Additional Transcription Hotkeys", systemImage: "keyboard.badge.ellipsis", tint: .blue) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Add as many hotkeys as you like. "
                    + "Each uses the same activation and timing settings, on any keyboard.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(settings.additionalTranscriptionHotKeys, id: \.self) { hotKey in
                    HStack(alignment: .top) {
                        HotKeyRecorder(
                            "Transcription hotkey",
                            hotKey: Binding(
                                get: { hotKey },
                                set: { update($0, replacing: hotKey) }
                            ),
                            validate: { validation($0, replacing: hotKey) }
                        )
                        .accessibilityIdentifier("transcriptionHotKey.\(identifier(hotKey))")
                        Button(role: .destructive) {
                            settings.removeAdditionalTranscriptionHotKey(hotKey)
                            hotKeys.restartWithCurrentHotKey()
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .accessibilityLabel("Remove transcription hotkey \(hotKey.displayString)")
                        .accessibilityIdentifier("transcriptionHotKey.remove.\(identifier(hotKey))")
                    }
                }

                if isAdding {
                    HotKeyRecorder("New transcription hotkey", hotKey: $draft, validate: { validation($0) })
                        .accessibilityIdentifier("transcriptionHotKey.new")
                    HStack {
                        Button("Save Hotkey") {
                            if let message = validation(draft) {
                                errorMessage = message
                                return
                            }
                            update(draft)
                            isAdding = false
                        }
                        .accessibilityIdentifier("transcriptionHotKey.save")
                        Button("Cancel") {
                            isAdding = false
                            errorMessage = nil
                        }
                        .accessibilityIdentifier("transcriptionHotKey.cancel")
                    }
                } else {
                    Button("Add Transcription Hotkey", systemImage: "plus") {
                        errorMessage = nil
                        draft = .custom(keyCode: 49, modifiers: .option)
                        isAdding = true
                    }
                    .accessibilityIdentifier("transcriptionHotKey.add")
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("transcriptionHotKey.validationError")
                }
                if !engine.failedHotKeys.isEmpty {
                    Text("Unavailable: \(engine.failedHotKeys.map(\.displayString).joined(separator: ", ")). "
                        + "Check Input Monitoring for Fn and F21-F24, or choose another shortcut.")
                        .font(.caption)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("transcriptionHotKey.registrationError")
                }
            }
        }
    }

    private func validation(_ hotKey: HotKey, replacing previous: HotKey? = nil) -> String? {
        settings.transcriptionHotKeyValidation(hotKey, replacing: previous)
            ?? shortcuts.transcriptionHotKeyConflict(hotKey)
    }

    private func update(_ hotKey: HotKey, replacing previous: HotKey? = nil) {
        errorMessage = settings.setAdditionalTranscriptionHotKey(hotKey, replacing: previous)
        if errorMessage == nil { hotKeys.restartWithCurrentHotKey() }
    }

    private func identifier(_ hotKey: HotKey) -> String {
        switch hotKey {
        case .fnKey: return "fn"
        case .custom(let code, let modifiers): return "key-\(code)-\(modifiers.rawValue)"
        case .hid(let usage, let modifiers): return "hid-\(usage)-\(modifiers.rawValue)"
        }
    }
}
