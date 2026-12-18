import Foundation

/// Evidence from this recording's automatic output, never inferred from a
/// transcript, a configured destination, or a previous recording.
package enum LocalDeliveryEvidence: String, Codable, Sendable {
    case confirmed, observed, copied, uncertain, failed

    package var caption: String {
        switch self {
        case .confirmed: return "Insertion confirmed."
        case .observed: return "Insertion observed in the destination."
        case .copied: return "Copied to the clipboard. Insertion not confirmed."
        case .uncertain: return "Insertion uncertain. Check the field, then use Copy if needed."
        case .failed: return "Delivery failed. Use Copy to recover the transcript."
        }
    }
}
