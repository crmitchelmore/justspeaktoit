#if os(iOS)
import SpeakCore
import SwiftUI

/// Only the Watch knows about files that haven't yet reached this device.
struct WatchImportBacklogLink: View {
    @ObservedObject private var pipeline = WatchCaptureImportPipeline.shared
    @State private var summary: WatchCaptureBacklog?

    var body: some View {
        if !pipeline.waitingImports.isEmpty {
            NavigationLink {
                WatchImportRecovery(pipeline: pipeline)
            } label: {
                VStack(alignment: .leading) {
                    Text("Watch imports waiting: \(pipeline.waitingImports.count)")
                    if let summary {
                        Text("Oldest: \(summary.oldest.createdAt, style: .relative) ago")
                        if let bytes = summary.bytes {
                            Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                        } else {
                            Text("Size unavailable")
                        }
                        if summary.lowSpace {
                            Text("Storage is low. Free some space before recording more.")
                                .foregroundStyle(.orange)
                        }
                    }
                }
            }
            .accessibilityHint("Shows waiting Watch imports, oldest first")
            .accessibilityIdentifier("oldestWaitingWatchImport")
            .task(id: pipeline.waitingImports) { await refresh() }
        }
    }

    private func refresh() async {
        let jobs = pipeline.waitingImports
        let directory = pipeline.inboxDirectory
        let updated = await Task.detached(priority: .utility) {
            let free = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity
            let captures = jobs.map {
                WatchCapture(id: $0.captureID, createdAt: $0.createdAt, duration: $0.duration, status: .delivered)
            }
            let files = Dictionary(uniqueKeysWithValues: jobs.map {
                ($0.captureID, directory.appendingPathComponent($0.captureID.uuidString)
                    .appendingPathExtension($0.fileExtension))
            })
            return WatchCaptureBacklog(captures: captures, availableBytes: free) { id in
                try? files[id]?.resourceValues(forKeys: [.fileSizeKey]).fileSize
            }
        }.value
        if !Task.isCancelled { summary = updated }
    }
}

private struct WatchImportRecovery: View {
    @ObservedObject var pipeline: WatchCaptureImportPipeline

    var body: some View {
        List {
            if pipeline.waitingImports.isEmpty {
                Text("No Watch imports waiting. Check History or your Watch for the result.")
            } else {
                Text("Check the batch model, provider permission, API key and free space before retrying. "
                    + "Retry uses the selected model for all eligible imports and may use provider credit.")
                Button("Retry waiting imports") {
                    Task { await pipeline.processPendingImports() }
                }
                .disabled(pipeline.isProcessing)
                .accessibilityIdentifier("retryWaitingWatchImports")
                ForEach(pipeline.waitingImports, id: \.captureID) { job in
                    VStack(alignment: .leading) {
                        Text(job.createdAt.formatted(date: .abbreviated, time: .shortened))
                        Text(job.lastErrorMessage ?? "Waiting for transcription")
                        if let retry = job.nextRetryAt, retry > Date() {
                            Text("Retry after \(retry.formatted(date: .abbreviated, time: .shortened))")
                        }
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("watchImport-\(job.captureID)")
                }
            }
        }
        .navigationTitle("Watch imports")
    }
}
#endif
