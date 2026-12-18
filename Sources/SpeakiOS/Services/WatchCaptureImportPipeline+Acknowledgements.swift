#if os(iOS)
import Foundation
import os
import SpeakCore

extension WatchCaptureImportPipeline {
    /// A late receipt never needs a second audio transfer. Don't infer failure
    /// from silence: only report a missing file after the Watch asks explicitly.
    public func checkReceipt(for id: UUID) {
        if let receipt = journal.completedAcknowledgement(captureID: id)
            ?? journal.pendingAcks().first(where: { $0.captureID == id }) {
            sendAck?(receipt.ack)
        } else if !journal.pendingJobs().contains(where: { $0.captureID == id }) {
            sendAck?(WatchCaptureAck(
                id: id, outcome: .failed,
                message: "No import receipt remains. Check History before resending."
            ))
        }
    }

    /// Sends one acknowledgement to the Watch. Set by the receiver, which
    /// owns the WCSession; delivery confirmation comes back through
    /// `handleAckTransferFinished`.
    nonisolated public var sendAck: (@Sendable (WatchCaptureAck) -> Void)? {
        get { sendAckHandler.withLock { $0 } }
        set { sendAckHandler.withLock { $0 = newValue } }
    }

    /// Re-sends every acknowledgement whose delivery is unconfirmed.
    public func replayPendingAcks() {
        guard let sendAck else { return }
        for record in journal.pendingAcks() {
            sendAck(record.ack)
        }
    }

    /// Transport confirmation from the receiver's `didFinish` delegate: a
    /// confirmed delivery clears the retained acknowledgement; a failed one
    /// keeps it for the next replay, without retranscribing anything.
    nonisolated public func handleAckTransferFinished(captureID: UUID, delivered: Bool) {
        guard delivered else { return }
        journal.confirmAckDelivered(captureID: captureID)
    }

    nonisolated public func handleAckTransferFinished(ack: WatchCaptureAck, delivered: Bool) {
        guard delivered else { return }
        journal.confirmAckDelivered(ack)
    }
}
#endif
