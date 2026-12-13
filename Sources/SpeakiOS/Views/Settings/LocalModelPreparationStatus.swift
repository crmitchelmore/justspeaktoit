#if os(iOS)
import SpeakCore
import SwiftUI

/// This state belongs to the model runtime, so it follows a load from
/// Settings back to the recorder and across windows.
struct LocalModelPreparationStatus: View {
    @ObservedObject private var readiness = IOSLocalModelReadiness.shared
    var onlyWhileLoading = false

    var body: some View {
        if let model = readiness.model {
            switch readiness.phase {
            case .loading:
                VStack(alignment: .leading, spacing: 5) {
                    ProgressView {
                        if let previous = readiness.unloadingName {
                            Text("Releasing \(previous) before loading \(model.displayName)…")
                        } else {
                            Text("Loading \(model.displayName) into memory…")
                        }
                    }
                    .accessibilityIdentifier("localTranscriptionLoading")
                    Text(model.id == FluidAudioLocalModels.cohereTranscribeID
                        ? "Testing Cohere with silence. Keep the app open. The first test can take minutes."
                        : "Keep the app open. You can record when the model is ready.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if !onlyWhileLoading {
                        Text("Your previous model stays selected until the new one is ready.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            case .ready where !onlyWhileLoading:
                Label("\(model.displayName) is ready. iOS may free this memory and load the model again later.",
                      systemImage: "checkmark.circle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("localTranscriptionReady")
            case let .failed(reason) where !onlyWhileLoading:
                Label(reason, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("localTranscriptionLoadFailed")
            default:
                EmptyView()
            }
        }
    }
}
#endif
