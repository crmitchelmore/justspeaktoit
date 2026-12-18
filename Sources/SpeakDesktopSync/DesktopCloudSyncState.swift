import Foundation
import SpeakSync

/// What this device remembers about CloudKit sync between launches.
///
/// Nothing here is a credential: the web auth token and the API-key sync key
/// live in the platform credential store. Cursors belong to the bound user;
/// History acknowledgements and deletion marks stay with their record's owner.
public struct DesktopCloudSyncState: Codable, Equatable, Sendable {
    /// One local History record's sync bookkeeping.
    public struct HistoryEntry: Codable, Equatable, Sendable {
        /// Fingerprint of the content CloudKit last confirmed, if any.
        public var acknowledged: String?
        /// Fingerprint of the content this device last saw locally.
        public var observed: String
        /// When the observed content last changed, in whole milliseconds, the
        /// CloudKit Date/Time precision, so a round trip is not an edit.
        public var updatedAt: Date
        /// Deleted on another device while this device keeps its own recording.
        /// Such a record is never uploaded again.
        public var deletedElsewhere: Bool

        public init(acknowledged: String?, observed: String, updatedAt: Date, deletedElsewhere: Bool = false) {
            self.acknowledged = acknowledged
            self.observed = observed
            self.updatedAt = updatedAt
            self.deletedElsewhere = deletedElsewhere
        }
    }

    /// One imported API key's bookkeeping. Values are never stored here.
    public struct ImportedKey: Codable, Equatable, Sendable {
        /// The newest remote revision already considered.
        public var lastRemoteUpdate: Date
        /// True while the saved credential is the imported value. Saving a key
        /// by hand clears it, so a later remote deletion leaves that key alone.
        public var isImportedValue: Bool

        public init(lastRemoteUpdate: Date, isImportedValue: Bool) {
            self.lastRemoteUpdate = lastRemoteUpdate
            self.isImportedValue = isImportedValue
        }
    }

    public var enabledFeatures: Set<CloudKitWebSyncFeature> = []
    public var boundAccount: String?
    /// The History change-feed cursor (an opaque web `syncToken`).
    public var historyCursor: Data?
    public var comparisonCursor: Data?
    /// Optional for decoding state saved before comparison sync existed.
    public var comparisonAcknowledgements: [UUID: Date]?
    /// Provenance survives account changes; old-account tombstones never upload to a new account.
    public var comparisonOwners: [UUID: String]?
    public var history: [UUID: HistoryEntry] = [:]
    /// Absent in legacy state. An empty owner means local-only: CloudKit never returns an empty identity.
    var historyOwners: [UUID: String]?
    /// Unseen, backdated rows cannot be adopted by the account we switched to.
    var historyCreatedAfter: Date?
    /// The callback precedes account validation, sometimes by a restart.
    var pendingHistorySignIn: Date?
    public var importedKeys: [String: ImportedKey] = [:]
    public var lastSuccessfulSync: Date?

    public init() {}

    public var consent: CloudKitWebSyncConsent { CloudKitWebSyncConsent(enabledFeatures: enabledFeatures) }

    /// Resets per-account progress, retaining History and comparison provenance.
    public mutating func forgetAccountData() {
        preserveHistoryOwners()
        historyCursor = nil
        comparisonCursor = nil
        comparisonAcknowledgements = nil
        importedKeys = [:]
        lastSuccessfulSync = nil
    }

    /// Older files kept only the bound account's observations. If the binding
    /// was lost, an observation is still evidence against claiming that UUID.
    mutating func preserveHistoryOwners() {
        if historyOwners == nil { historyOwners = [:] }
        for id in history.keys where historyOwners?[id] == nil {
            historyOwners?[id] = boundAccount ?? ""
        }
    }

    mutating func claimHistory(_ id: UUID, createdAt: Date?) -> Bool {
        if historyOwners == nil { preserveHistoryOwners() }
        if let owner = historyOwners?[id] { return owner == boundAccount }
        guard let boundAccount else { return true }
        if let createdAt, let historyCreatedAfter, createdAt <= historyCreatedAfter {
            historyOwners?[id] = ""
            return false
        }
        historyOwners?[id] = boundAccount
        return true
    }

    func deletionAccount(for id: UUID) -> String? {
        guard enabledFeatures.contains(.history), pendingHistorySignIn == nil,
              history[id]?.deletedElsewhere != true else { return nil }
        if let owner = historyOwners?[id] { return owner == boundAccount ? owner : nil }
        return historyCreatedAfter == nil || history[id] != nil ? boundAccount : nil
    }
}

/// File-backed sync state, written atomically after every change that a
/// crash must not lose (acknowledgements and the cursor).
public actor DesktopCloudSyncStateStore: SyncChangeTokenStore, CloudKitWebSyncAccountStore {
    public let url: URL
    private var state: DesktopCloudSyncState
    /// Orders the user's changes to key import while the app runs: turning it
    /// on or off takes the next revision, and a step taken for an earlier one
    /// is refused. Not saved, because after a restart none is in progress.
    private var keyImportRevision: UInt64 = 0
    var comparisonConsentRevision: UInt64 = 0

    public init(url: URL) throws {
        self.url = url
        if FileManager.default.fileExists(atPath: url.path) {
            state = try JSONDecoder().decode(DesktopCloudSyncState.self, from: Data(contentsOf: url))
        } else {
            state = DesktopCloudSyncState()
        }
    }

    public var current: DesktopCloudSyncState { state }

    func setComparisonConsent(_ enabled: Bool) throws {
        // Revocation stops current work even if saving fails; granting consent requires a durable write.
        comparisonConsentRevision &+= 1
        if enabled {
            try update { $0.enabledFeatures.insert(.comparisonRounds) }
        } else {
            state.enabledFeatures.remove(.comparisonRounds)
            do { try write(state) } catch {
                throw DesktopComparisonConsentSaveFailure(detail: error.localizedDescription)
            }
        }
    }

    func requireComparisonConsent(revision: UInt64) throws {
        try Task.checkCancellation()
        guard state.enabledFeatures.contains(.comparisonRounds) else {
            throw CloudKitWebServicesError.consentRequired(.comparisonRounds)
        }
        guard comparisonConsentRevision == revision else { throw DesktopComparisonConsentSuperseded() }
    }

    func updateComparison<Value>(
        revision: UInt64, _ change: (inout DesktopCloudSyncState) throws -> Value
    ) throws -> Value {
        try requireComparisonConsent(revision: revision)
        return try update(change)
    }

    /// Applies a change and saves it before returning.
    public func update<T>(_ change: (inout DesktopCloudSyncState) throws -> T) throws -> T {
        var updated = state
        let result = try change(&updated)
        if updated != state {
            try write(updated)
            state = updated
        }
        return result
    }

    /// Starts a change to key import: from now on, steps taken for any earlier
    /// change are refused.
    func claimKeyImportRevision() -> UInt64 {
        keyImportRevision &+= 1
        return keyImportRevision
    }

    /// Applies a step of the key-import change holding `revision`, or throws
    /// `keyImportSuperseded` once a later change to key import has begun.
    func update<T>(
        forKeyImportRevision revision: UInt64,
        _ change: (inout DesktopCloudSyncState) throws -> T
    ) throws -> T {
        guard revision == keyImportRevision else { throw DesktopCloudSyncError.keyImportSuperseded }
        return try update(change)
    }

    /// Starts a change to key import and applies it in the same step, so no
    /// earlier change's step can land after it.
    func updateClaimingKeyImport<T>(_ change: (inout DesktopCloudSyncState) throws -> T) throws -> T {
        keyImportRevision &+= 1
        return try update(change)
    }

    private func write(_ state: DesktopCloudSyncState) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(state).write(to: url, options: .atomic)
    }

    // MARK: SyncChangeTokenStore

    public func loadChangeToken() async throws -> Data? { state.historyCursor }

    public func saveChangeToken(_ token: Data) async throws {
        try update { $0.historyCursor = token }
    }

    public func clearChangeToken() async throws {
        try update { $0.historyCursor = nil }
    }

    // MARK: CloudKitWebSyncAccountStore

    public func boundAccountRecordName() async throws -> String? { state.boundAccount }

    /// Only a genuine first binding may adopt pre-existing, unobserved History.
    public func bindAccount(recordName: String) async throws {
        try update { state in
            if state.boundAccount != recordName {
                if state.boundAccount != nil || !state.history.isEmpty || state.historyOwners?.isEmpty == false
                    || state.historyCreatedAfter != nil || state.lastSuccessfulSync != nil || state.historyCursor != nil
                    || state.comparisonCursor != nil || !state.importedKeys.isEmpty || state.comparisonOwners != nil {
                    state.historyCreatedAfter = state.pendingHistorySignIn ?? Date()
                }
                state.forgetAccountData()
            }
            state.pendingHistorySignIn = nil
            state.boundAccount = recordName
        }
    }
}
