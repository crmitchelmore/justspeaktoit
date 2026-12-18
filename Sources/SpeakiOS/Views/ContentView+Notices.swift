#if os(iOS)
import SpeakCore
import SwiftUI

extension ContentView {
    /// Shown while a Transcribe started from the launch prompt runs, so the
    /// tap visibly does something (issue #1617).
    @ViewBuilder var recoveryProgressBanner: some View {
        if let inFlight = recoveryInFlight, recovery.recovering == inFlight {
            HStack(spacing: 8) {
                ProgressView()
                Text("Transcribing interrupted recording…")
                    .font(.subheadline)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
            .padding(.top, 8)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("captureRecoveryProgress")
            .onAppear {
                AccessibilityNotification.Announcement("Transcribing interrupted recording").post()
            }
        }
    }

    /// Status lines above the transcript: why capture stopped, and when the
    /// chosen microphone is missing so recording fell back to the system route.
    @ViewBuilder var captureNotices: some View {
        if let notice = handsFree.captureStopNotice
            ?? coordinator.captureStopNotice ?? backgroundService.captureStopNotice {
            Text(notice)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("captureStopNotice")
        }
        if let notice = microphoneStatus.notice(forSavedUID: settings.preferredAudioInputUID) {
            Label(notice, systemImage: "mic.slash")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("microphoneFallbackNotice")
        } else if let input = microphoneStatus.initialInput {
            Label(input.caption, systemImage: input.mismatch ? "exclamationmark.triangle" : "mic")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("microphoneInitialInput")
        }
    }
}
#endif
