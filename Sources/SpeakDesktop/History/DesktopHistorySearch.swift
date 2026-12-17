import Foundation
import SpeakCore

/// Shared History search policy for desktop hosts. A query matches a record
/// when its folded text appears in the original transcript, the processed
/// transcript, app profile name or the canonical friendly model name. The policy only decides
/// which records are visible and in what order; it never alters a record, its
/// identifier or its transcript contents.
public enum DesktopHistorySearch {
    /// Folds case with full Unicode case folding ("Straße" matches "STRASSE",
    /// every Greek sigma matches), removes Latin, Greek and Cyrillic diacritics
    /// ("Café" matches "cafe" and "CAFE\u{301}") and collapses whitespace runs.
    /// Marks that spell words in other scripts, such as Devanagari vowel
    /// signs, are kept so "किताब" stays distinct from "कतब". The POSIX locale
    /// keeps the result deterministic on every host.
    public static func fold(_ text: String) -> String {
        let cased = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: foldingLocale)
        var folded = String.UnicodeScalarView()
        var pendingSpace = false
        for scalar in cased.unicodeScalars {
            if scalar.properties.isWhitespace {
                pendingSpace = !folded.isEmpty
                continue
            }
            if pendingSpace {
                folded.append(" ")
                pendingSpace = false
            }
            folded.append(scalar)
        }
        return String(folded)
    }

    private static let foldingLocale = Locale(identifier: "en_US_POSIX")

    /// The friendly name shown for a record's model. Search matches this name
    /// rather than the raw identifier, so hosts must display the same string.
    /// Downloaded Whisper models ran through whisper.cpp on this host, so they
    /// use its runtime-neutral names rather than the Apple runtime's.
    public static func modelDisplayName(for identifier: String) -> String {
        DesktopLocalTranscription.displayName(for: identifier)
            ?? DesktopLocalLLMModels.displayName(for: identifier)
            ?? ModelCatalog.friendlyName(for: identifier)
    }

    /// Folded text a host can cache per record and reuse for every keystroke.
    /// Field boundaries are separated so a query cannot span two fields.
    public static func searchText(for record: DesktopRecordingStore.Record) -> String {
        ([record.originalText, record.processedText, record.profileName]
            + modelIdentifiers(for: record).map { modelDisplayName(for: $0) })
            .compactMap { $0 }
            .map(fold)
            .joined(separator: "\u{1F}")
    }

    public static func modelIdentifiers(for record: DesktopRecordingStore.Record) -> [String] {
        Array(Set(([record.modelIdentifier, record.result?.modelIdentifier, record.postProcessingModelIdentifier]
            .compactMap { $0 } + (record.importedModelIdentifiers ?? [])).filter { !$0.isEmpty })).sorted()
    }

    public static func availableModels(
        in records: [DesktopRecordingStore.Record], including identifiers: Set<String> = []
    ) -> [String] {
        let unique = Set(records.flatMap { modelIdentifiers(for: $0) }).union(identifiers)
        let keys = unique.map { (id: $0, name: fold(modelDisplayName(for: $0))) }
        return keys.sorted { lhs, rhs in
            if lhs.name == rhs.name { return lhs.id < rhs.id }
            return lhs.name < rhs.name
        }.map(\.id)
    }

    /// Search retains desktop Unicode/profile matching; the remaining criteria
    /// use the same policy as macOS and iOS.
    public static func matches(
        _ record: DesktopRecordingStore.Record, constraints: HistorySearchQuery
    ) -> Bool {
        if constraints.modelIdentifiers.isEmpty, !constraints.includeErrorsOnly, constraints.dateRange == nil {
            return true
        }
        var criteria = constraints
        criteria.searchText = nil
        return criteria.matches(HistoryPresentationItem(
            id: record.id, createdAt: record.createdAt,
            rawTranscription: record.originalText, processedTranscription: record.processedText,
            modelIdentifiers: modelIdentifiers(for: record), recordingDuration: record.recordingDuration ?? 0,
            errorCount: (record.failure == nil ? 0 : 1) + (record.postProcessingFailure == nil ? 0 : 1),
            originPlatform: record.originPlatform ?? ""
        ))
    }

    /// Whether a query is active after folding; blank queries show everything.
    public static func isActive(_ query: String) -> Bool { !fold(query).isEmpty }

    public static func matches(query: String, searchText: String) -> Bool {
        let folded = fold(query)
        return folded.isEmpty || searchText.contains(folded)
    }

    /// Newest first. Equal timestamps fall back to the identifier so repeated
    /// refreshes and filtered subsets never reorder rows.
    public static func ordered(_ records: [DesktopRecordingStore.Record]) -> [DesktopRecordingStore.Record] {
        records.sorted { lhs, rhs in
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    /// Visible records for a query, in presentation order. `searchText` lets a
    /// host supply cached folded text; the default folds each record.
    public static func filter(
        _ records: [DesktopRecordingStore.Record],
        query: String,
        constraints: HistorySearchQuery = .none,
        searchText: (DesktopRecordingStore.Record) -> String = searchText(for:)
    ) -> [DesktopRecordingStore.Record] {
        let folded = fold(query)
        let visible = records.filter {
            matches($0, constraints: constraints) && (folded.isEmpty || searchText($0).contains(folded))
        }
        return ordered(visible)
    }
}
