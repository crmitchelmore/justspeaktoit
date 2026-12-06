import CoreFoundation
import Foundation

/// Payload-free Darwin notifications used only as wake-up hints. Darwin
/// notifications carry no payload at all, so the command, nonce and text stay
/// in the App Group records and are validated there; these say only "look
/// again, now".
///
/// There are two, one per direction:
/// * `requestChanged` — extension → app (issue #712).
/// * `statusChanged` — app → extension (issue #990). Without it the keyboard
///   learned about a phase change or a new interim only on its next poll tick.
public enum KeyboardHandoffSignal {
    // Stored as String (Sendable) and bridged to CFString at each use site,
    // so the shared static needs no concurrency escape hatch.
    private static let requestChangedName = ReleaseTrain.current.namespace(
        "com.justspeaktoit.keyboardHandoff.requestChanged"
    )
    private static let statusChangedName = ReleaseTrain.current.namespace(
        "com.justspeaktoit.keyboardHandoff.statusChanged"
    )

    public static func postRequestChanged() {
        post(requestChangedName)
    }

    /// Posted by the containing app after every write the extension is waiting
    /// on: a phase transition, an interim update, or a new pickup offer.
    /// Fire-and-forget — a dropped notification costs only the poll interval,
    /// which is why the safety-net poll remains.
    public static func postStatusChanged() {
        post(statusChangedName)
    }

    public static func observeRequestChanges(
        _ handler: @escaping @Sendable () -> Void
    ) -> KeyboardHandoffSignalObservation {
        KeyboardHandoffSignalObservation(name: requestChangedName as CFString, handler: handler)
    }

    public static func observeStatusChanges(
        _ handler: @escaping @Sendable () -> Void
    ) -> KeyboardHandoffSignalObservation {
        KeyboardHandoffSignalObservation(name: statusChangedName as CFString, handler: handler)
    }

    private static func post(_ name: String) {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(name as CFString),
            nil,
            nil,
            true
        )
    }
}

/// A Darwin notification subscription that delivers **at most one pending
/// wake-up at a time**, and that can be switched off synchronously.
///
/// Both properties matter because a Darwin name is globally postable and
/// carries no payload. Enqueuing one main-queue block, and one main-actor
/// task, per notification let any local process build an arbitrary backlog of
/// stale refreshes on a keyboard extension's main actor simply by posting the
/// name in a loop — the extension has a hard CPU and memory budget and would
/// become unresponsive. Coalescing costs nothing in freshness: the handler
/// re-reads the shared record when it runs, so one delivery after a burst
/// observes exactly the same state as the last of N deliveries would.
///
/// The handler is always invoked on the **main queue**, so a `@MainActor`
/// consumer can run straight through with `MainActor.assumeIsolated` rather
/// than allocating a task per notification.
///
/// `invalidate()` exists because removing the last reference is not enough. A
/// wake-up already sitting on the main queue would still run its handler after
/// a keyboard has been dismissed, and that handler can re-advertise a target
/// or act on a document the extension no longer owns.
///
/// The notification centre holds a retained ``Delivery`` context, never this
/// object: a callback racing teardown resolves a live context that has already
/// been invalidated, instead of a freed observation. The context's
/// registration reference is released once the observer is removed.
public final class KeyboardHandoffSignalObservation: @unchecked Sendable {
    private let delivery: Delivery

    fileprivate init(name: CFString, handler: @escaping @Sendable () -> Void) {
        delivery = Delivery(name: name, handler: handler)
        delivery.register()
    }

    /// Stops delivering, including any wake-up already queued. Idempotent, and
    /// safe to call from any thread.
    public func invalidate() {
        delivery.unregister()
    }

    var isRegisteredForTesting: Bool { delivery.isRegistered }

    deinit {
        delivery.unregister()
    }

    /// The notification centre's context: the coalescing state and handler.
    private final class Delivery: @unchecked Sendable {
        private let name: CFString
        private let handler: @Sendable () -> Void
        private let lock = NSLock()
        private var isDeliveryPending = false
        private var isInvalidated = false
        private var registration: Unmanaged<Delivery>?

        init(name: CFString, handler: @escaping @Sendable () -> Void) {
            self.name = name
            self.handler = handler
        }

        var isRegistered: Bool { lock.withLock { registration != nil } }

        func register() {
            let retained = Unmanaged.passRetained(self)
            lock.withLock { registration = retained }
            CFNotificationCenterAddObserver(
                CFNotificationCenterGetDarwinNotifyCenter(),
                retained.toOpaque(),
                { _, observer, _, _, _ in
                    guard let observer else { return }
                    let delivery = Unmanaged<Delivery>.fromOpaque(observer).takeUnretainedValue()
                    guard delivery.beginDeliveryIfIdle() else { return }
                    DispatchQueue.main.async {
                        // Cleared before the handler runs, so a notification posted
                        // *while* it runs still schedules a fresh delivery and no
                        // change is missed.
                        guard delivery.endDeliveryAndShouldRun() else { return }
                        delivery.handler()
                    }
                },
                name,
                nil,
                .deliverImmediately
            )
        }

        /// Invalidates, removes the observer and then releases the centre's
        /// reference. Darwin notifications are delivered through the main
        /// thread's run loop, so the release waits for the main queue: a
        /// callback already running finishes on a live, invalidated context.
        func unregister() {
            let retained = lock.withLock { () -> Unmanaged<Delivery>? in
                isInvalidated = true
                defer { registration = nil }
                return registration
            }
            guard let retained else { return }
            CFNotificationCenterRemoveObserver(
                CFNotificationCenterGetDarwinNotifyCenter(), retained.toOpaque(), CFNotificationName(name), nil
            )
            guard !Thread.isMainThread else { return retained.release() }
            DispatchQueue.main.async { retained.release() }
        }

        private func beginDeliveryIfIdle() -> Bool {
            lock.withLock {
                guard !isInvalidated, !isDeliveryPending else { return false }
                isDeliveryPending = true
                return true
            }
        }

        private func endDeliveryAndShouldRun() -> Bool {
            lock.withLock {
                isDeliveryPending = false
                return !isInvalidated
            }
        }
    }
}
