import SwiftUI

/// The least-privilege creation guide for one stored credential, collapsed by
/// default under its API key field. It shows only the uses passed in.
public struct APIKeyGuideDisclosure: View {
    private let identifier: String
    private let uses: APIKeyUses

    public init(identifier: String, uses: APIKeyUses) {
        self.identifier = identifier
        self.uses = uses
    }

    public var body: some View {
        if let guide = APIKeyGuidance.guide(for: identifier) {
            let linkID = "api-key-guide-\(identifier)-\(uses.rawValue)"
            DisclosureGroup("Create a key with minimum access") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(guide.lines(for: uses).enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Link("Open \(guide.providerName) key page", destination: guide.creationURL)
                        .accessibilityIdentifier("\(linkID)-create")
                    ForEach(guide.references, id: \.url) { reference in
                        Link(reference.label, destination: reference.url)
                            .accessibilityIdentifier("\(linkID)-\(reference.url.absoluteString)")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            }
            .font(.caption)
            .accessibilityIdentifier("api-key-guide-\(identifier)")
        }
    }
}
