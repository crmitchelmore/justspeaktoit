import Foundation

/// A first-input observation, not a promise that the route stayed fixed.
/// Endpoint identifiers are only compared in memory, never displayed or saved.
package struct ObservedMicrophone: Equatable, Sendable {
    package let caption: String
    package let mismatch: Bool

    package init(preferred: String?, observed: String?, name: String?) {
        let label = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let preferred = preferred.flatMap { $0.isEmpty ? nil : $0 }
        let observed = observed.flatMap { $0.isEmpty ? nil : $0 }
        mismatch = preferred != nil && observed != nil && preferred != observed
        let route = label.isEmpty ? "Microphone route unknown" : "Initial input: \(label)"
        caption = mismatch ? "Different microphone — \(route)" : route
    }
}
