#if os(iOS) || os(macOS)
import AVFoundation
import SwiftUI

extension HistoryRecordingState {
    package static func probe(_ url: URL) -> Self {
        guard url.isFileURL,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let file = try? AVAudioFile(forReading: url), file.length > 0 else { return .unavailable }
        return .available
    }
}

package struct HistoryCleanupReview: View {
    private let original: String
    private let polished: String
    private let itemID: UUID
    @State private var showing = false
    @State private var diff: HistoryCleanupDiff?
    @State private var index = 0

    package init(original: String, polished: String, itemID: UUID) {
        self.original = original
        self.polished = polished
        self.itemID = itemID
    }

    package var body: some View {
        VStack(alignment: .leading) {
            Button(showing ? "Hide cleanup changes" : "Show cleanup changes") { showing.toggle() }
                .accessibilityIdentifier("historyCleanupChanges-\(itemID)")
            if showing {
                if let diff {
                    Text(verbatim: diff.caption(at: index))
                        .font(.callout)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("historyCleanupChange-\(itemID)")
                    if diff.changes.count > 1 {
                        Button("Next change") { index = (index + 1) % diff.changes.count }
                            .accessibilityIdentifier("historyNextChange-\(itemID)")
                            .accessibilityValue(diff.caption(at: index))
                    }
                } else {
                    ProgressView("Comparing transcripts…")
                }
            }
        }
        .buttonStyle(.borderless)
        .task(id: [original, polished, showing ? "open" : "closed"]) {
            diff = nil
            index = 0
            guard showing else { return }
            let result = await Task.detached(priority: .utility) { [original, polished] in
                HistoryCleanupDiff(original: original, polished: polished)
            }.value
            if !Task.isCancelled { diff = result }
        }
    }
}
#endif
