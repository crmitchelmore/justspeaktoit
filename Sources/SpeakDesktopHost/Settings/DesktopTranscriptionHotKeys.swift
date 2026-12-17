import Foundation
import SpeakCore

/// Ordered rows for both native editors. Keep the original JSON alongside
/// each projection so editing a neighbour never drops a Mac-only binding.
package struct DesktopTranscriptionHotKeys: Equatable, Sendable {
    package static let preferenceKey = ApplicationPreferenceKey.additionalTranscriptionHotKeys.rawValue

    package struct Row: Equatable, Sendable {
        package let title: String
        package let chord: DesktopShortcutWindowsChord?
        package let refusal: String?
        package var registration: DesktopShortcutWindowsChord? { refusal == nil ? chord : nil }
    }

    private let values: [AnyCodable.JSONValue]
    private let primary: DesktopShortcutWindowsChord
    package let actions: DesktopShortcutBindings
    package let rows: [Row]

    package init(configuration: DesktopConfiguration?, primary: DesktopShortcutWindowsChord) {
        let items: [AnyCodable.JSONValue]
        switch configuration?.values[Self.preferenceKey]?.storage {
        case .array(let saved): items = saved
        case .none: items = []
        case .some: items = [.null]
        }
        let bindings = DesktopShortcutBindings(configuration: configuration)
        var occupied: Set<DesktopShortcutWindowsChord> = [primary]
        values = items
        self.primary = primary
        actions = bindings
        rows = items.map { item in
            guard let chord = DesktopShortcutWindowsChord(transcriptionValue: item) else {
                let isFn = item == .object(["fnKey": .object([:])])
                return Row(title: isFn ? "Fn" : "Unsupported shortcut", chord: nil,
                           refusal: "Not available on this desktop. Kept for transfer.")
            }
            let refusal = Self.refusal(for: chord, occupied: occupied, actions: bindings)
            occupied.insert(chord)
            return Row(title: chord.displayName, chord: chord, refusal: refusal)
        }
    }

    private static func refusal(
        for chord: DesktopShortcutWindowsChord, occupied: Set<DesktopShortcutWindowsChord>,
        actions: DesktopShortcutBindings
    ) -> String? {
        guard chord.canDictateGlobally else {
            return "Use Ctrl or Alt with a key, or choose F13-F24 or Insert."
        }
        if occupied.contains(chord) { return "\(chord.displayName) is already a transcription hotkey." }
        if let owner = DesktopShortcutAction.allCases.first(where: {
            actions[$0].isEnabled && actions[$0].windowsChord == chord
        }) {
            return "\(chord.displayName) is already used by \(owner.displayName)."
        }
        return nil
    }

    /// -1 adds; a zero key removes the selected row. Replacing a row never
    /// changes its position, the activation style or the primary shortcut.
    package func editing(index: Int, modifiers: UInt32, virtualKey: UInt32) throws -> AnyCodable {
        var edited = values
        guard rows.indices.contains(index) || (index == -1 && virtualKey != 0) else {
            throw DesktopHostError(message: "Select an additional transcription hotkey first.")
        }
        if virtualKey == 0 {
            edited.remove(at: index)
        } else {
            let chord = DesktopShortcutWindowsChord(modifiers: modifiers, virtualKey: virtualKey)
            guard modifiers == chord.modifiers, let value = chord.transcriptionValue else {
                throw DesktopHostError(message: "Choose a supported transcription hotkey.")
            }
            let others = rows.indices.filter { $0 != index }.compactMap { rows[$0].chord }
            if let reason = Self.refusal(for: chord, occupied: Set(others + [primary]), actions: actions) {
                throw DesktopHostError(message: reason)
            }
            if index == -1 { edited.append(value) } else { edited[index] = value }
        }
        return AnyCodable(.array(edited))
    }
}

extension DesktopHostController {
    package var transcriptionHotKeys: DesktopTranscriptionHotKeys {
        DesktopTranscriptionHotKeys(
            configuration: settings.configuration, primary: Platform.primaryShortcut(hotKeySettings())
        )
    }

    package func saveTranscriptionHotKeys(_ value: AnyCodable, replacing expected: DesktopTranscriptionHotKeys) throws {
        guard !busy, recording == nil else {
            throw DesktopHostError(message: "Finish dictation before changing transcription hotkeys.")
        }
        guard transcriptionHotKeys == expected else {
            throw DesktopHostError(message: "Saved shortcuts changed. Select the hotkey again before saving.")
        }
        var values = settings.configuration?.values ?? [:]
        values[DesktopTranscriptionHotKeys.preferenceKey] = value
        try persistShortcutConfiguration(DesktopConfiguration(values: values))
    }
}
