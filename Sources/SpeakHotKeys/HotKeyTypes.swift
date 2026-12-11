#if os(macOS)
// MARK: - Core Types

import AppKit
import Carbon
import Foundation

/// Represents a hotkey binding — either the Fn/Globe key or a custom key combination.
public enum HotKey: Codable, Hashable, Sendable {
  case fnKey
  case custom(keyCode: UInt16, modifiers: ModifierSet)
  /// F21-F24, which macOS does not assign virtual key codes.
  case hid(usage: UInt32, modifiers: ModifierSet)

  /// Modifier flags stored as a Codable, Sendable, Hashable set.
  public struct ModifierSet: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: UInt

    public init(rawValue: UInt) { self.rawValue = rawValue }

    public static let command = ModifierSet(rawValue: 1 << 0)
    public static let option = ModifierSet(rawValue: 1 << 1)
    public static let shift = ModifierSet(rawValue: 1 << 2)
    public static let control = ModifierSet(rawValue: 1 << 3)

    public init(from nsFlags: NSEvent.ModifierFlags) {
      var raw: UInt = 0
      if nsFlags.contains(.command) { raw |= ModifierSet.command.rawValue }
      if nsFlags.contains(.option) { raw |= ModifierSet.option.rawValue }
      if nsFlags.contains(.shift) { raw |= ModifierSet.shift.rawValue }
      if nsFlags.contains(.control) { raw |= ModifierSet.control.rawValue }
      self.init(rawValue: raw)
    }

    public var nsEventFlags: NSEvent.ModifierFlags {
      var flags: NSEvent.ModifierFlags = []
      if contains(.command) { flags.insert(.command) }
      if contains(.option) { flags.insert(.option) }
      if contains(.shift) { flags.insert(.shift) }
      if contains(.control) { flags.insert(.control) }
      return flags
    }

    public var carbonFlags: UInt32 {
      var carbon: UInt32 = 0
      if contains(.command) { carbon |= UInt32(cmdKey) }
      if contains(.option) { carbon |= UInt32(optionKey) }
      if contains(.shift) { carbon |= UInt32(shiftKey) }
      if contains(.control) { carbon |= UInt32(controlKey) }
      return carbon
    }
  }

  /// Human-readable display string for the hotkey.
  public var displayString: String {
    switch self {
    case .fnKey:
      return "🌐 Fn"
    case .custom(let keyCode, let modifiers):
      return Self.displayString(key: KeyCodeMapping.string(for: keyCode), modifiers: modifiers)
    case .hid(let usage, let modifiers):
      return Self.displayString(key: "F\(Int(usage) - 0x70 + 21)", modifiers: modifiers)
    }
  }

  private static func displayString(key: String, modifiers: ModifierSet) -> String {
    var parts: [String] = []
    if modifiers.contains(.control) { parts.append("⌃") }
    if modifiers.contains(.option) { parts.append("⌥") }
    if modifiers.contains(.shift) { parts.append("⇧") }
    if modifiers.contains(.command) { parts.append("⌘") }
    parts.append(key)
    return parts.joined()
  }

  public var isFnKey: Bool {
    if case .fnKey = self { return true }
    return false
  }

  public var requiresInputMonitoring: Bool {
    switch self {
    case .fnKey, .hid: return true
    case .custom: return false
    }
  }

  /// Whether this binding is safe and supported for system-wide monitoring.
  public var isSupportedForGlobalMonitoring: Bool {
    switch self {
    case .fnKey:
      return true
    case .custom(let keyCode, let modifiers):
      return KeyCodeMapping.isSupportedCustomHotKey(
        keyCode: keyCode,
        hasModifiers: !modifiers.isEmpty
      )
    case .hid(let usage, _):
      return ExtendedHotKeyState.keyUsages.contains(usage)
    }
  }
}

/// Gesture types emitted by the hotkey engine.
public enum HotKeyGesture: String, CaseIterable, Identifiable, Sendable {
  case holdStart
  case holdEnd
  case singleTap
  case doubleTap

  public var id: String { rawValue }

  public var displayName: String {
    switch self {
    case .holdStart: return "Hold Start"
    case .holdEnd: return "Hold End"
    case .singleTap: return "Single Tap"
    case .doubleTap: return "Double Tap"
    }
  }
}

/// An event emitted by the engine.
public struct HotKeyEvent: Sendable {
  public let gesture: HotKeyGesture
  public let timestamp: TimeInterval
  public let source: String

  public init(
    gesture: HotKeyGesture,
    timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime,
    source: String = ""
  ) {
    self.gesture = gesture
    self.timestamp = timestamp
    self.source = source
  }
}

/// Opaque token returned from gesture registration; used to unregister.
public struct HotKeyListenerToken: Hashable, Sendable {
  let id: UUID
  let gesture: HotKeyGesture
}

/// A raw edge of the monitored key, delivered before any gesture is known.
///
/// `pressed` fires on every accepted press, `released` on every accepted release and
/// `reset` when the detector abandons its state without a release (teardown or
/// a hotkey change). Gestures are still reported separately and unchanged.
public enum HotKeyPressPhase: String, Sendable {
  case pressed
  case released
  case reset
}

/// A raw press edge with its monotonic time.
public struct HotKeyPressEvent: Sendable, Equatable {
  public let phase: HotKeyPressPhase
  public let uptime: TimeInterval
  public let source: String

  public init(
    phase: HotKeyPressPhase,
    uptime: TimeInterval = ProcessInfo.processInfo.systemUptime,
    source: String = ""
  ) {
    self.phase = phase
    self.uptime = uptime
    self.source = source
  }
}

/// Opaque token returned from press-edge registration; used to unregister.
public struct HotKeyPressListenerToken: Hashable, Sendable {
  let id: UUID
}

/// Timing configuration for gesture detection.
public struct HotKeyConfiguration: Sendable {
  public var holdThreshold: TimeInterval
  public var doubleTapWindow: TimeInterval

  public init(holdThreshold: TimeInterval = 0.35, doubleTapWindow: TimeInterval = 0.4) {
    self.holdThreshold = holdThreshold
    self.doubleTapWindow = doubleTapWindow
  }
}

#endif
