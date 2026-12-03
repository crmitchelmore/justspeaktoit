#if os(iOS)
import SwiftUI

/// A quiet reference pane for the current transcript. Full History holds search,
/// filters and audio actions and is still available from the recorder toolbar.
struct RecentRecordingsView: View {
    @ObservedObject private var history = iOSHistoryManager.shared
    let openTranscript: (UUID) -> Void

    var body: some View {
        List {
            if !history.isStorageReady {
                if history.isLoading {
                    ProgressView("Loading history…")
                } else {
                    Text("History unavailable")
                        .foregroundStyle(.secondary)
                }
            } else if history.items.isEmpty {
                Text("Finished recordings appear here.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(history.items.prefix(8)) { item in
                    Button {
                        openTranscript(item.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.bestText.isEmpty ? "Recording" : item.bestText)
                                .lineLimit(2)
                            Text(item.createdAt, format: .dateTime.month().day().hour().minute())
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 4)
                    }
                    .accessibilityIdentifier("recentRecording-\(item.id)")
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("Recent Recordings")
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("recentRecordingsList")
        .task { await history.loadIfNeededAndWait() }
    }
}
#endif
