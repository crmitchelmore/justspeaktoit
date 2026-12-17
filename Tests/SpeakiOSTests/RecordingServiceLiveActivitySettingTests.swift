#if os(iOS) && DEBUG && targetEnvironment(simulator)
import ActivityKit
import Combine
import Foundation
import UIKit
import XCTest
@testable import SpeakCore
@testable import SpeakiOSLib

/// The app's Live Activities setting decides whether a finished capture keeps a
/// result row on screen, which in turn decides whether the Transcript Ready
/// alert may show (#1017).
@MainActor
final class RecordingServiceLiveActivitySettingTests: XCTestCase {
    func testSettingOff_BackgroundRequiredActivityEndsAtFinalisationAndAlertIsEligible() async throws {
        let capture = try BackgroundCapture(liveActivitiesEnabled: false)
        let (harness, activity, manager) = (capture.harness, capture.activity, capture.manager)
        defer { harness.cleanUp(); manager.endActivity() }
        let service = harness.makeService(activity: .live(manager))

        try await service.startRecording(requiresLiveActivity: true)
        XCTAssertNotNil(manager.activity, "iOS still requires an activity to start background capture")
        _ = await service.stopRecording(destination: .historyOnly)
        for _ in 0..<20 where activity.endCount == 0 { await Task.yield() }

        XCTAssertNil(manager.activity, "No activity may linger once the result is final")
        XCTAssertEqual(activity.endCount, 1)
        XCTAssertNotEqual(activity.transcriptionState.status, .completed, "No result row was published")
        let input = try XCTUnwrap(harness.notifications.first)
        XCTAssertFalse(input.matchingResultActivity)
        XCTAssertTrue(input.isEligible)
        XCTAssertEqual(input.historyID, harness.history.items.first?.id)
    }

    func testSettingOn_ResultRowStaysAndSuppressesAlertAsBefore() async throws {
        let capture = try BackgroundCapture(liveActivitiesEnabled: true)
        let (harness, activity, manager) = (capture.harness, capture.activity, capture.manager)
        defer { harness.cleanUp(); manager.endActivity() }
        let service = harness.makeService(activity: .live(manager))

        try await service.startRecording(requiresLiveActivity: true)
        _ = await service.stopRecording(destination: .historyOnly)

        XCTAssertNotNil(manager.activity)
        XCTAssertEqual(activity.endCount, 0)
        XCTAssertEqual(manager.latestState?.status, .completed)
        let input = try XCTUnwrap(harness.notifications.first)
        XCTAssertTrue(input.matchingResultActivity)
        XCTAssertFalse(input.isEligible)
    }

    func testSettingOff_ForegroundStartRequestsNoActivity() async throws {
        let harness = try DependencyHarness()
        defer { harness.cleanUp() }
        harness.settings.liveActivitiesEnabled = false
        harness.defaults.set("Foreground words", forKey: "simulatorValidationTranscript")
        let service = harness.makeService()

        try await service.startRecording(requiresLiveActivity: true)
        XCTAssertTrue(service.isRunning)
        XCTAssertTrue(harness.activityStarts.isEmpty)
        _ = await service.stopRecording(destination: .historyOnly)
        XCTAssertTrue(harness.completions.isEmpty)
        XCTAssertEqual(harness.history.items.map(\.transcription), ["Foreground words"])
    }

    @available(iOS 18, *)
    func testIntentRetryInForeground_StillRefusesUnavailableActivityBeforeOpeningMic() async throws {
        let harness = try DependencyHarness()
        defer { harness.cleanUp() }
        harness.applicationState = .background
        harness.settings.liveActivitiesEnabled = false
        harness.activityStartsSuccessfully = false
        let service = harness.makeService()
        let session = ForegroundTestSession()
        service.makeSession = { session }

        do {
            try await startRecordingWithForegroundRecovery(service: service, start: { request in
                try await service.startRecording(trigger: .shortcut, destination: nil, configurationRequest: request)
            }, continueInForeground: { continuation in
                harness.applicationState = .active
                try await continuation()
            })
            XCTFail("Foreground continuation must not bypass the recording intent's activity requirement")
        } catch iOSTranscriptionError.liveActivityUnavailable {}

        XCTAssertEqual(harness.activityStarts, [.arming, .arming])
        XCTAssertEqual(session.starts, 0)
        XCTAssertEqual(service.state, .idle)
        XCTAssertFalse(service.sharedState.isRecording)
        XCTAssertEqual(CaptureOutcomeJournal.lastFailureCode(defaults: harness.defaults), "start_live_activity")
    }

    func testControlLosingItsActivityDuringStart_CancelsInsteadOfActivating() async throws {
        let capture = try BackgroundCapture(liveActivitiesEnabled: false, transcript: nil)
        defer { capture.harness.cleanUp(); capture.manager.endActivity() }
        capture.harness.applicationState = .active
        let service = capture.harness.makeService(activity: .live(capture.manager))
        let session = ForegroundTestSession()
        session.startOperation = { [weak session] in
            let observer = try XCTUnwrap(capture.activity.observers.last)
            capture.activity.activityState = .dismissed
            observer(.dismissed)
            XCTAssertEqual(session?.cancellations, 1, "Cancel while the backend is still starting")
        }
        service.makeSession = { session }

        do {
            try await service.startRecording(trigger: .control)
            XCTFail("A retired start cannot activate")
        } catch is CancellationError {}
        XCTAssertEqual(service.state, .idle)
        XCTAssertFalse(service.sharedState.isRecording)
        XCTAssertTrue(capture.harness.history.items.isEmpty)
    }

    func testDismissedRequiredActivity_FinalisesOnceToFrozenDestination() async throws {
        let capture = try BackgroundCapture(liveActivitiesEnabled: true, transcript: nil)
        defer { capture.harness.cleanUp(); capture.manager.endActivity() }
        capture.harness.settings.hardwareTriggerDestination = .historyOnly
        let service = capture.harness.makeService(activity: .live(capture.manager))
        let session = ForegroundTestSession()
        service.makeSession = { session }
        try await service.startRecording(trigger: .shortcut)
        capture.harness.settings.hardwareTriggerDestination = .clipboard
        let idle = expectation(description: "Capture settled after its activity disappeared")
        let observation = service.$state.first(where: { $0 == .idle }).sink { _ in idle.fulfill() }
        defer { observation.cancel() }

        let observer = try XCTUnwrap(capture.activity.observers.last)
        capture.activity.activityState = .dismissed
        observer(.dismissed)
        observer(.ended)
        await fulfillment(of: [idle], timeout: 2)

        XCTAssertEqual(session.stops, 1)
        XCTAssertEqual(capture.harness.history.items.map(\.transcription), ["final words"])
        XCTAssertTrue(capture.harness.pasteboard.writes.isEmpty)
        XCTAssertFalse(service.sharedState.isRecording)
        XCTAssertNotNil(service.captureStopNotice)
        XCTAssertNil(service.lastSessionError)
    }

    func testCancel_KeepsRequiredActivityUntilAudioReleaseSettles() async throws {
        let capture = try BackgroundCapture(liveActivitiesEnabled: true, transcript: nil)
        defer { capture.harness.cleanUp(); capture.manager.endActivity() }
        let service = capture.harness.makeService(activity: .live(capture.manager))
        let session = ForegroundTestSession()
        let release = ForegroundTestSuspension("Audio cleanup still owns the session")
        defer { release.release() }
        session.cancellationSettlement = { await release.wait() }
        service.makeSession = { session }
        try await service.startRecording(trigger: .control)
        service.cancelRecording()
        await fulfillment(of: [release.entered], timeout: 2)
        XCTAssertTrue(capture.manager.isActivityRunning)
        let idle = expectation(description: "Cancellation settled")
        let observation = service.$state.first(where: { $0 == .idle }).sink { _ in idle.fulfill() }
        defer { observation.cancel() }
        release.release()
        await fulfillment(of: [idle], timeout: 2)
        XCTAssertFalse(capture.manager.isActivityRunning)
        XCTAssertTrue(capture.harness.history.items.isEmpty)
    }
}

@MainActor
private struct BackgroundCapture {
    let harness: DependencyHarness
    let activity = FakeActivity()
    let manager: TranscriptionActivityManager

    init(liveActivitiesEnabled: Bool, transcript: String? = "Background words") throws {
        harness = try DependencyHarness()
        harness.applicationState = .background
        harness.settings.liveActivitiesEnabled = liveActivitiesEnabled
        harness.defaults.set(transcript, forKey: "simulatorValidationTranscript")
        let activity = self.activity
        manager = TranscriptionActivityManager(
            activitiesEnabled: { true }, activities: { [activity] }, request: { _ in activity },
            sleep: { _ in throw CancellationError() }
        )
    }
}
#endif
