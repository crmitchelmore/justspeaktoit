import Foundation
import SpeakCore

public enum SyncDestination {
    public static func description(container: String, environment: String?) -> String {
        let group = ReleaseTrain.allCases.first { $0.cloudContainer == container }?.rawValue.capitalized ?? container
        let database = environment.map { " (\($0.lowercased()))" } ?? ""
        return "\(group) iCloud data\(database). Only devices using the same account and data group share History."
    }
}

/// A local snapshot, not an upload offer. In particular it cannot consume a
/// sync acknowledgement or change the cursor before the user confirms.
public struct HistorySyncPreview: Equatable, Sendable {
    public let uploads: Int
    public let deletions: Int
    public let oldest: Date?
    public let newest: Date?

    public init(dates: [Date], deletions: Int) {
        uploads = dates.count
        self.deletions = deletions
        oldest = dates.min()
        newest = dates.max()
    }

    public var summary: String {
        var span = ""
        if let oldest, let newest {
            let formatter = DateFormatter()
            formatter.dateStyle = .medium
            let start = formatter.string(from: oldest)
            let end = formatter.string(from: newest)
            span = start == end ? " (\(start))" : " (\(start) – \(end))"
        }
        return "Pending History uploads: \(uploads)\(span). Pending deletions: \(deletions)."
    }
}
