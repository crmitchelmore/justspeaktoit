#if os(iOS)
import SpeakCore
import SpeakSync
import SwiftUI

// MARK: - CloudKit Sync Settings

struct CloudKitSyncSettingsSection: View {
    @ObservedObject private var syncEngine = HistorySyncEngine.shared
    /// Observed separately: the engine republishes only its own properties, so
    /// an availability result that lands after the toggle flips would
    /// otherwise not refresh this section.
    @ObservedObject private var syncState = HistorySyncEngine.shared.state
    @ObservedObject private var historyManager = iOSHistoryManager.shared
    @State private var isSyncing = false
    @State private var preview: HistorySyncPreview?
    @State private var showingPreview = false

    var body: some View {
        let availability = SyncAvailability.current(iCloudCloudKitAvailable: syncState.isCloudAvailable)

        // The per-device switch: off keeps History on this iPhone only.
        Toggle(isOn: Binding(
            get: { syncEngine.isSyncEnabled },
            set: { enabled in
                if enabled {
                    preview = historyManager.resumePreview
                    showingPreview = true
                } else {
                    syncEngine.setSyncEnabled(false)
                }
            }
        )) {
            Label("iCloud History Sync", systemImage: "icloud")
        }
        .accessibilityIdentifier("iCloudHistorySyncToggle")
        .task { await historyManager.loadIfNeededAndWait() }
        .alert("Resume iCloud sync?", isPresented: $showingPreview) {
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("cancelHistorySyncResume")
            if preview != nil {
                Button("Resume Sync") { syncEngine.setSyncEnabled(true) }
                    .accessibilityIdentifier("confirmHistorySyncResume")
            }
        } message: {
            if let preview {
                Text("\(preview.summary) Counts can change before sync.")
            } else {
                Text("History isn’t ready. Try again when it has loaded.")
            }
        }

        Text(SyncConfiguration.historyDestination)
            .font(.caption)
            .foregroundStyle(.secondary)

        if !syncEngine.isSyncEnabled {
            Text(PrivacyStorageDisclosure.historySyncOff)
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if availability.iCloudCloudKitAvailable {
            // Sync counts
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Synced Entries")
                        .font(.subheadline)
                    Text("\(historyManager.syncedCount) of \(historyManager.items.count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if historyManager.unsyncedCount > 0 {
                    Text("\(historyManager.unsyncedCount) pending")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            Color.orange.opacity(0.12),
                            in: Capsule()
                        )
                } else if !historyManager.items.isEmpty {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
            }

            // Last sync time
            if let lastSync = syncEngine.state.lastSyncTime {
                LabeledContent("Last Sync") {
                    Text(lastSync, style: .relative)
                        .foregroundStyle(.secondary)
                }
            }

            // Error display
            if let error = syncEngine.state.error {
                Label {
                    Text(error.localizedDescription)
                        .font(.caption)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .foregroundStyle(.orange)
            }

            // Manual sync button
            Button {
                isSyncing = true
                Task {
                    await historyManager.triggerSync()
                    isSyncing = false
                }
            } label: {
                HStack {
                    Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
                    Spacer()
                    if isSyncing || syncEngine.state.isSyncing {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }
            .disabled(isSyncing || syncEngine.state.isSyncing)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text("Sign in to iCloud in Settings to sync History across your devices. "
                    + "Until iCloud History Sync is available, History stays on \(DeviceCopy.thisDevice).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

struct CloudKitKeySyncSettingsSection: View {
    @ObservedObject private var keySync = CloudKitKeySync.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            EncryptedKeySyncControls(
                status: EncryptedKeySyncDisplayStatus(
                    isEnabled: keySync.status.isEnabled,
                    isSyncing: keySync.status.isSyncing,
                    message: keySync.status.message
                ),
                statusTitle: "Encrypted API-Key Sync",
                statusSystemImage: "lock.icloud",
                spacing: 8,
                enable: { passphrase in
                    try await keySync.enable(passphrase: passphrase)
                    try await Self.reloadSyncedKeys()
                },
                syncNow: {
                    try await keySync.syncNow()
                    try await Self.reloadSyncedKeys()
                },
                disable: { await keySync.disable() }
            )

            Text("Keys are encrypted on this device before they are written to your private CloudKit database.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .task {
            _ = await AppSettings.shared.syncCloudKitKeys()
        }
    }

    /// Reloads the synced keys into settings, failing visibly when the
    /// credential store could not be read so the error line reports it.
    @MainActor
    private static func reloadSyncedKeys() async throws {
        guard await AppSettings.shared.reloadSyncedAPIKeys() else {
            throw KeySyncReloadError(
                message: "Keys synced, but \(DeviceCopy.thisDevice) could not read them from the Keychain. "
                    + "Try again after unlocking."
            )
        }
    }
}

private struct KeySyncReloadError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

#endif
