#if os(macOS)
import AppKit
import Carbon
import Foundation
import os.log

/// Detects arbitrary key combinations using the Carbon `RegisterEventHotKey` API.
///
/// Handles both `kEventHotKeyPressed` and `kEventHotKeyReleased` to support
/// hold gesture detection. Works globally even when app is not focused.
@MainActor
final class CarbonKeyBackend {
  var onKeyDown: ((String) -> Void)?
  var onKeyUp: ((String) -> Void)?

  private let log = Logger(subsystem: HotKeyLogging.subsystem, category: "CarbonKeyBackend")
  private var hotKeyRef: EventHotKeyRef?
  private var eventHandler: EventHandlerRef?
  /// The handler's retained `userData`, released once the handler is removed.
  private var eventHandlerContext: UnsafeMutableRawPointer?
  private var currentKeyCode: UInt16 = 0
  private var currentModifiers: HotKey.ModifierSet = []

  /// Unique Carbon hotkey signature for SpeakHotKeys.
  private let hotKeySignature: UInt32 = 0x5348_4B00  // "SHK\0"
  private let hotKeyID: UInt32

  init(hotKeyID: UInt32 = 1) {
    self.hotKeyID = hotKeyID
  }

  @discardableResult
  func start(keyCode: UInt16, modifiers: HotKey.ModifierSet) -> Bool {
    stop()
    currentKeyCode = keyCode
    currentModifiers = modifiers

    guard installEventHandler() else { return false }
    let didRegister = registerHotKey(keyCode: keyCode, modifiers: modifiers)
    if !didRegister {
      removeEventHandler()
    }
    return didRegister
  }

  func stop() {
    unregisterHotKey()
    removeEventHandler()
  }

  deinit {
    if let ref = hotKeyRef {
      UnregisterEventHotKey(ref)
    }
    if let handler = eventHandler {
      RemoveEventHandler(handler)
    }
    if let eventHandlerContext {
      Context.release(eventHandlerContext)
    }
  }

  private typealias Context = HotKeyCallbackContext<CarbonKeyBackend>

  // MARK: - Carbon Event Handler

  private func installEventHandler() -> Bool {
    guard eventHandler == nil else { return true }

    var eventTypes = [
      EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
      EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
    ]

    let context = Context(owner: self).retainedPointer()

    let status = InstallEventHandler(
      GetApplicationEventTarget(),
      { _, event, userData -> OSStatus in
        guard let userData, let event else { return OSStatus(eventNotHandledErr) }
        let context = HotKeyCallbackContext<CarbonKeyBackend>.context(from: userData)
        guard let backend = context.owner else { return OSStatus(eventNotHandledErr) }
        return backend.handleCarbonEvent(event, context: context)
      },
      eventTypes.count,
      &eventTypes,
      context,
      &eventHandler
    )

    if status != noErr {
      eventHandler = nil
      Context.release(context)
      log.error("Failed to install Carbon event handler: \(status)")
      return false
    }
    eventHandlerContext = context
    return true
  }

  /// Cuts the handler off from this backend, removes it, then gives back its
  /// retained context. Carbon never calls a removed handler.
  private func removeEventHandler() {
    guard let context = eventHandlerContext else { return }
    Context.context(from: context).invalidate()
    if let handler = eventHandler {
      RemoveEventHandler(handler)
      eventHandler = nil
    }
    eventHandlerContext = nil
    Context.release(context)
  }

  private func registerHotKey(keyCode: UInt16, modifiers: HotKey.ModifierSet) -> Bool {
    let hotKeyIDSpec = EventHotKeyID(signature: hotKeySignature, id: hotKeyID)
    let status = RegisterEventHotKey(
      UInt32(keyCode),
      modifiers.carbonFlags,
      hotKeyIDSpec,
      GetApplicationEventTarget(),
      0,
      &hotKeyRef
    )

    if status != noErr {
      log.error("Failed to register Carbon hotkey (keyCode=\(keyCode)): \(status)")
      return false
    } else {
      log.info("Registered Carbon hotkey: keyCode=\(keyCode), modifiers=\(modifiers.rawValue)")
      return true
    }
  }

  private func unregisterHotKey() {
    if let ref = hotKeyRef {
      UnregisterEventHotKey(ref)
      hotKeyRef = nil
    }
  }

  private nonisolated func handleCarbonEvent(_ event: EventRef, context: Context) -> OSStatus {
    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
      event,
      UInt32(kEventParamDirectObject),
      UInt32(typeEventHotKeyID),
      nil,
      MemoryLayout<EventHotKeyID>.size,
      nil,
      &hotKeyID
    )

    guard status == noErr else { return OSStatus(eventNotHandledErr) }
    guard hotKeyID.signature == hotKeySignature, hotKeyID.id == self.hotKeyID else {
      return OSStatus(eventNotHandledErr)
    }

    let eventKind = GetEventKind(event)
    DispatchQueue.main.async { [weak self] in
      guard let self, context.owner === self else { return }
      switch Int(eventKind) {
      case kEventHotKeyPressed:
        self.onKeyDown?("carbon")
      case kEventHotKeyReleased:
        self.onKeyUp?("carbon")
      default:
        break
      }
    }

    return noErr
  }
}

#endif
