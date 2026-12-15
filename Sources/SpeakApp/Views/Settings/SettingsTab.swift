import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable, Hashable {
  case general
  case transcription
  case postProcessing
  case profiles
  case voiceOutput
  case pronunciation
  case apiKeys
  case shortcuts
  case permissions
  case compareModels
  case dataMigration
  case about

  var id: String { rawValue }

  var title: String {
    title(isAssemblyAI: false)
  }

  // One label per settings destination.
  // swiftlint:disable:next cyclomatic_complexity
  func title(isAssemblyAI: Bool) -> String {
    switch self {
    case .general: return "General"
    case .transcription: return "Transcription"
    case .postProcessing: return isAssemblyAI ? "Pre- & Post-processing" : "Post-processing"
    case .profiles: return "Profiles"
    case .voiceOutput: return "Voice Output"
    case .pronunciation: return "Pronunciation"
    case .apiKeys: return "API Keys"
    case .shortcuts: return "Keyboard"
    case .permissions: return "Permissions"
    case .compareModels: return "Compare Models"
    case .dataMigration: return "Data & Migration"
    case .about: return "About"
    }
  }

  var systemImage: String {
    switch self {
    case .general: return "gearshape"
    case .transcription: return "waveform"
    case .postProcessing: return "wand.and.stars"
    case .profiles: return "person.crop.rectangle.stack"
    case .voiceOutput: return "speaker.wave.3"
    case .pronunciation: return "character.book.closed"
    case .apiKeys: return "key.fill"
    case .shortcuts: return "keyboard"
    case .permissions: return "hand.raised.fill"
    case .compareModels: return "rectangle.split.3x1"
    case .dataMigration: return "arrow.up.arrow.down.square"
    case .about: return "info.circle"
    }
  }
}
