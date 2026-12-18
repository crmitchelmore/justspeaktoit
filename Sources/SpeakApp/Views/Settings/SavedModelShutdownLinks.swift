import SpeakCore
import SwiftUI

struct SavedModelShutdownLinks: View {
    @EnvironmentObject private var environment: AppEnvironment
    @ObservedObject var settings: AppSettings
    @ObservedObject var store: DictationProfileStore
    @Binding var sidebarSelection: SidebarItem?
    let hidesModelSelection: Bool
    @State private var editing: DictationProfile?

    var body: some View {
        let groups = SavedModelShutdown.groups(
            transcription: settings.activeTranscriptionModelIdentifier, profiles: store.profiles,
            defaultVoice: settings.defaultTTSVoice, favoriteVoices: settings.ttsFavoriteVoices
        )
        if !groups.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(groups, id: \.first?.retirement.shutdownDay) { group in
                    if let first = group.first {
                        Text("Provider shutdown · \(first.retirement.shutdownDay) UTC").font(.headline)
                    }
                    ForEach(group) { choice in
                        Button(choice.title) { open(choice) }
                            .accessibilityIdentifier("shutdownChoice.\(choice.id)")
                        Text(choice.guidance).font(.caption).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .sheet(item: $editing) { profile in
                ProfileEditorView(profile: profile, settings: settings, storage: environment.secureStorage) {
                    store.upsert($0)
                }
            }
        }
    }

    private func open(_ choice: SavedModelShutdown) {
        if let id = choice.profileID {
            editing = store.profiles.first { $0.id == id }
        } else if choice.retirement.mode == .speech {
            environment.settingsSearchTarget = choice.id.hasPrefix("voiceOutput.favorites.")
                ? "voiceOutput.favorites" : choice.id
            sidebarSelection = .settings(.voiceOutput)
        } else {
            environment.settingsSearchTarget = hidesModelSelection && choice.retirement.mode == .batch
                ? "transcription.mode" : choice.id
            sidebarSelection = .settings(.transcription)
        }
    }
}
