#if os(macOS)
import Foundation
import IOKit.hid
import os.log

/// Observes extended function keys that Carbon cannot represent, on any keyboard.
@MainActor
final class ExtendedHotKeyBackend {
    var onEvent: ((ExtendedHotKeyState.Event) -> Void)?
    var onFailure: (() -> Void)?

    private let log = Logger(subsystem: HotKeyLogging.subsystem, category: "ExtendedHotKeyBackend")
    private var manager: IOHIDManager?
    private var callbackContext: UnsafeMutableRawPointer?
    private var state = ExtendedHotKeyState()
    private typealias Context = HotKeyCallbackContext<ExtendedHotKeyBackend>

    @discardableResult
    func start() -> Bool {
        stop()
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, [
            kIOHIDDeviceUsagePageKey: 0x01,
            kIOHIDDeviceUsageKey: 0x06
        ] as CFDictionary)
        let usages = Array(ExtendedHotKeyState.keyUsages) + Array(ExtendedHotKeyState.modifierUsages)
        IOHIDManagerSetInputValueMatchingMultiple(manager, usages.map {
            [kIOHIDElementUsagePageKey: UInt32(0x07), kIOHIDElementUsageKey: $0]
        } as CFArray)

        let context = Context(owner: self).retainedPointer()
        IOHIDManagerRegisterInputValueCallback(manager, { context, result, _, value in
            guard let context, let backend = Context.context(from: context).owner else { return }
            // Both callbacks are scheduled exclusively on the main run loop.
            MainActor.assumeIsolated { backend.receive(value, result: result) }
        }, context)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, _, device in
            guard let context, let backend = Context.context(from: context).owner else { return }
            MainActor.assumeIsolated {
                backend.state.remove(device: IOHIDDeviceGetService(device)).forEach { backend.onEvent?($0) }
            }
        }, context)
        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        let result = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        self.manager = manager
        callbackContext = context
        guard result == kIOReturnSuccess else {
            log.error("Extended function-key listener failed to open: \(result)")
            stop()
            return false
        }
        return true
    }

    func stop() {
        if let callbackContext {
            Context.context(from: callbackContext).invalidate()
        }
        if let manager {
            Self.close(manager)
        }
        manager = nil
        if let callbackContext {
            Context.release(callbackContext)
        }
        callbackContext = nil
        state = ExtendedHotKeyState()
    }

    deinit {
        if let callbackContext {
            Context.context(from: callbackContext).invalidate()
        }
        if let manager {
            Self.close(manager)
        }
        if let callbackContext {
            Context.release(callbackContext)
        }
    }

    private nonisolated static func close(_ manager: IOHIDManager) {
        IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue)
        IOHIDManagerRegisterInputValueCallback(manager, nil, nil)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, nil, nil)
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
    }

    private func receive(_ value: IOHIDValue, result: IOReturn) {
        guard result == kIOReturnSuccess else {
            log.error("Extended function-key input failed: \(result)")
            stop()
            onFailure?()
            return
        }
        let element = IOHIDValueGetElement(value)
        guard IOHIDElementGetUsagePage(element) == 0x07 else { return }
        if let event = state.receive(
            device: IOHIDDeviceGetService(IOHIDElementGetDevice(element)),
            usage: IOHIDElementGetUsage(element),
            isDown: IOHIDValueGetIntegerValue(value) != 0
        ) {
            onEvent?(event)
        }
    }
}
#endif
