import SpeakCore
import SpeakSync
import SwiftUI

/// This Mac's iCloud data sync switch. One switch covers History and Compare
/// Models results, the two stores that sync without a separate opt-in;
/// Encrypted API-Key Sync keeps its own card. Off means no CloudKit traffic
/// for either store, so both stay on this Mac.
struct ICloudSyncSettingsCard: View {
  @EnvironmentObject private var environment: AppEnvironment
  @ObservedObject private var historySync = HistorySyncEngine.shared
  @State private var showingPreview = false
  @State private var preview: HistorySyncPreview?

  var body: some View {
    SettingsCard(title: "iCloud Sync", systemImage: "icloud", tint: Color.brandLagoon) {
      VStack(alignment: .leading, spacing: 12) {
        Toggle(
          "Sync History and comparisons with iCloud",
          isOn: Binding(
            get: { historySync.isSyncEnabled },
            set: { enabled in
              if enabled {
                preview = environment.historySyncAdapter?.resumePreview
                showingPreview = true
              } else {
                setSyncEnabled(false)
              }
            }
          )
        )
        .tint(Color.brandLagoon)
        .settingsControlChrome()
        .accessibilityIdentifier("iCloudDataSyncToggle")
        .alert("Resume iCloud sync?", isPresented: $showingPreview) {
          Button("Cancel", role: .cancel) {}
            .accessibilityIdentifier("cancelHistorySyncResume")
          if preview != nil {
            Button("Resume Sync") { setSyncEnabled(true) }
              .accessibilityIdentifier("confirmHistorySyncResume")
          }
        } message: {
          if let preview {
            Text("\(preview.summary) Comparison results also resume. Counts can change before sync.")
          } else {
            Text("History isn’t ready. Try again when it has loaded.")
          }
        }

        Text(SyncConfiguration.historyDestination)
          .font(.caption)
          .foregroundStyle(.secondary)

        Text(historySync.isSyncEnabled ? Self.onCaption : Self.offCaption)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
    .speakTooltip("Choose whether History and Compare Models results sync through your private iCloud database.")
  }

  private func setSyncEnabled(_ enabled: Bool) {
    historySync.setSyncEnabled(enabled)
    // Comparisons read the same stored switch; a pass now picks them up
    // rather than waiting for the adapter's periodic retry.
    if enabled {
      Task { await ComparisonSyncEngine.shared.sync() }
    }
  }

  private static let onCaption =
    "History, including transcript text, and Compare Models results sync to your private CloudKit "
    + "database while this Mac is signed in to iCloud. Transcripts from your iPhone also arrive this way."

  private static let offCaption =
    "History and Compare Models results stay on this Mac, and transcripts from your iPhone no longer "
    + "arrive through iCloud. Anything already in iCloud stays there. Turning sync back on uploads what "
    + "was saved while it was off."
}
