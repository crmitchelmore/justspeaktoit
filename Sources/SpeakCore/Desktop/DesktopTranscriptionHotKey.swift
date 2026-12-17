import Foundation

extension DesktopShortcutWindowsChord {
    /// F21-F24 have HID usages but no Mac virtual key codes. They are available
    /// for dictation, not for the Mac virtual-key-only action shortcut format.
    package static let extendedFunctionKeys: ClosedRange<UInt32> = 0x84...0x87
    package static let transcriptionKeys = DesktopShortcutKey.all.map(\.windowsVirtualKey) + extendedFunctionKeys
    package static let defaultDictation = Self(modifiers: control | alt, virtualKey: 0x20)

    package var canDictateGlobally: Bool {
        Self.extendedFunctionKeys.contains(virtualKey) ||
            (DesktopShortcutKey.windows(virtualKey) != nil && canWorkInOtherApps)
    }

    /// `SpeakHotKeys.HotKey` uses its own compact modifier bits, not the
    /// NSEvent flags of `customShortcutBindings`. As with action shortcuts,
    /// Command maps to Ctrl; Mac Control and Fn have no distinct equivalent.
    package init?(transcriptionValue value: AnyCodable.JSONValue) {
        guard case .object(let entry) = value, entry.count == 1,
              case .object(let fields) = entry["custom"] ?? entry["hid"],
              case .int(let flags) = fields["modifiers"], (0...7).contains(flags) else { return nil }
        var modifiers: UInt32 = 0
        if flags & 1 != 0 { modifiers |= Self.control }
        if flags & 2 != 0 { modifiers |= Self.alt }
        if flags & 4 != 0 { modifiers |= Self.shift }
        if entry["custom"] != nil, case .int(let code) = fields["keyCode"],
           let mac = UInt16(exactly: code), let key = DesktopShortcutKey.mac(mac) {
            self.init(modifiers: modifiers, virtualKey: key.windowsVirtualKey)
        } else if entry["hid"] != nil, case .int(let usage) = fields["usage"], (0x70...0x73).contains(usage) {
            self.init(modifiers: modifiers, virtualKey: Self.extendedFunctionKeys.lowerBound + UInt32(usage - 0x70))
        } else {
            return nil
        }
    }

    package var transcriptionValue: AnyCodable.JSONValue? {
        var flags = 0
        if modifiers & Self.control != 0 { flags |= 1 }
        if modifiers & Self.alt != 0 { flags |= 2 }
        if modifiers & Self.shift != 0 { flags |= 4 }
        if Self.extendedFunctionKeys.contains(virtualKey) {
            let usage = Int(virtualKey - Self.extendedFunctionKeys.lowerBound) + 0x70
            return .object(["hid": .object(["usage": .int(usage), "modifiers": .int(flags)])])
        }
        guard let key = DesktopShortcutKey.windows(virtualKey) else { return nil }
        return .object(["custom": .object(["keyCode": .int(Int(key.macKeyCode)), "modifiers": .int(flags)])])
    }

    package var linuxDictationChord: DesktopShortcutLinuxChord? {
        if Self.extendedFunctionKeys.contains(virtualKey) {
            var flags: UInt32 = 0
            if modifiers & Self.control != 0 { flags |= DesktopShortcutLinuxChord.control }
            if modifiers & Self.alt != 0 { flags |= DesktopShortcutLinuxChord.alt }
            if modifiers & Self.shift != 0 { flags |= DesktopShortcutLinuxChord.shift }
            return DesktopShortcutLinuxChord(keysym: 0xFFBE + virtualKey - 0x70, modifiers: flags)
        }
        return DesktopShortcutBinding(windows: self, isGlobal: true, isEnabled: true)?.linuxChord
    }
}
