import SpeakCore
import AppKit
import SwiftUI

@MainActor
private func retrySavedAudio(_ item: HistoryItem, in environment: AppEnvironment) async {
  guard let url = item.audioFileURL else { return }
  let available = await Task.detached(priority: .utility) { HistoryRecordingState.probe(url) }.value
  guard available == .available, let current = environment.history.item(id: item.id),
        current.audioFileURL == url else {
    let alert = NSAlert()
    alert.messageText = "Recording missing or unreadable"
    alert.informativeText = "The saved transcript was kept."
    alert.runModal()
    return
  }
  await environment.main.reprocessHistoryItem(current)
}

/// The right-click menu of a History row.
struct HistoryItemContextMenu: View {
  let item: HistoryItem
  let recording: HistoryRecordingState
  let environment: AppEnvironment
  let onReviewIssueReport: () -> Void
  let onDelete: () -> Void

  @ViewBuilder
  var body: some View {
    if let raw = item.rawTranscription {
      Button {
        CopyFeedback.copy(raw)
      } label: {
        Label("Copy Raw Transcription", systemImage: "doc.on.doc")
      }
    }

    if let processed = item.postProcessedTranscription {
      Button {
        CopyFeedback.copy(processed)
      } label: {
        Label("Copy Processed Transcription", systemImage: "doc.on.doc.fill")
      }
    }

    // Successful requests can be reported too: wrong text, a slow request or the wrong model.
    Divider()

    Button {
      onReviewIssueReport()
    } label: {
      Label("Review Issue Report…", systemImage: "ladybug")
    }
    .accessibilityIdentifier("historyMenuReviewIssueReport-\(item.id)")

    Button {
      onReviewIssueReport()
    } label: {
      Label("Review Before Copying…", systemImage: "doc.on.clipboard")
    }
    .accessibilityIdentifier("historyMenuReviewBeforeCopying-\(item.id)")

    Divider()

    if recording == .available {
      Button {
        Task { await retrySavedAudio(item, in: environment) }
      } label: {
        Label("Reprocess with Current Model", systemImage: "arrow.triangle.2.circlepath")
      }
      .disabled(environment.main.isBusy)
      .speakTooltip(HistoryReprocessTooltip.text(settings: environment.settings))
    }

    if recording == .available, let url = item.audioFileURL {
      Button {
        NSWorkspace.shared.open(url)
      } label: {
        Label("Play Audio", systemImage: "play.circle")
      }

      Button {
        NSWorkspace.shared.activateFileViewerSelecting([url])
      } label: {
        Label("Show in Finder", systemImage: "folder")
      }
    }

    Divider()

    Button(role: .destructive) {
      onDelete()
    } label: {
      Label("Delete", systemImage: "trash")
    }
  }
}

/// Show in Finder and Reprocess, below an expanded History row.
struct HistoryItemFooterActions: View {
  @EnvironmentObject private var environment: AppEnvironment
  let item: HistoryItem
  let recording: HistoryRecordingState
  let onReviewIssueReport: () -> Void

  var body: some View {
    HStack(spacing: 12) {
      if recording == .available, let url = item.audioFileURL {
        Button {
          NSWorkspace.shared.activateFileViewerSelecting([url])
        } label: {
          Label("Show in Finder", systemImage: "folder")
        }
        .speakTooltip("Open the folder where this recording lives so you can manage or share the original audio.")

        Button {
          Task { await retrySavedAudio(item, in: environment) }
        } label: {
          Label {
            HStack(spacing: 6) {
              Text("Reprocess")
              Image(systemName: "questionmark.circle")
                .imageScale(.small)
            }
          } icon: {
            Image(systemName: "arrow.triangle.2.circlepath")
          }
        }
        .disabled(environment.main.isBusy)
        .speakTooltip(HistoryReprocessTooltip.text(settings: environment.settings))
      }
      // Failed entries offer this in their Errors section.
      if item.errors.isEmpty {
        Button {
          onReviewIssueReport()
        } label: {
          Label("Review Issue Report…", systemImage: "ladybug")
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("historyReviewIssueReport-\(item.id)")
        .speakTooltip("Report wrong text, a slow request or the wrong model. Review the exact public draft first.")
      }
      if environment.main.isBusy {
        ProgressView()
          .controlSize(.small)
      }
    }
    .buttonStyle(.borderedProminent)
    .controlSize(.small)
    .tint(.accentColor)
  }
}

/// Explains which models Reprocess will use with the current settings.
@MainActor
enum HistoryReprocessTooltip {
  static func text(settings: AppSettings) -> String {
    let postProcessing = settings.postProcessingEnabled && settings.speedMode == .instant
      ? """
        Post-processing will also use your current post-processing model: \
        \(ModelCatalog.friendlyName(for: settings.postProcessingModel)).
        """
      : "Post-processing is currently off, so only transcription will be rerun."
    return """
      Reprocess reruns this saved audio with your current settings, not the model originally used. \
      It will use \(modelDescription(settings: settings)). \(postProcessing)
      """
  }

  private static func modelDescription(settings: AppSettings) -> String {
    if settings.transcriptionMode == .localModel {
      let modelName = ModelCatalog.friendlyName(for: settings.localTranscriptionModel)
      if settings.localTranscriptionMode == .streaming {
        return "\(modelName) from Local Batch; Local Streaming candidates are not used for saved-audio reprocessing yet"
      }
      return "\(modelName) from Local Batch"
    }
    return "\(ModelCatalog.friendlyName(for: settings.batchTranscriptionModel)) from Remote Batch"
  }
}
