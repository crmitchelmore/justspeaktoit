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
  @State private var fnBackend: FnKeyBackend?
  @State private var isRecordingFn = false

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

      Text("Fn must be sent to macOS by your keyboard. Some external keyboards use it internally "
        + "and cannot use Fn alone as a shortcut. Choose another key if Fn is not detected.")
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)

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
    .accessibilityValue(isRecording ? recordingPrompt : hotKey.displayString)
    .accessibilityIdentifier("hotKeyRecorder.record")
  }

  private var recordingView: some View {
    HStack(spacing: 4) {
      if !pendingModifiers.isEmpty {
        Text(pendingModifiers.displayString)
          .font(.system(.body, design: .rounded))
      }
      Text(recordingPrompt)
        .foregroundStyle(.secondary)
        .font(.caption)
    }
  }

  private var recordingPrompt: String {
    isRecordingFn ? "Press and release Fn…" : "Press a key…"
  }

  // MARK: - Fn Toggle

  private var fnToggle: some View {
    Toggle(isOn: Binding(
      get: { isRecordingFn || (hotKey.isFnKey && !isRecording) },
      set: { useFn in
        if useFn {
          startRecording(fnOnly: true)
        } else if isRecordingFn {
          stopRecording()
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

}

// MARK: - Key Recording

extension HotKeyRecorder {

  private func startRecording(fnOnly: Bool = false) {
    stopRecording()
    isRecording = true
    isRecordingFn = fnOnly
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

    if !CGPreflightListenEventAccess() { _ = CGRequestListenEventAccess() }
    eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
      if isRecordingFn && event.type == .flagsChanged {
        if !event.modifierFlags.isDisjoint(with: [.command, .shift, .option, .control]) {
          rejectFnCombination()
        }
        return event
      }
      guard event.type == .keyDown else { return event }
      return handleKeyEvent(event) ? nil : event
    }
    if fnOnly {
      startFnVerification()
      return
    }

    let backend = ExtendedHotKeyBackend()
    backend.onEvent = { event in
      guard isRecording, event.phase == .pressed else { return }
      accept(event.hotKey)
    }
    backend.onFailure = {
      validationMessage = "Extended function-key monitoring stopped. Check Input Monitoring in System Settings."
    }
    if !backend.start() {
      validationMessage = "F21-F24 require Input Monitoring permission in System Settings."
    }
    extendedBackend = backend
  }

  private func startFnVerification() {
    let listener = FnKeyBackend()
    listener.onKeyDown = { _ in
      if !NSEvent.modifierFlags.isDisjoint(with: [.command, .shift, .option, .control]) {
        rejectFnCombination()
      }
    }
    // Commit on release so rearming transcription cannot interpret verification as a recording gesture.
    listener.onKeyUp = { _ in
      guard isRecording, isRecordingFn else { return }
      accept(.fnKey)
    }
    if !listener.start() {
      validationMessage = "Fn monitoring could not start. Check Input Monitoring in System Settings."
    }
    fnBackend = listener
  }

  private func stopRecording() {
    if let recordingObserver {
      NotificationCenter.default.removeObserver(recordingObserver)
      self.recordingObserver = nil
    }
    extendedBackend?.stop()
    extendedBackend = nil
    fnBackend?.stop()
    fnBackend = nil
    if let eventMonitor {
      NSEvent.removeMonitor(eventMonitor)
      self.eventMonitor = nil
    }
    if isRecording {
      isRecording = false
      isRecordingFn = false
      pendingModifiers = []
      NotificationCenter.default.post(name: .speakHotKeyDidChange, object: nil)
    }
  }

  private func handleKeyEvent(_ event: NSEvent) -> Bool {
    guard isRecording else { return false }
    if isRecordingFn {
      if event.keyCode == 53 {
        stopRecording()
      } else if event.keyCode != 63 {
        rejectFnCombination()
      }
      return true
    }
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

  private func rejectFnCombination() {
    stopRecording()
    validationMessage = "Fn was not pressed on its own. Your shortcut is unchanged. Select Use Fn key to try again."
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
