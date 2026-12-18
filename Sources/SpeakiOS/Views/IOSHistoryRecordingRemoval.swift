#if os(iOS)
import Foundation
import SpeakCore

/// Executed on the History worker. Resolve the stable ID only in this device's
/// recording directory and hold its identity across the durable metadata write.
struct IOSHistoryRecordingRemoval: Sendable {
    let id: UUID
    let recording: UUID
    let references: Int
    let directory: URL

    enum Action {
        case unlink
        case delete(URL, HistoryRecordingIdentity)
    }

    func prepare() -> Action? {
        if references > 0 { return .unlink }
        guard let files = OfflineTranscriptUpgrader.Dependencies.listRecordingURLs(in: directory),
              let url = files[recording], url.lastPathComponent.hasPrefix("Recording-"),
              ["m4a", "caf", "wav", "aac"].contains(url.pathExtension.lowercased()),
              let identity = HistoryRecordingIdentity(url), !hasPendingClaim else { return nil }
        return .delete(url, identity)
    }

    private var hasPendingClaim: Bool {
        CaptureSafetyClaimStore.shared.claims().contains { $0.run == recording && !$0.deliveredTranscript }
    }

    func finish(_ action: Action) -> Bool {
        guard case .delete(let url, let identity) = action else { return true }
        guard HistoryRecordingIdentity(url) == identity, !hasPendingClaim else { return false }
        do {
            try FileManager.default.removeItem(at: url)
            CaptureSafetyClaimStore.shared.forget(recording: recording)
            return true
        } catch {
            return false
        }
    }
}
#endif
