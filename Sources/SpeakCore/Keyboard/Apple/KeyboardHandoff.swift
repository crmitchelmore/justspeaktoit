import Foundation

/// Cross-process handoff store for keyboard dictation (issue #712).
///
/// App and keyboard extension are separate processes, so an in-process lock
/// cannot make whole-record read-modify-write safe: the app's interim update
/// could re-write a record the extension had just cancelled, resurrecting a
/// closed recording. The v4 layout removes every cross-process
/// read-modify-write by giving each key exactly one writing process:
///
/// | Key            | Writer            | Contents                            |
/// |----------------|-------------------|-------------------------------------|
/// | `intent.v4`    | keyboard extension| request identity + monotonic command|
/// | `status.v4`    | containing app    | app-side phase, transcript, failure |
/// | `interim.v4`   | containing app    | live transcript text only           |
///
/// Readers merge the keys into the familiar `KeyboardHandoffRecord`. Commands
/// travel in the extension's own key with a monotonic sequence, so no app
/// write can overwrite them; interim text lives apart from control state, so
/// a text update cannot regress a phase; expiry is derived at read time and
/// never written back. Every mutation validates the request identity, so a
/// suspended old process cannot affect a replacement request.
public final class KeyboardHandoffStore: @unchecked Sendable {
    public static let appGroupIdentifier = ReleaseTrain.current.iosAppGroup
    public static let shared = KeyboardHandoffStore()

    public static let requestLifetime: TimeInterval = 3 * 60
    public static let transcriptionLifetime: TimeInterval = 90
    public static let resultLifetime: TimeInterval = 60

    /// An interim update refreshes the app-owned status expiry so a long
    /// dictation cannot time out mid-sentence. Rewriting it on *every* interim
    /// costs an encode plus an App Group write several times a second for no
    /// benefit, so it is skipped while this much of the lifetime still remains
    /// (issue #990).
    public static let statusExpiryRefreshThreshold: TimeInterval = 2 * 60

    /// Which process this store instance is running in. Writes are routed to
    /// the process's own key so cross-process ownership is structural.
    public enum Role: Sendable {
        case containingApp
        case keyboardExtension

        public static var detected: Role {
            Bundle.main.bundleURL.pathExtension == "appex" ? .keyboardExtension : .containingApp
        }
    }

    static let intentKey = "keyboardHandoff.intent.v4"
    static let statusKey = "keyboardHandoff.status.v4"
    static let interimKey = "keyboardHandoff.interim.v4"
    static let legacyRecordKey = "keyboardHandoff.record.v3"
    static let observationKey = "keyboardHandoff.extensionObservation.v3"

    let defaults: UserDefaults?
    let role: Role
    /// Wakes the keyboard extension after an app-side write (issue #990).
    /// Injectable so host tests can count the wakes without a Darwin centre.
    let announceStatusChange: @Sendable () -> Void
    /// Serialises this process's own writes; cross-process safety comes from
    /// per-key ownership, not from this lock.
    let lock = NSLock()
    private let coordinationURL: @Sendable () -> URL?
    private static let localIntentLock = NSLock()

    public convenience init() {
        let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupIdentifier)
        let defaults = AppGroupAvailability.verifiedDefaults(containerURL: { _ in group })
        self.init(defaults: defaults, role: .detected, announceStatusChange: KeyboardHandoffSignal.postStatusChanged) {
            group?.appendingPathComponent("keyboard-insertion.lock")
        }
    }

    /// Injectable for deterministic tests. Passing `nil` models a missing or
    /// inaccessible App Group. Tests pass explicit roles to model the two
    /// processes as two independent store instances.
    public convenience init(
        defaults: UserDefaults?,
        role: Role = .detected,
        announceStatusChange: @escaping @Sendable () -> Void = KeyboardHandoffSignal.postStatusChanged
    ) {
        self.init(defaults: defaults, role: role, announceStatusChange: announceStatusChange) {
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupIdentifier)?
                .appendingPathComponent("keyboard-insertion.lock")
        }
    }

    init(
        defaults: UserDefaults?, role: Role, announceStatusChange: @escaping @Sendable () -> Void,
        coordinationURL: @escaping @Sendable () -> URL?
    ) {
        self.coordinationURL = coordinationURL
        self.defaults = defaults
        self.role = role
        self.announceStatusChange = announceStatusChange
    }

    /// The pre-`announceStatusChange` initialiser, kept for source and API
    /// compatibility (issue #680): the wake-up uses the real Darwin
    /// notification, exactly as the designated initialiser's default does.
    /// Swift resolves `init(defaults:role:)` calls to this overload (no
    /// defaulted parameter is needed), so both symbols stay usable — the same
    /// arrangement `init(defaults:)` already uses below (issue #790).
    public convenience init(defaults: UserDefaults?, role: Role = .detected) {
        self.init(
            defaults: defaults,
            role: role,
            announceStatusChange: KeyboardHandoffSignal.postStatusChanged
        )
    }

    /// Only the containing app owns `status` and `interim`, so only the app
    /// ever has something for the extension to wake up and read.
    func announceIfContainingApp() {
        guard case .containingApp = role else { return }
        announceStatusChange()
    }

    /// The pre-v4 initializer, kept for source and API compatibility (#790):
    /// the role is detected from the running process, exactly as `shared` does.
    /// Swift resolves `init(defaults:)` calls to this overload (no defaulted
    /// parameter is needed), so both symbols stay usable.
    public convenience init(defaults: UserDefaults?) {
        self.init(defaults: defaults, role: .detected)
    }

    public var isAvailable: Bool {
        defaults != nil
    }

    // MARK: - Extension-side intent

    @discardableResult
    public func createRequest(
        id: UUID = UUID(),
        targetDocumentIdentifier: UUID? = nil,
        profile: KeyboardDictationProfileOption? = nil,
        now: Date = Date(),
        lifetime: TimeInterval = requestLifetime
    ) throws -> KeyboardHandoffRecord {
        try withIntentTransaction {
            guard let defaults else { throw KeyboardHandoffStoreError.unavailable }
            let intent = IntentRecord(
                requestID: id,
                createdAt: now,
                expiresAt: now.addingTimeInterval(lifetime),
                targetDocumentIdentifier: targetDocumentIdentifier,
                profile: profile
            )
            // A new request owns the whole store: stale status/interim from a
            // previous request (and any pre-v4 record) are removed.
            defaults.set(try JSONEncoder().encode(intent), forKey: Self.intentKey)
            defaults.removeObject(forKey: Self.statusKey)
            defaults.removeObject(forKey: Self.interimKey)
            defaults.removeObject(forKey: Self.legacyRecordKey)
            defaults.synchronize()
            guard let record = mergedRecordUnlocked(now: now) else {
                throw KeyboardHandoffStoreError.unavailable
            }
            return record
        }
    }

    /// Requests finalisation via the extension-owned monotonic command
    /// channel, so no later app write can overwrite it. Repeating the request
    /// while it is pending is a no-op (the monotonic channel ignores it), so a
    /// retry across processes is always safe; a cancelled request refuses it.
    @discardableResult
    public func requestFinish(requestID: UUID, now: Date = Date()) throws -> KeyboardHandoffRecord {
        try issueCommand(
            .finish,
            requestID: requestID,
            allowedFrom: [.recording, .finishRequested],
            now: now
        )
    }

    /// Cancels the request. Repeating a cancel that already took effect is a
    /// no-op in both processes: the extension's monotonic channel ignores the
    /// duplicate, and the app returns the cancelled record without rewriting
    /// it (which would otherwise extend its expiry).
    @discardableResult
    public func cancel(requestID: UUID, now: Date = Date()) throws -> KeyboardHandoffRecord {
        let allowed: Set<KeyboardHandoffRecord.Phase> = [
            .requested, .recording, .finishRequested, .transcribing
        ]
        switch role {
        case .keyboardExtension:
            return try issueCommand(
                .cancel,
                requestID: requestID,
                allowedFrom: allowed.union([.cancelled]),
                now: now
            )
        case .containingApp:
            if let current = record(matching: requestID, now: now), current.phase == .cancelled {
                return current
            }
            return try writeStatus(
                requestID: requestID,
                allowedFrom: allowed,
                phase: .cancelled,
                now: now,
                lifetime: Self.resultLifetime
            )
        }
    }

    // App-side phase transitions (markRecording, markTranscribing, complete,
    // fail) live in KeyboardHandoffTransitions.swift.

    /// Publishes only the current request's live text, in a key of its own:
    /// an interim update can no longer touch — let alone regress — the
    /// control phase (issue #712). The app-owned status expiry is refreshed so
    /// a long dictation cannot time out mid-sentence.
    @discardableResult
    public func updateInterim(
        requestID: UUID,
        transcript: String,
        now: Date = Date()
    ) throws -> KeyboardHandoffRecord {
        let updated = try lock.withLock {
            guard let defaults else { throw KeyboardHandoffStoreError.unavailable }
            guard let current = mergedRecordUnlocked(now: now) else {
                throw KeyboardHandoffStoreError.noActiveRequest
            }
            guard current.requestID == requestID else {
                throw KeyboardHandoffStoreError.mismatchedRequest
            }
            guard current.phase == .recording else {
                throw KeyboardHandoffStoreError.invalidTransition
            }
            let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            let interim = InterimRecord(
                requestID: requestID,
                text: trimmed.isEmpty ? nil : trimmed,
                updatedAt: now
            )
            defaults.set(try JSONEncoder().encode(interim), forKey: Self.interimKey)
            if var status = readStatusUnlocked(),
               status.requestID == requestID,
               Self.statusExpiryNeedsRefresh(expiresAt: status.expiresAt, now: now) {
                status.expiresAt = now.addingTimeInterval(Self.requestLifetime)
                status.updatedAt = now
                writeStatusRecordUnlocked(status)
            }
            defaults.synchronize()
            guard let updated = mergedRecordUnlocked(now: now) else {
                throw KeyboardHandoffStoreError.noActiveRequest
            }
            return updated
        }
        announceIfContainingApp()
        return updated
    }

    /// Pure: whether an interim update should also push the status expiry out.
    /// Skipped while more than `statusExpiryRefreshThreshold` remains, so a
    /// burst of interims writes one key instead of two (issue #990).
    public static func statusExpiryNeedsRefresh(expiresAt: Date, now: Date) -> Bool {
        expiresAt.timeIntervalSince(now) <= statusExpiryRefreshThreshold
    }

    // MARK: - Reading

    public func record(matching requestID: UUID, now: Date = Date()) -> KeyboardHandoffRecord? {
        lock.withLock {
            guard let record = mergedRecordUnlocked(now: now), record.requestID == requestID else {
                return nil
            }
            return record
        }
    }

    public func activeRecord(now: Date = Date()) -> KeyboardHandoffRecord? {
        lock.withLock {
            mergedRecordUnlocked(now: now)
        }
    }

    /// Returns only the matching, unexpired result, leaving it in place.
    /// Consumers insert the text first and clear afterwards, so a process
    /// death or a failed insertion between the two cannot lose the transcript.
    public func readyResult(
        requestID: UUID,
        documentIdentifier: UUID? = nil,
        now: Date = Date()
    ) -> String? {
        lock.withLock {
            readyResultUnlocked(requestID: requestID, documentIdentifier: documentIdentifier, now: now)
        }
    }

    /// Returns and then promptly removes only the matching, unexpired result.
    public func consumeResult(requestID: UUID, documentIdentifier: UUID? = nil) -> String? {
        claimResult(requestID: requestID, documentIdentifier: documentIdentifier, now: nil)
    }

    public func consumeResult(requestID: UUID, documentIdentifier: UUID? = nil, now: Date = Date()) -> String? {
        claimResult(requestID: requestID, documentIdentifier: documentIdentifier, now: now)
    }

    func claimResult(requestID: UUID, documentIdentifier: UUID?, now: Date?) -> String? {
        try? withIntentTransaction {
            guard let transcript = readyResultUnlocked(
                requestID: requestID, documentIdentifier: documentIdentifier, now: now ?? Date()
            ), removeRequestUnlocked(matching: requestID) else { return nil }
            return transcript
        }
    }

    private func readyResultUnlocked(requestID: UUID, documentIdentifier: UUID?, now: Date) -> String? {
        guard let record = mergedRecordUnlocked(now: now),
              record.requestID == requestID,
              record.phase == .completed,
              record.targetDocumentIdentifier == nil
                || record.targetDocumentIdentifier == documentIdentifier,
              let transcript = record.transcript,
              !transcript.isEmpty else {
            return nil
        }
        return transcript
    }

    /// Removes only the caller's request, so an old process cannot clear a
    /// newer request after suspension.
    public func clear(requestID: UUID) {
        _ = try? withIntentTransaction { removeRequestUnlocked(matching: requestID) }
    }

    public func recordExtensionObservation(hasFullAccess: Bool, now: Date = Date()) {
        guard let defaults else { return }
        let observation = KeyboardExtensionObservation(lastSeenAt: now, hadFullAccess: hasFullAccess)
        guard let data = try? JSONEncoder().encode(observation) else { return }
        defaults.set(data, forKey: Self.observationKey)
        defaults.synchronize()
    }

    public func extensionObservation() -> KeyboardExtensionObservation? {
        guard let data = defaults?.data(forKey: Self.observationKey) else { return nil }
        return try? JSONDecoder().decode(KeyboardExtensionObservation.self, from: data)
    }
}

extension KeyboardHandoffStore {
    /// A keyboard extension can run in two hosts at once. Serialize every writer of
    /// the intent key, including clearing a claimed result, on the same App Group URL.
    func withIntentTransaction<T>(_ operation: () throws -> T) throws -> T {
        guard let url = coordinationURL() else {
            // Injected defaults and hosts without an App Group have no shared file.
            return try Self.localIntentLock.withLock { try lock.withLock(operation) }
        }
        var outcome: Result<T, Error>?
        var error: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: [], error: &error) { _ in
            outcome = Result {
                try lock.withLock {
                    defaults?.synchronize()
                    return try operation()
                }
            }
        }
        if let outcome { return try outcome.get() }
        if let error { throw error }
        throw KeyboardHandoffStoreError.unavailable
    }

    @discardableResult
    private func removeRequestUnlocked(matching id: UUID) -> Bool {
        guard readIntentUnlocked()?.requestID == id else { return false }
        removeAllUnlocked()
        return true
    }
}
