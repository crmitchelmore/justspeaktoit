import SpeakCore
import SwiftUI

struct DownloadReferenceLabel: View {
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var environment: AppEnvironment
    let identifiers: [String]

    var body: some View {
        if let warning = DownloadReferences(identifiers: identifiers).summary(
            batch: settings.localTranscriptionModel, streaming: settings.localStreamingModelSource,
            cleanup: settings.postProcessingModel, profiles: environment.profiles.profiles
        ) {
            Text(warning).font(.caption).fixedSize(horizontal: false, vertical: true)
        }
    }
}
