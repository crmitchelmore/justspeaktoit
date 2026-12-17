import AppKit
import SpeakCore
import SwiftUI
import UniformTypeIdentifiers

extension CustomRecordingSoundStore {
  /// The Mac's custom cues: `Application Support/<release train>/RecordingSounds`.
  static let mac = CustomRecordingSoundStore.applicationSupport(appFolder: ReleaseTrain.current.supportDirectory)
}

/// Choose, preview and reset the user's own start and stop sounds, with the
/// format and length guidance beside the buttons.
struct CustomRecordingSoundsSection: View {
  let preview: (RecordingFeedbackSound) -> Void
  @State private var names: [RecordingFeedbackSound: String] = Self.currentNames()
  @State private var message: (text: String, isError: Bool)?

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Custom sounds")
        .font(.subheadline)
        .foregroundStyle(.secondary)
      ForEach(RecordingFeedbackSound.allCases, id: \.self) { sound in
        row(for: sound)
      }
      Text(CustomRecordingSoundPolicy.guidance(for: .apple))
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("customRecordingSoundGuidance")
      if let message {
        Text(message.text)
          .font(.caption)
          .foregroundStyle(message.isError ? Color.red : Color.secondary)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("customRecordingSoundMessage")
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: CustomRecordingSoundStore.didChange)) { _ in
      names = Self.currentNames()
    }
  }

  private func row(for sound: RecordingFeedbackSound) -> some View {
    let title = sound == .start ? "Start" : "Stop"
    return HStack(spacing: 8) {
      Text("\(title):")
      Text(names[sound].map { "Custom (\($0))" } ?? "Profile sound")
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.middle)
      Spacer()
      Button("Choose…") { choose(sound) }
        .accessibilityLabel("Choose custom \(sound.rawValue) sound")
        .accessibilityIdentifier("customRecordingSoundChoose.\(sound.rawValue)")
      Button {
        preview(sound)
      } label: {
        Image(systemName: "play.fill")
      }
      .help("Play the \(sound.rawValue) sound")
      .accessibilityLabel("Play \(sound.rawValue) sound")
      .accessibilityIdentifier("customRecordingSoundPlay.\(sound.rawValue)")
      Button("Reset") {
        CustomRecordingSoundStore.mac.reset(sound)
        message = ("\(title) sound reset to the profile sound.", false)
      }
      .disabled(names[sound] == nil)
      .accessibilityLabel("Reset \(sound.rawValue) sound to the profile sound")
      .accessibilityIdentifier("customRecordingSoundReset.\(sound.rawValue)")
    }
    .buttonStyle(.bordered)
    .font(.callout)
  }

  private func choose(_ sound: RecordingFeedbackSound) {
    let panel = NSOpenPanel()
    panel.title = sound == .start ? "Choose a start sound" : "Choose a stop sound"
    panel.message = CustomRecordingSoundPolicy.guidance(for: .apple)
    panel.allowedContentTypes = CustomRecordingSoundHost.apple.supportedExtensions
      .compactMap { UTType(filenameExtension: $0) }
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = false
    guard panel.runModal() == .OK, let url = panel.url else { return }
    do {
      let note = try CustomRecordingSoundImporter.importSound(from: url, for: sound, into: .mac)
      message = (note ?? "Custom \(sound.rawValue) sound saved.", false)
      names = Self.currentNames()
      preview(sound)
    } catch {
      message = (error.localizedDescription, true)
    }
  }

  private static func currentNames() -> [RecordingFeedbackSound: String] {
    var names: [RecordingFeedbackSound: String] = [:]
    for sound in RecordingFeedbackSound.allCases {
      names[sound] = CustomRecordingSoundStore.mac.displayName(for: sound)
    }
    return names
  }
}
