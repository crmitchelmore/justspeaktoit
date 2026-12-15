import SpeakCore
import AppKit
import SwiftUI

/// Sheet for creating or editing a single dictation profile.
struct ProfileEditorView: View {
  @Environment(\.dismiss) private var dismiss
  @ObservedObject var settings: AppSettings
  private let originalID: UUID?
  private let onSave: (DictationProfile) -> Void
  private let storage: SecureAppStorage

  @State private var draft: ProfileEditorDraft

  init(
    profile: DictationProfile?, settings: AppSettings, storage: SecureAppStorage,
    onSave: @escaping (DictationProfile) -> Void
  ) {
    self.settings = settings
    self.storage = storage
    self.originalID = profile?.id
    self.onSave = onSave
    _draft = State(initialValue: ProfileEditorDraft(profile: profile, settings: settings))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text(originalID == nil ? "New Profile" : "Edit Profile")
          .font(.headline)
        Spacer()
        Button("Cancel") { dismiss() }
          .keyboardShortcut(.cancelAction)
        Button("Save") {
          onSave(draft.profile(id: originalID))
          dismiss()
        }
        .buttonStyle(.borderedProminent)
        .keyboardShortcut(.defaultAction)
        .disabled(!draft.canSave)
      }
      .padding(16)

      Divider()

      ScrollView {
        VStack(alignment: .leading, spacing: 20) {
          VStack(alignment: .leading, spacing: 6) {
            Text("Name")
              .font(.subheadline.weight(.semibold))
            TextField("e.g. Slack, Email, Code", text: $draft.name)
              .textFieldStyle(.roundedBorder)
          }

          ProfileAppsSection(bundleIDs: $draft.bundleIDs)

          transcriptionSection
          polishSection
          languageSection
          issuesSection
        }
        .padding(16)
      }
    }
    .frame(minWidth: 560, minHeight: 620)
  }
}

// MARK: - Editor sections

extension ProfileEditorView {
  fileprivate var transcriptionSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Transcription")
        .font(.subheadline.weight(.semibold))
      Picker("Transcription", selection: $draft.transcriptionChoice) {
        ForEach(ProfileTranscriptionChoice.allCases) { choice in
          Text(choice.displayName).tag(choice)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()

      if draft.transcriptionChoice == .streaming {
        ModelPicker(
          title: "Streaming Model",
          help: "Model used while recording when this profile is active. "
            + "Custom identifiers must belong to a supported live provider. "
            + "OpenRouter models can't stream; choose Remote Batch to use one.",
          options: ModelCatalog.liveTranscription,
          value: $draft.streamingModel,
          credentialPurpose: .liveTranscription,
          storedAPIKeyIdentifiers: Set(settings.trackedAPIKeyIdentifiers)
        )
      } else if draft.transcriptionChoice == .batch {
        ModelPicker(
          title: "Batch Model",
          help: "Model the finished recording is sent to when this profile is active.",
          options: ModelPickerOpenRouterBrowsers.batchOptions(selected: draft.batchModel),
          value: $draft.batchModel,
          credentialPurpose: .batchTranscription,
          storedAPIKeyIdentifiers: Set(settings.trackedAPIKeyIdentifiers),
          openRouterBrowser: ModelPickerOpenRouterBrowsers.batchTranscription(
            selection: draft.batchModel, storage: storage
          )
        )
      } else if draft.transcriptionChoice == .local {
        ModelPicker(
          title: "Local Model",
          help: "Downloaded model that transcribes the finished recording on this Mac "
            + "when this profile is active.",
          options: ModelCatalog.availableLocalTranscription.map(\.option),
          value: $draft.localModel,
          credentialPurpose: .batchTranscription,
          storedAPIKeyIdentifiers: Set(settings.trackedAPIKeyIdentifiers),
          allowsCustom: false
        )
      }
    }
  }

  fileprivate var polishSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Polish (Post-processing)")
        .font(.subheadline.weight(.semibold))
      Picker("Polish", selection: $draft.polishChoice) {
        ForEach(ProfilePolishChoice.allCases) { choice in
          Text(choice.displayName).tag(choice)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()

      if draft.polishChoice == .enabled {
        // Catalogue models only: a custom identifier would be normalised away
        // at session time, so it cannot be offered here.
        ModelPicker(
          title: "Polish Model",
          help: "LLM used to clean up the transcript for this profile. "
            + "Runs after recording even when Live Polish is your usual speed mode.",
          options: ModelPickerOpenRouterBrowsers.cleanupOptions(
            ModelCatalog.postProcessing, selected: draft.polishModel
          ),
          value: $draft.polishModel,
          credentialPurpose: .postProcessing,
          storedAPIKeyIdentifiers: Set(settings.trackedAPIKeyIdentifiers),
          usesDetailedChooser: true,
          allowsCustom: false,
          openRouterBrowser: ModelPickerOpenRouterBrowsers.cleanup(
            selection: draft.polishModel,
            discoveryEnabled: $settings.cleanupModelDiscoveryEnabled,
            temperature: nil
          )
        )

        if draft.usesRulesCleanup {
          Text(
            "The built-in rules cleaner fixes spacing, punctuation and capitalisation only. "
              + "It does not use prompts, an output language or lexicon directives, so those options are hidden."
          )
          .font(.caption)
          .foregroundStyle(.secondary)
        } else {
          promptControls
        }
      }
    }
  }

  fileprivate var promptControls: some View {
    Group {
      Toggle("Custom polish prompt", isOn: $draft.useCustomPrompt)
      if draft.useCustomPrompt {
        TextEditor(text: $draft.customPrompt)
          .accessibilityLabel("Custom polish prompt")
          .accessibilityIdentifier("profileCustomPolishPrompt")
          .font(.body.monospaced())
          .frame(minHeight: 120)
          .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
              .strokeBorder(Color.secondary.opacity(0.3))
              .allowsHitTesting(false)
          )
        Text("Replaces the app’s cleanup instructions for this profile.")
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      LongListPicker(
        title: "Output Language",
        items: [LongListChoice(id: "", title: "Use app setting")]
          + Self.outputLanguages.map { LongListChoice(id: $0, title: $0) },
        id: { $0.id }, selection: $draft.outputLanguage, searchText: { [$0.title] },
        row: { item in
        Text(item.title)
      })
      .pickerStyle(.menu)

      Toggle("Include personal lexicon directives", isOn: $draft.includeLexiconDirectives)
      Toggle("Include context tags", isOn: $draft.includeContextTags)
    }
  }

  fileprivate var languageSection: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Spoken Language")
        .font(.subheadline.weight(.semibold))
      LongListPicker(
        title: "Spoken Language",
        items: [LongListChoice(id: "", title: "Use app setting")]
          + TranscriptionLanguageCatalog.options.map { LongListChoice(id: $0.id, title: $0.displayName) },
        id: { $0.id }, selection: $draft.languageIdentifier, searchText: { [$0.title, $0.id] },
        row: { item in
        Text(item.title)
      })
      .pickerStyle(.menu)
      .labelsHidden()
    }
  }

  /// Why the profile cannot be saved yet. Shown instead of letting a
  /// configuration through that would not run as displayed.
  @ViewBuilder
  fileprivate var issuesSection: some View {
    let issues = draft.issues
    if !issues.isEmpty {
      VStack(alignment: .leading, spacing: 4) {
        ForEach(Array(issues.enumerated()), id: \.offset) { _, issue in
          Label(issue.message, systemImage: "exclamationmark.triangle")
            .font(.caption)
            .foregroundStyle(.orange)
        }
      }
      .accessibilityElement(children: .combine)
    }
  }

  fileprivate static var outputLanguages: [String] {
    [
      "English", "British English", "Spanish", "French", "German", "Italian",
      "Portuguese", "Chinese", "Japanese", "Korean", "Russian", "Arabic", "Hindi"
    ]
  }
}
