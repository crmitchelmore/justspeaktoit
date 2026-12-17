#if os(iOS)
import ActivityKit
import Combine
import SpeakCore
import UIKit

/// Effects used by the headless recording owner. Tests can replace every
/// activity operation together, including completion, without touching ActivityKit.
@MainActor
struct RecordingServiceActivity {
    typealias Status = TranscriptionActivityAttributes.TranscriptionStatus

    var start: (String, Status) -> Bool
    var update: (Status, String, Int, Int) -> Void
    var endActivity: () -> Void
    var reportError: (String) -> Void
    var complete: TranscriptionRecordingService.ActivityCompletion
    var hasActiveResult: (String) -> Bool = { _ in false }
    var completeOwned: TranscriptionRecordingService.OwnedActivityCompletion?
    var hasActiveResultSurface: (UUID) -> Bool = { _ in false }
    var reportCodedError: ((String, String) -> Void)?
    var endFailedActivity: ((String, String) -> Void)?
    var running: Published<Bool>.Publisher?
    var isStillActive: (@MainActor () -> Bool)?

    func retireFailedActivity(_ failure: CaptureStartFailurePresentation) {
        if let endFailedActivity {
            endFailedActivity(failure.message, failure.code)
        } else {
            self.endActivity()
        }
    }

    func reportClassifiedError(_ error: Error) {
        if let reportCodedError {
            reportCodedError(error.localizedDescription, CaptureStartFailurePresentation.make(for: error).code)
        } else {
            self.reportError(error.localizedDescription)
        }
    }

    func startActivity(provider: String, initialStatus: Status) -> Bool {
        self.start(provider, initialStatus)
    }

    func updateActivity(status: Status, lastSnippet: String, wordCount: Int, duration: Int) {
        self.update(status, lastSnippet, wordCount, duration)
    }

    static func live(_ manager: TranscriptionActivityManager) -> Self {
        Self(
            start: { manager.startActivity(provider: $0, initialStatus: $1) },
            update: { manager.updateActivity(status: $0, lastSnippet: $1, wordCount: $2, duration: $3) },
            endActivity: { manager.endActivity() },
            reportError: { manager.reportError($0) },
            complete: { count, duration, primedMessage, outcome, preview, message, identifier in
                manager.completeActivity(
                    finalWordCount: count,
                    duration: duration,
                    keepPrimed: true,
                    primedMessage: primedMessage,
                    completionOutcome: outcome,
                    resultPreview: preview,
                    completionMessage: message,
                    resultCompletionID: identifier
                )
            },
            hasActiveResult: { manager.hasActiveResult(completionID: $0) },
            completeOwned: { count, duration, primedMessage, outcome, preview, message, identifier, owner in
                manager.completeActivity(
                    finalWordCount: count, duration: duration, keepPrimed: true,
                    primedMessage: primedMessage, completionOutcome: outcome,
                    resultPreview: preview, completionMessage: message, resultCompletionID: identifier,
                    surfaceOwnerID: owner
                )
            },
            hasActiveResultSurface: { manager.hasActiveResult(surfaceOwnerID: $0) },
            reportCodedError: { manager.reportError($0, failureCode: $1) },
            endFailedActivity: { manager.endActivity(errorMessage: $0, failureCode: $1) },
            running: manager.$isActivityRunning,
            isStillActive: {
                // ActivityKit can change the state before the manager's observer runs.
                manager.currentActivity.map { $0.activityState == .active } ?? manager.isActivityRunning
            }
        )
    }
}

/// Missing collaborators in the recording service's existing initializer seam.
/// Production defaults are resolved only when the service is constructed; mutable
/// settings and application state are still read at the phase that needs them.
@MainActor
struct RecordingServiceDependencies {
    let settings: AppSettings
    let activity: RecordingServiceActivity
    let keyboardDelivery: KeyboardDeliveryStore
    let recordDictation: (CaptureTrigger, String) -> Void
    let markDelivered: (UUID) -> Void
    let applicationState: () -> UIApplication.State
    var notifyTranscriptReady: (TranscriptReadyNotificationInput) -> Void = { _ in }
    var focusOverride: @MainActor (CaptureRunParameters) async throws -> FocusCaptureOverride = { _ in .none }
    /// Queues an offline on-device capture for a cloud upgrade (issue #999).
    var tagOfflineCapture: (iOSHistoryItem, UUID, String) -> Void = { _, _, _ in }
    /// Learned corrections (#1651): loaded during the drain, applied to the final text.
    var prepareLearnedCorrections: @MainActor () async -> Void = {}
    var applyLearnedCorrections: @MainActor (String) -> String = { $0 }
    /// Consent for each cloud AI provider (issue #1805). Nil skips the check,
    /// which only test harnesses do.
    var cloudSharingConsent: IOSCloudSharingConsentPrompt?

    static func live(settings: AppSettings = .shared) -> Self {
        Self(
            settings: settings,
            activity: .live(.shared),
            keyboardDelivery: .shared,
            recordDictation: { CaptureOnboardingStore.shared.recordDictation(trigger: $0, transcript: $1) },
            markDelivered: { CaptureSafetyClaimStore.shared.markDelivered(recording: $0) },
            applicationState: { UIApplication.shared.applicationState },
            notifyTranscriptReady: { TranscriptReadyNotificationCoordinator.shared.submit($0) },
            focusOverride: FocusCaptureReconciliation.live(explicit:),
            tagOfflineCapture: {
                OfflineTranscriptUpgrader.shared.tag(item: $0, recordingID: $1, intendedModelID: $2)
            },
            prepareLearnedCorrections: { await IOSLearnedCorrections.shared.waitUntilLoaded() },
            applyLearnedCorrections: { IOSLearnedCorrections.shared.apply(to: $0) },
            cloudSharingConsent: .shared
        )
    }
}
#endif
