#if os(iOS)
import SpeakCore
import SwiftUI

struct IOSDownloadReferenceLabel: View {
    let identifier: String
    @ObservedObject var settings: AppSettings

    var body: some View {
        let keyboard = KeyboardDictationPreferencesStore.shared.profileSelection().selectedProfile
        let dependencies = DownloadReferences(identifiers: [identifier])
        if let warning = dependencies.summary(
            batch: WhisperKitHuggingFaceModels.normalizedModelID(settings.batchTranscriptionModel),
            streaming: settings.selectedModel, cleanup: settings.postProcessingModel,
            keyboard: keyboard.postProcessingModelIdentifier == identifier
                ? identifier : keyboard.transcriptionModelIdentifier
        ) {
            Text(warning).font(.footnote)
        }
    }
}
#endif
