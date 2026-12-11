#if os(macOS)
import AppKit
import CoreGraphics
import SwiftUI

/// A SwiftUI view that lets users record a custom hotkey or select the Fn key.
///
/// Shows the current binding, enters "recording" mode on click to capture
/// a key combination, and includes a toggle for the Fn key option.
public struct HotKeyRecorder: View {
  @Binding var hotKey: HotKey
  @State private var isRecording = false
  @State private var pendingModifiers: HotKey.ModifierSet = []
  @State private var eventMonitor: Any?
  @State private var recordingObserver: NSObjectProtocol?
  @State private var recorderID = UUID()
  @State private var validationMessage: String?
  @State private var extendedBackend: ExtendedHotKeyBackend?

  private let label: String
  private let validate: (HotKey) -> String?
  private static let activationNotification = Notification.Name("speak.hotKeyRecorderDidActivate")

  public init(_ label: String = "Hotkey", hotKey: Binding<HotKey>) {
    self.label = label
    self._hotKey = hotKey
    self.validate = { _ in nil }
  }

  public init(_ label: String = "Hotkey", hotKey: Binding<HotKey>, validate: @escaping (HotKey) -> String?) {
    self.label = label
    self._hotKey = hotKey
    self.validate = validate
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text(label)
          .font(.headline)
        Spacer()
        hotKeyDisplay
      }

      HStack(spacing: 12) {
        fnToggle
        Spacer()
        if !hotKey.isFnKey {
          clearButton
        }
      }

      if let validationMessage {
        Label(validationMessage, systemImage: "exclamationmark.triangle.fill")
          .font(.caption)
          .foregroundStyle(.red)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .onDisappear {
      stopRecording()
    }
    .onChange(of: hotKey) { _, newValue in
      if newValue.isFnKey {
        stopRecording()
      }
    }
  }

  // MARK: - Display

  private var hotKeyDisplay: some View {
    Button {
      if hotKey.isFnKey && !isRecording { return }
      if isRecording {
        stopRecording()
      } else {
        startRecording()
      }
    } label: {
      HStack(spacing: 4) {
        if isRecording {
          recordingView
        } else {
          Text(hotKey.displayString)
            .font(.system(.body, design: .rounded))
            .fontWeight(.medium)
        }
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 6)
      .background(
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .fill(isRecording ? Color.accentColor.opacity(0.15) : Color(nsColor: .controlBackgroundColor))
      )
      .overlay(
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .strokeBorder(isRecording ? Color.accentColor : Color.clear, lineWidth: 1.5)
      )
    }
    .buttonStyle(.plain)
    .disabled(hotKey.isFnKey && !isRecording)
    .accessibilityLabel("Record \(label)")
    .accessibilityValue(isRecording ? "Press a key" : hotKey.displayString)
    .accessibilityIdentifier("hotKeyRecorder.record")
  }

  private var recordingView: some View {
    HStack(spacing: 4) {
      if !pendingModifiers.isEmpty {
        Text(pendingModifiers.displayString)
          .font(.system(.body, design: .rounded))
      }
      Text("Press a key…")
        .foregroundStyle(.secondary)
        .font(.caption)
    }
  }

  // MARK: - Fn Toggle

  private var fnToggle: some View {
    Toggle(isOn: Binding(
      get: { hotKey.isFnKey && !isRecording },
      set: { useFn in
        if useFn {
          stopRecording()
          accept(.fnKey)
        } else {
          startRecording()
        }
      }
    )) {
      HStack(spacing: 4) {
        Text("🌐")
        Text("Use Fn key")
          .font(.subheadline)
      }
    }
    .toggleStyle(.checkbox)
    .accessibilityIdentifier("hotKeyRecorder.useFn")
  }

  private var clearButton: some View {
    Button {
      stopRecording()
      accept(.custom(keyCode: 49, modifiers: .option))
    } label: {
      Text("Reset")
        .font(.caption)
        .foregroundStyle(.secondary)
    }
    .buttonStyle(.plain)
    .accessibilityLabel("Reset \(label)")
    .accessibilityIdentifier("hotKeyRecorder.reset")
  }

  // MARK: - Key Recording

  private func startRecording() {
    stopRecording()
    isRecording = true
    pendingModifiers = []
    validationMessage = nil
    recordingObserver = NotificationCenter.default.addObserver(
      forName: Self.activationNotification, object: nil, queue: .main
    ) { notification in
      guard let owner = notification.object as? UUID, owner != recorderID else { return }
      MainActor.assumeIsolated { stopRecording() }
    }
    NotificationCenter.default.post(name: Self.activationNotification, object: recorderID)
    NotificationCenter.default.post(name: .speakHotKeyShouldPause, object: nil)

    let backend = ExtendedHotKeyBackend()
    backend.onEvent = { event in
      guard isRecording, event.phase == .pressed else { return }
      accept(event.hotKey)
    }
    backend.onFailure = {
      validationMessage = "Extended function-key monitoring stopped. Check Input Monitoring in System Settings."
    }
    if !CGPreflightListenEventAccess() { _ = CGRequestListenEventAccess() }
    if !backend.start() {
      validationMessage = "F21-F24 require Input Monitoring permission in System Settings."
    }
    extendedBackend = backend
    eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
      handleKeyEvent(event) ? nil : event
    }
  }

  private func stopRecording() {
    if let recordingObserver {
      NotificationCenter.default.removeObserver(recordingObserver)
      self.recordingObserver = nil
    }
    extendedBackend?.stop()
    extendedBackend = nil
    if let eventMonitor {
      NSEvent.removeMonitor(eventMonitor)
      self.eventMonitor = nil
    }
    if isRecording {
      isRecording = false
      pendingModifiers = []
      NotificationCenter.default.post(name: .speakHotKeyDidChange, object: nil)
    }
  }

  private func handleKeyEvent(_ event: NSEvent) -> Bool {
    guard isRecording else { return false }
    // Track modifier-only presses
    if KeyCodeMapping.modifierKeyCodes.contains(event.keyCode) {
      pendingModifiers = HotKey.ModifierSet(from: event.modifierFlags)
      return true
    }

    // Escape cancels recording
    if event.keyCode == 53 && pendingModifiers.isEmpty {
      stopRecording()
      return true
    }

    // Record the shortcut
    let modifiers = HotKey.ModifierSet(
      from: event.modifierFlags.intersection([.command, .shift, .option, .control])
    )

    if let character = event.charactersIgnoringModifiers?.unicodeScalars.first?.value,
       (UInt32(NSF21FunctionKey)...UInt32(NSF24FunctionKey)).contains(character) {
      accept(.hid(usage: 0x70 + character - UInt32(NSF21FunctionKey), modifiers: modifiers))
      return true
    }

    // Allow dedicated extended keys as single-key hotkeys, but keep ordinary typing keys modifier-gated.
    guard KeyCodeMapping.isSupportedCustomHotKey(
      keyCode: event.keyCode,
      hasModifiers: !modifiers.isEmpty
    ) else {
      validationMessage = KeyCodeMapping.unsupportedSingleKeyMessage
      return true
    }

    accept(.custom(keyCode: event.keyCode, modifiers: modifiers))
    return true
  }

  private func accept(_ value: HotKey) {
    NotificationCenter.default.post(name: Self.activationNotification, object: recorderID)
    if let message = validate(value) {
      validationMessage = message
      return
    }
    validationMessage = nil
    hotKey = value
    stopRecording()
  }
}

// MARK: - Modifier Display

extension HotKey.ModifierSet {
  var displayString: String {
    var parts: [String] = []
    if contains(.control) { parts.append("⌃") }
    if contains(.option) { parts.append("⌥") }
    if contains(.shift) { parts.append("⇧") }
    if contains(.command) { parts.append("⌘") }
    return parts.joined()
  }
}

// MARK: - Hotkey Lifecycle Notifications

public extension Notification.Name {
  /// Posted while recording a replacement hotkey so the active binding does not steal key events.
  static let speakHotKeyShouldPause = Notification.Name("speak.hotKeyShouldPause")

  /// Posted after recording finishes so the active hotkey can be re-registered.
  static let speakHotKeyDidChange = Notification.Name("speak.hotKeyDidChange")
}

#endif
