/// One mandatory decision per destination. Keys describe the possible outputs
/// of a source field, not permission to copy the whole value (see Docs/history-privacy.md).
package struct HistoryDisclosure: Sendable {
    package enum Transfer: Equatable, Sendable {
        case never, both, historyOnly, emptyArray, clearForAudio, redacted
    }

    package let sync: [String]
    package let transfer: Transfer
    package let diagnostics: [String]
    package let automation: [String]

    package init(_ sync: [String], _ transfer: Transfer, _ diagnostics: [String], _ automation: [String]) {
        self.sync = sync
        self.transfer = transfer
        self.diagnostics = diagnostics
        self.automation = automation
    }
}
