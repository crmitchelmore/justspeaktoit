import CoreFoundation
import Foundation

/// A user-enabled readiness session in which the containing iOS app stays
/// alive and can service microphone commands from the keyboard immediately.
///
/// The keyboard never records audio. It only reads this liveness record and
/// writes nonce-scoped handoff commands. The containing app refreshes the
/// heartbeat while its foreground-started audio session is alive, preventing a
/// stale preference from making the keyboard promise a microphone that iOS has
/// already suspended. The app separately enforces the five-minute admission window
/// against a continuous clock.
public struct KeyboardInstantDictationSession: Codable, Equatable, Sendable {
    public static let schemaVersion = 1

    public enum Phase: String, Codable, Equatable, Sendable {
        case ready
        case recording
    }

    public let schemaVersion: Int
    public let startedAt: Date
    public let lastHeartbeatAt: Date
    public let phase: Phase
    fileprivate var heartbeatUptime: TimeInterval?
    fileprivate var recoveryStartedAt: Date?
    public var isRecovering: Bool { recoveryStartedAt != nil }

    public init(
        schemaVersion: Int = Self.schemaVersion,
        startedAt: Date,
        lastHeartbeatAt: Date,
        phase: Phase
    ) {
        self.schemaVersion = schemaVersion
        self.startedAt = startedAt
        self.lastHeartbeatAt = lastHeartbeatAt
        self.phase = phase
    }
}

/// App Group-backed preference and liveness state for the containing app's
/// Instant Dictation audio session. Audio and transcript content never enter
/// this store.
/// `@unchecked` only because `UserDefaults` lacks a Sendable annotation in the
/// SDK: all stored properties are immutable references, `UserDefaults` is
/// documented thread-safe, and the `NSLock` serializes every
/// read-modify-write.
public final class KeyboardInstantDictationStore: @unchecked Sendable {
    public static let shared = KeyboardInstantDictationStore()
    public static let heartbeatLifetime: TimeInterval = 4

    private static let setupKey = "keyboardInstantDictation.setupRequestedAt"
    private static let consumedSetupKey = "keyboardInstantDictation.lastConsumedSetup"
    private static let sessionKey = "keyboardInstantDictation.session.v1"
    private static let enabledKey = "keyboardInstantDictation.enabled.v1"
    // Kept in its own key rather than inside the session record: the record is
    // schema-versioned and rejected wholesale on a mismatch, and a reason for
    // an ended session has to outlive the session it describes.
    private static let endReasonKey = "keyboardInstantDictation.lastEndReason.v1"

    private let uptime: @Sendable () -> TimeInterval
    private let defaults: UserDefaults?
    private let lock = NSLock()

    public convenience init() {
        self.init(defaults: AppGroupAvailability.verifiedDefaults())
    }

    /// Injectable for deterministic tests. Passing `nil` models a missing or
    /// inaccessible App Group.
    public convenience init(defaults: UserDefaults?) {
        self.init(defaults: defaults, uptime: { ProcessInfo.processInfo.systemUptime })
    }

    init(defaults: UserDefaults?, uptime: @escaping @Sendable () -> TimeInterval) {
        self.uptime = uptime
        self.defaults = defaults
    }

    public var isAvailable: Bool {
        defaults != nil
    }

    public var isEnabled: Bool {
        lock.withLock { isEnabledUnlocked }
    }

    /// Disabling clears any live session in the same locked transaction, so a
    /// concurrent `start()` can neither observe `enabled == false` with a
    /// session still present nor create a fresh session after the clear.
    public func setEnabled(_ enabled: Bool) {
        guard let defaults else { return }
        lock.withLock {
            defaults.set(enabled, forKey: Self.enabledKey)
            if !enabled {
                clearUnlocked()
                // The store's contract is that a nil reason means "ended by the
                // user". A readiness failure recorded before the user turned
                // Instant Dictation off describes a session they have since
                // replaced with a decision, so it must not outlive it.
                defaults.removeObject(forKey: Self.endReasonKey)
            }
            defaults.synchronize()
        }
    }

    /// Creates a readiness session. The enabled check (and, with
    /// `enabling: true`, the enable write itself) happens inside the same lock
    /// as the session write, so `start()` can never race `setEnabled(false)`
    /// into a session that outlives the disable.
    ///
    /// - Parameter enabling: When `true`, atomically turns the preference on
    ///   with the new session — the consent path, where enable + start must be
    ///   one transaction. When `false` (default), returns `nil` while disabled.
    @discardableResult
    public func start(now: Date = Date(), enabling: Bool = false) -> KeyboardInstantDictationSession? {
        guard let defaults else { return nil }
        return lock.withLock {
            if enabling {
                defaults.set(true, forKey: Self.enabledKey)
            } else if !isEnabledUnlocked {
                return nil
            }
            guard let session = createSessionUnlocked(now: now) else {
                if enabling { defaults.set(false, forKey: Self.enabledKey) }
                return nil
            }
            return session
        }
    }

    /// One foreground action authorizes this session only, including after
    /// upgrading from a version that persisted an automatic-start preference.
    public func startTemporarySession(now: Date = Date()) -> KeyboardInstantDictationSession? {
        lock.withLock {
            defaults?.removeObject(forKey: Self.enabledKey)
            return createSessionUnlocked(now: now)
        }
    }

    private func createSessionUnlocked(now: Date) -> KeyboardInstantDictationSession? {
        var session = KeyboardInstantDictationSession(startedAt: now, lastHeartbeatAt: now, phase: .ready)
        session.heartbeatUptime = uptime()
        guard writeUnlocked(session) else { return nil }
        defaults?.removeObject(forKey: Self.endReasonKey)
        return session
    }

    /// Opens the setup sheet on the next manual foreground entry. This flag
    /// conveys navigation only. Only the app's Start button can take the mic.
    public func requestSetup(now: Date = Date()) {
        defaults?.set(now, forKey: Self.setupKey)
        defaults?.synchronize()
    }

    public func consumeSetupRequest(now: Date = Date()) -> Bool {
        lock.withLock {
            guard let date = defaults?.object(forKey: Self.setupKey) as? Date else { return false }
            guard date != defaults?.object(forKey: Self.consumedSetupKey) as? Date else { return false }
            defaults?.set(date, forKey: Self.consumedSetupKey)
            defaults?.synchronize()
            return (0...120).contains(now.timeIntervalSince(date))
        }
    }

    @discardableResult
    public func heartbeat(
        phase: KeyboardInstantDictationSession.Phase? = nil,
        now: Date = Date()
    ) -> KeyboardInstantDictationSession? {
        updateHeartbeat(phase: phase, recovering: false, now: now)
    }

    public func beginAudioRecovery(now: Date = Date()) -> KeyboardInstantDictationSession? {
        // Older readers understand the busy phase. New readers also see why the mic is busy.
        updateHeartbeat(phase: .recording, recovering: true, now: now)
    }

    private func updateHeartbeat(
        phase: KeyboardInstantDictationSession.Phase?, recovering: Bool, now: Date
    ) -> KeyboardInstantDictationSession? {
        lock.withLock {
            guard let current = readUnlocked() else {
                clearUnlocked()
                return nil
            }
            var updated = KeyboardInstantDictationSession(
                startedAt: current.startedAt,
                lastHeartbeatAt: now,
                phase: phase ?? current.phase
            )
            updated.heartbeatUptime = uptime()
            updated.recoveryStartedAt = recovering ? now : (phase == nil ? current.recoveryStartedAt : nil)
            return writeUnlocked(updated) ? updated : nil
        }
    }

    public func activeSession(clearingStaleRecord: Bool = false) -> KeyboardInstantDictationSession? {
        readActiveSession(at: nil, clearingStaleRecord: clearingStaleRecord)
    }

    public func activeSession(
        now: Date = Date(), clearingStaleRecord: Bool = false
    ) -> KeyboardInstantDictationSession? {
        readActiveSession(at: now, clearingStaleRecord: clearingStaleRecord)
    }

    private func readActiveSession(
        at now: Date?,
        clearingStaleRecord: Bool = false
    ) -> KeyboardInstantDictationSession? {
        lock.withLock {
            guard let session = readUnlocked() else { return nil }
            let age = (now ?? Date()).timeIntervalSince(session.lastHeartbeatAt)
            // A wall-clock rollback cannot cancel a live recording. Both processes share system uptime.
            let heartbeatIsFresh: Bool
            if age < 0, let sample = session.heartbeatUptime {
                heartbeatIsFresh = (0...Self.heartbeatLifetime).contains(uptime() - sample)
            } else {
                heartbeatIsFresh = (-1...Self.heartbeatLifetime).contains(age)
            }
            guard heartbeatIsFresh else {
                if clearingStaleRecord, age > Self.heartbeatLifetime {
                    clearUnlocked()
                }
                return nil
            }
            return session
        }
    }

    public func end() {
        lock.withLock {
            clearUnlocked()
        }
    }

    /// Why the most recent readiness session ended, or `nil` when the last one
    /// was ended by the user. Readable from the keyboard process, which never
    /// sees the containing app's in-memory error state (issue #995).
    public var lastEndReason: InstantDictationReadinessEndReason? {
        lock.withLock {
            guard let raw = defaults?.string(forKey: Self.endReasonKey) else { return nil }
            return InstantDictationReadinessEndReason(rawValue: raw)
        }
    }

    /// Records why readiness ended. Passing `nil` clears it, which every
    /// successful start does, so a stale reason can never explain a live
    /// session.
    public func recordEndReason(_ reason: InstantDictationReadinessEndReason?) {
        guard let defaults else { return }
        lock.withLock {
            if let reason {
                defaults.set(reason.rawValue, forKey: Self.endReasonKey)
            } else {
                defaults.removeObject(forKey: Self.endReasonKey)
            }
            defaults.synchronize()
        }
    }

    private var isEnabledUnlocked: Bool {
        defaults?.bool(forKey: Self.enabledKey) ?? false
    }

    private func writeUnlocked(_ session: KeyboardInstantDictationSession) -> Bool {
        guard let defaults, let data = try? JSONEncoder().encode(session) else { return false }
        defaults.set(data, forKey: Self.sessionKey)
        defaults.synchronize()
        return true
    }

    private func readUnlocked() -> KeyboardInstantDictationSession? {
        guard let data = defaults?.data(forKey: Self.sessionKey),
              let session = try? JSONDecoder().decode(KeyboardInstantDictationSession.self, from: data),
              session.schemaVersion == KeyboardInstantDictationSession.schemaVersion else {
            return nil
        }
        return session
    }

    private func clearUnlocked() {
        defaults?.removeObject(forKey: Self.sessionKey)
        defaults?.synchronize()
    }
}
