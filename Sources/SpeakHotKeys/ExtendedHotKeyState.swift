#if os(macOS)
struct ExtendedHotKeyState {
    struct Event {
        let hotKey: HotKey
        let device: UInt32
        let phase: HotKeyPressPhase

        var source: String { "hid:\(device):\(hotKey)" }
    }

    static let keyUsages: ClosedRange<UInt32> = 0x70...0x73 // F21-F24 have no macOS virtual key codes.
    static let modifierUsages: ClosedRange<UInt32> = 0xE0...0xE7

    private var modifiers: [UInt32: Set<UInt32>] = [:]
    private var heldKeys: [UInt32: [UInt32: HotKey]] = [:]

    mutating func receive(device: UInt32, usage: UInt32, isDown: Bool) -> Event? {
        if Self.modifierUsages.contains(usage) {
            if isDown {
                modifiers[device, default: []].insert(usage)
            } else {
                modifiers[device]?.remove(usage)
            }
            return nil
        }
        guard Self.keyUsages.contains(usage) else { return nil }
        if isDown {
            guard heldKeys[device]?[usage] == nil else { return nil }
            let hotKey = HotKey.hid(usage: usage, modifiers: currentModifiers)
            heldKeys[device, default: [:]][usage] = hotKey
            return Event(hotKey: hotKey, device: device, phase: .pressed)
        }
        guard let hotKey = heldKeys[device]?.removeValue(forKey: usage) else { return nil }
        return Event(hotKey: hotKey, device: device, phase: .released)
    }

    mutating func remove(device: UInt32) -> [Event] {
        modifiers[device] = nil
        return (heldKeys.removeValue(forKey: device) ?? [:]).values.map {
            Event(hotKey: $0, device: device, phase: .reset)
        }
    }

    private var currentModifiers: HotKey.ModifierSet {
        modifiers.values.flatMap { $0 }.reduce(into: HotKey.ModifierSet()) { result, usage in
            switch (usage - 0xE0) % 4 {
            case 0: result.insert(.control)
            case 1: result.insert(.shift)
            case 2: result.insert(.option)
            default: result.insert(.command)
            }
        }
    }
}
#endif
