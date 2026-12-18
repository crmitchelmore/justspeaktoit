import Foundation

/// Whole-session display revisions. A `blank` carries no projection; an
/// `erase` is an explicit replacement. Failure text is the recovery payload.
public struct TranscriptRevision: Decodable {
    public let event: String
    public let text: String
    public let visible: String

    public static func replay() throws -> [Self] {
        guard let url = Bundle.module.url(forResource: "TranscriptRevisions", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try JSONDecoder().decode([Self].self, from: Data(contentsOf: url))
    }
}
