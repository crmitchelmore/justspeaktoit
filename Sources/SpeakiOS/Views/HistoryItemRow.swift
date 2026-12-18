#if os(iOS)
import SwiftUI
import SpeakCore
import SpeakSync

// MARK: - History Item Row

struct HistoryItemRow: View {
    @Environment(\.appVisualDensity) private var density
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let item: iOSHistoryItem
    let isSynced: Bool
    var recording: HistoryRecordingState = .unlinked
    var isReprocessing: Bool = false
    var onCopyRaw: () -> Void = {}
    var onCopyPolished: () -> Void = {}
    var onReprocess: () -> Void = {}
    var onDelete: () -> Void = {}
    var onReport: () -> Void = {}
    /// Nil hides the action, as when no Mac is paired.
    var onSendToMac: (() -> Void)?
    /// Renames a speaker label (`label`, `name`) in this entry's transcripts.
    var onRenameSpeaker: ((String, String) -> Void)?
    var recentSpeakerNames: [String] = []
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: density.isCompact ? density.cardContentSpacing : 8) {
            metadataHeader

            transcriptSection(title: "Original", text: item.transcription)

            if isReprocessing {
                Label("Polishing… please wait", systemImage: "wand.and.stars")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if let polished = item.postProcessedTranscription, !polished.isEmpty {
                transcriptSection(title: "Polished", text: polished)
                HistoryCleanupReview(original: item.transcription, polished: polished, itemID: item.id)
            }

            Text(recoveryCaption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("historyRecordingState-\(item.id)")
            if recording == .available, let recordingID = item.localRecordingID {
                NavigationLink("Play or transcribe recording") { RecordingsView(recordingID: recordingID) }
                    .accessibilityIdentifier("historyOpenRecording-\(item.id)")
                if item.presentationItem.bestTranscription != nil {
                    HistoryRecordingRemoval(
                        id: item.id,
                        references: {
                            iOSHistoryManager.shared.items.filter {
                                $0.id != item.id && $0.localRecordingID == recordingID
                            }.count
                        },
                        remove: { await iOSHistoryManager.shared.removeRecording(item, references: $0) }
                    )
                    .disabled(isReprocessing)
                }
            }

            if let error = item.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .lineLimit(isExpanded ? nil : 2)
                    .accessibilityLabel("Error: \(error)")
                    .accessibilityIdentifier("historyRowError-\(item.id)")
            }

            if let onRenameSpeaker, !isReprocessing, !item.transcriptSpeakers.isEmpty {
                HistorySpeakersMenu(
                    speakers: item.transcriptSpeakers, itemID: item.id, recentNames: recentSpeakerNames,
                    onRename: onRenameSpeaker
                )
            }

            let details = item.sessionDetails
            if !details.rows.isEmpty {
                HistorySessionDetailsView(details: details, itemID: item.id)
            }

            metadataFooter
        }
        .padding(.vertical, density.listRowVerticalPadding)
        .frame(minHeight: density.minimumListRowHeight)
        .contentShape(Rectangle())
        // a11y-ignore: pointer shortcut for the labelled historyRowExpandButton.
        .onTapGesture {
            if max(item.transcription.count, item.postProcessedTranscription?.count ?? 0) > 150 {
                isExpanded.toggle()
            }
        }
        .contextMenu {
            Button {
                onCopyRaw()
            } label: {
                Label("Copy Transcript", systemImage: "doc.on.doc")
            }

            if item.hasPolishedText {
                Button {
                    onCopyPolished()
                } label: {
                    Label("Copy Polished", systemImage: "doc.on.doc.fill")
                }
            }

            if let onSendToMac, !item.bestText.isEmpty {
                Button(action: onSendToMac) {
                    Label("Send to Mac", systemImage: "desktopcomputer")
                }
                .accessibilityIdentifier("historySendToMac")
            }

            Button {
                onReprocess()
            } label: {
                Label("Reprocess", systemImage: "wand.and.stars")
            }
            .disabled(isReprocessing)

            Button(action: onReport) {
                Label("Create Issue with Details…", systemImage: "ladybug")
            }
            .accessibilityIdentifier("historyCreateIssue")

            Divider()

            Button(role: .destructive) {
                onDelete()
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

}

private extension HistoryItemRow {
    var recoveryCaption: String {
        let hasText = item.presentationItem.bestTranscription != nil
        guard item.errorMessage != nil || item.requestFailure != nil || !hasText else {
            return recording.rawValue
        }
        return HistoryRecovery.summary(
            audio: recording, hasText: hasText, final: item.requestFailure == nil ? true : nil,
            delivery: item.phaseTimestamps?.outputDelivered == nil ? nil : "Delivery event recorded"
        )
    }

    @ViewBuilder
    private var metadataHeader: some View {
        if usesInlineDensityLayout {
            HStack(spacing: density.inlineSpacing) {
                Text(item.createdAt, format: .dateTime.month(.abbreviated).day().hour().minute())
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                Spacer(minLength: 4)
                sessionMetrics
            }
        } else {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.createdAt, style: .date)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(item.createdAt, style: .time)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                Spacer()
                sessionMetrics
            }
        }
    }

    private var sessionMetrics: some View {
        HStack(spacing: density.isCompact ? density.inlineSpacing : 8) {
            if isReprocessing {
                ProgressView()
                    .controlSize(.small)
            }

            Image(systemName: isSynced ? "icloud.fill" : "icloud.slash")
                .font(.caption2)
                .foregroundStyle(isSynced ? .green : .secondary.opacity(0.5))
                .accessibilityLabel(isSynced ? "Synced" : "Not synced")

            Label("\(item.wordCount)", systemImage: "text.word.spacing")
                .accessibilityLabel("\(item.wordCount) words")

            Text(HistoryViewDerivedState.duration(item.duration))
        }
        .font(density.isCompact ? .caption2 : .caption)
        .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var metadataFooter: some View {
        if usesInlineDensityLayout {
            HStack(spacing: density.inlineSpacing) {
                Label(modelDisplayName, systemImage: "waveform")
                    .lineLimit(1)

                if item.hasPolishedText {
                    Image(systemName: "wand.and.stars")
                        .foregroundStyle(.purple)
                        .accessibilityLabel("Polished")
                }

                if item.originPlatform != "ios" {
                    Image(systemName: "desktopcomputer")
                        .foregroundStyle(.blue)
                        .accessibilityLabel(platformDisplayName)
                }

                Spacer(minLength: 4)

                if canExpand {
                    Button {
                        isExpanded.toggle()
                    } label: {
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    }
                    .buttonStyle(.plain)
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityLabel(isExpanded ? "Show less" : "Show more")
                    .accessibilityIdentifier("historyRowExpandButton-\(item.id)")
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        } else {
            HStack {
                Text(modelDisplayName)
                    .font(.caption2)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.secondary.opacity(0.15), in: Capsule())

                if item.hasPolishedText {
                    Label("Polished", systemImage: "wand.and.stars")
                        .font(.caption2)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.purple.opacity(0.15), in: Capsule())
                }

                if item.originPlatform != "ios" {
                    Text(platformDisplayName)
                        .font(.caption2)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.blue.opacity(0.15), in: Capsule())
                }

                Spacer()

                if canExpand {
                    Button {
                        isExpanded.toggle()
                    } label: {
                        Text(isExpanded ? "Show less" : "Show more")
                            .font(.caption)
                    }
                    .accessibilityIdentifier("historyRowExpandButton-\(item.id)")
                }
            }
        }
    }

    @ViewBuilder
    private func transcriptSection(title: String, text: String) -> some View {
        if usesInlineDensityLayout {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                if title == "Polished" {
                    Image(systemName: "wand.and.stars")
                        .foregroundStyle(.purple)
                        .accessibilityLabel(title)
                }
                Text(text)
                    .font(.subheadline)
                    .lineLimit(isExpanded ? nil : 1)
            }
            .animation(.easeInOut(duration: 0.2), value: isExpanded)
        } else {
            VStack(alignment: .leading, spacing: 3) {
                Text(title.uppercased())
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(text)
                    .font(.body)
                    .lineLimit(isExpanded ? nil : 3)
            }
            .animation(.easeInOut(duration: 0.2), value: isExpanded)
        }
    }

    private var usesInlineDensityLayout: Bool {
        density.prefersInlineLayout(dynamicTypeSize: dynamicTypeSize)
    }

    private var canExpand: Bool {
        max(item.transcription.count, item.postProcessedTranscription?.count ?? 0) > 150
    }

    private var modelDisplayName: String {
        ModelCatalog.friendlyName(for: item.model)
    }

    private var platformDisplayName: String {
        switch item.originPlatform {
        case "macos":
            return "Mac"
        case "ios":
            return "iPhone or iPad"
        default:
            return item.originPlatform
        }
    }

}

/// The collapsible "Session details" rows for one History entry.
private struct HistorySessionDetailsView: View {
    let details: HistoryDetailSummary
    let itemID: UUID
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { isExpanded.toggle() }
            } label: {
                Label("Session details", systemImage: isExpanded ? "chevron.up" : "info.circle")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .frame(minHeight: 44, alignment: .leading)
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            .accessibilityHint("Shows trigger, models, timings and cost")
            .accessibilityIdentifier("historySessionDetailsButton-\(itemID)")

            if isExpanded {
                ForEach(details.rows) { row in
                    LabeledContent(row.title, value: row.value)
                        .font(.caption)
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("historySessionDetail-\(row.id)-\(itemID)")
                }
            }
        }
    }
}
#endif
