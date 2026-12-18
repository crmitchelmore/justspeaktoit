#if os(iOS) || os(macOS)
import Foundation
import SwiftUI

package struct HistoryRecordingIdentity: Equatable, Sendable {
    let device: UInt64
    let inode: UInt64
    let size: UInt64
    let modified: Date

    package init?(_ url: URL) {
        guard url.isFileURL, let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.referenceCount] as? NSNumber)?.intValue == 1,
              let device = attributes[.systemNumber] as? NSNumber,
              let inode = attributes[.systemFileNumber] as? NSNumber,
              let size = attributes[.size] as? NSNumber,
              let modified = attributes[.modificationDate] as? Date else { return nil }
        self.device = device.uint64Value
        self.inode = inode.uint64Value
        self.size = size.uint64Value
        self.modified = modified
    }
}

package struct HistoryRecordingRemoval: View {
    let id: UUID
    let references: @MainActor () -> Int
    let remove: @MainActor (Int) async -> Bool
    @State private var otherReferences = 0
    @State private var confirming = false
    @State private var removing = false
    @State private var failed = false

    package init(
        id: UUID, references: @escaping @MainActor () -> Int, remove: @escaping @MainActor (Int) async -> Bool
    ) {
        self.id = id
        self.references = references
        self.remove = remove
    }

    package var body: some View {
        Button("Delete recording, keep transcript", role: .destructive) {
            otherReferences = references()
            confirming = true
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("historyDeleteRecording-\(id)")
        .disabled(removing)
        .confirmationDialog("Keep the transcript?", isPresented: $confirming, titleVisibility: .visible) {
            Button(otherReferences == 0 ? "Delete recording" : "Remove link", role: .destructive) {
                removing = true
                Task {
                    failed = !(await remove(otherReferences))
                    removing = false
                }
            }
            .accessibilityIdentifier("historyDeleteRecordingConfirm")
            Button("Cancel", role: .cancel) {}
                .accessibilityIdentifier("historyDeleteRecordingCancel")
        } message: {
            if otherReferences == 0 {
                Text("Permanently delete this recording? You won’t be able to play it or retry transcription.")
            } else {
                Text("Other entries using this recording: \(otherReferences). Only this link will be removed.")
            }
        }
        .alert("Could not remove recording", isPresented: $failed) {
            Button("OK", role: .cancel) {}
                .accessibilityIdentifier("historyDeleteRecordingDismiss")
        } message: {
            Text("The file may be in use, outside managed storage, or its references changed. Your text was kept.")
        }
    }
}
#endif
