#if os(macOS)
import AppKit
import Foundation
import os.log

/// Unified logging subsystem for SpeakHotKeys, matching the host app's bundle
/// identifier so hotkey logs show up under the same `log stream` filter as the
/// rest of the app. (SpeakHotKeys has no SpeakCore dependency, so it cannot use
/// `SpeakLogger` directly.)
enum HotKeyLogging {
  static let subsystem = Bundle.main.bundleIdentifier ?? "com.justspeaktoit"
}

/// The main hotkey engine — manages backends and gesture detection.
///
/// Supports simultaneous bindings:
/// - `.fnKey`: Uses CGEvent tap + NSEvent fallback (proven Fn detection)
/// - `.custom(keyCode:modifiers:)`: Uses Carbon `RegisterEventHotKey`
/// - `.hid(usage:modifiers:)`: Observes F21-F24 on any keyboard
///
/// Both modes feed into the same `GestureDetector`, so hold/tap/double-tap
/// gestures work identically regardless of which key is configured.
///
/// Usage:
/// ```swift
/// let engine = HotKeyEngine()
/// let token = engine.register(gesture: .holdStart) { event in
///     // start recording
/// }
/// engine.start(for: .fnKey)
/// ```
@MainActor
public final class HotKeyEngine: ObservableObject {
  /// The currently active hotkey.
  @Published public private(set) var activeHotKey: HotKey?

  /// Whether the engine is currently monitoring.
  @Published public private(set) var isMonitoring = false

  /// Whether the key is currently held down.
  @Published public private(set) var isKeyDown = false
  @Published public private(set) var failedHotKeys: [HotKey] = []

  public let gestureDetector: GestureDetector

  private let log = Logger(subsystem: HotKeyLogging.subsystem, category: "HotKeyEngine")
  private let fnBackend = FnKeyBackend()
  private var fnIsMonitoring = false
  private var carbonBackends: [HotKey: CarbonKeyBackend] = [:]
  private let extendedBackend = ExtendedHotKeyBackend()
  private var extendedHotKeys: Set<HotKey> = []
  private var pressedSources: Set<String> = []
  private var listeners: [HotKeyGesture: [UUID: (HotKeyEvent) -> Void]] = [:]
  private var pressListeners: [UUID: (HotKeyPressEvent) -> Void] = [:]

  public init(configuration: HotKeyConfiguration = HotKeyConfiguration()) {
    self.gestureDetector = GestureDetector(configuration: configuration)

    gestureDetector.onGesture = { [weak self] event in
      self?.fireListeners(event: event)
    }
    gestureDetector.onPress = { [weak self] event in
      self?.pressListeners.values.forEach { $0(event) }
    }

    fnBackend.onKeyDown = { [weak self] source in
      self?.receiveKeyDown(source: "fn", label: source)
    }
    fnBackend.onKeyUp = { [weak self] source in
      self?.receiveKeyUp(source: "fn", label: source)
    }

    extendedBackend.onEvent = { [weak self] event in
      guard let self, self.extendedHotKeys.contains(event.hotKey) else { return }
      switch event.phase {
      case .pressed: self.receiveKeyDown(source: event.source, label: event.hotKey.displayString)
      case .released: self.receiveKeyUp(source: event.source, label: event.hotKey.displayString)
      case .reset: self.cancelSource(event.source)
      }
    }
    extendedBackend.onFailure = { [weak self] in
      guard let self else { return }
      self.failedHotKeys.append(contentsOf: self.extendedHotKeys)
      self.extendedHotKeys.removeAll()
      for source in self.pressedSources.filter({ $0.hasPrefix("hid:") }) {
        self.cancelSource(source)
      }
      self.isMonitoring = self.fnIsMonitoring || !self.carbonBackends.isEmpty
    }
  }

  // MARK: - Start / Stop

  /// Start monitoring for the given hotkey.
  public func start(for hotKey: HotKey) {
    start(for: [hotKey])
  }

  /// Registers every distinct binding without replacing the primary shortcut.
  public func start(for hotKeys: [HotKey]) {
    stop()
    activeHotKey = hotKeys.first
    var seen: Set<HotKey> = []
    for (index, hotKey) in hotKeys.enumerated() where seen.insert(hotKey).inserted {
      guard hotKey.isSupportedForGlobalMonitoring else {
        failedHotKeys.append(hotKey)
        log.error("Refusing unsupported global hotkey: \(hotKey.displayString)")
        continue
      }
      switch hotKey {
      case .fnKey:
        fnIsMonitoring = fnBackend.start()
        if fnIsMonitoring {
          isMonitoring = true
        } else {
          failedHotKeys.append(hotKey)
        }
      case .custom(let keyCode, let modifiers):
        startCarbon(hotKey, keyCode: keyCode, modifiers: modifiers, index: index)
      case .hid:
        extendedHotKeys.insert(hotKey)
      }
    }
    if !extendedHotKeys.isEmpty {
      if extendedBackend.start() {
        isMonitoring = true
      } else {
        failedHotKeys.append(contentsOf: extendedHotKeys)
        extendedHotKeys.removeAll()
      }
    }
  }

  /// Stop all monitoring.
  ///
  /// A hold that is in progress ends with a balanced `holdEnd`, so listeners
  /// never keep a hold-started recording open after the backend goes away.
  public func stop() {
    fnBackend.stop()
    fnIsMonitoring = false
    carbonBackends.values.forEach { $0.stop() }
    carbonBackends.removeAll()
    extendedBackend.stop()
    extendedHotKeys.removeAll()
    failedHotKeys.removeAll()
    pressedSources.removeAll()
    isMonitoring = false
    isKeyDown = false
    activeHotKey = nil
    gestureDetector.reset(source: "engine stop")
  }

  /// Update timing configuration.
  public func updateConfiguration(_ configuration: HotKeyConfiguration) {
    gestureDetector.configuration = configuration
  }

  // MARK: - Listener Registration

  /// Register a handler for a specific gesture. Returns a token for unregistration.
  @discardableResult
  public func register(gesture: HotKeyGesture, handler: @escaping (HotKeyEvent) -> Void) -> HotKeyListenerToken {
    let id = UUID()
    var handlers = listeners[gesture, default: [:]]
    handlers[id] = handler
    listeners[gesture] = handlers
    return HotKeyListenerToken(id: id, gesture: gesture)
  }

  /// Convenience: register with a simple closure (no event parameter).
  @discardableResult
  public func register(gesture: HotKeyGesture, handler: @escaping () -> Void) -> HotKeyListenerToken {
    register(gesture: gesture) { _ in handler() }
  }

  /// Unregister a previously registered handler.
  public func unregister(_ token: HotKeyListenerToken) {
    listeners[token.gesture]?[token.id] = nil
  }

  /// Register a handler for raw press edges (down, up, reset). Edges arrive
  /// before the gesture they produce and never change gesture semantics.
  @discardableResult
  public func registerPress(handler: @escaping (HotKeyPressEvent) -> Void) -> HotKeyPressListenerToken {
    let id = UUID()
    pressListeners[id] = handler
    return HotKeyPressListenerToken(id: id)
  }

  /// Unregister a press-edge handler.
  public func unregister(_ token: HotKeyPressListenerToken) {
    pressListeners[token.id] = nil
  }

  // MARK: - Private

  private func startCarbon(_ hotKey: HotKey, keyCode: UInt16, modifiers: HotKey.ModifierSet, index: Int) {
    let backend = CarbonKeyBackend(hotKeyID: UInt32(index + 1))
    let sourceID = "carbon:\(index)"
    backend.onKeyDown = { [weak self] _ in
      self?.receiveKeyDown(source: sourceID, label: hotKey.displayString)
    }
    backend.onKeyUp = { [weak self] _ in
      self?.receiveKeyUp(source: sourceID, label: hotKey.displayString)
    }
    if backend.start(keyCode: keyCode, modifiers: modifiers) {
      carbonBackends[hotKey] = backend
      isMonitoring = true
    } else {
      failedHotKeys.append(hotKey)
    }
  }

  func receiveKeyDown(source: String, label: String) {
    guard pressedSources.insert(source).inserted else { return }
    isKeyDown = true
    gestureDetector.keyDown(source: label)
  }

  func receiveKeyUp(source: String, label: String) {
    guard pressedSources.remove(source) != nil, pressedSources.isEmpty else { return }
    isKeyDown = false
    gestureDetector.keyUp(source: label)
  }

  func cancelSource(_ source: String) {
    guard pressedSources.remove(source) != nil, pressedSources.isEmpty else { return }
    isKeyDown = false
    gestureDetector.reset(source: "input disconnected")
  }

  private func fireListeners(event: HotKeyEvent) {
    listeners[event.gesture]?.values.forEach { handler in
      handler(event)
    }
  }
}

#endif
