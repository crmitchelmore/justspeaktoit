import SpeakCore
import XCTest

final class KeyboardGestureControllerTests: XCTestCase {
    func testShortTapWithPreRoll_startsOnDownAndKeepsRecordingOnUp() {
        var machine = KeyboardMicGestureMachine()
        XCTAssertEqual(
            machine.touchDown(at: 10.0, isIdle: true, supportsPreRoll: true),
            .startCapture
        )
        XCTAssertEqual(
            machine.touchUp(at: 10.15, preferences: .default),
            .none
        )
    }

    func testHoldPastThresholdWithPreRoll_stopsOnReleaseForPushToTalk() {
        var machine = KeyboardMicGestureMachine()
        XCTAssertEqual(
            machine.touchDown(at: 10.0, isIdle: true, supportsPreRoll: true),
            .startCapture
        )
        XCTAssertEqual(
            machine.touchUp(at: 10.40, preferences: .default),
            .stopCapture
        )
    }

    func testHoldPastThreshold_whenPushToTalkDisabled_keepsRecording() {
        var machine = KeyboardMicGestureMachine()
        let prefs = KeyboardGesturePreferences(pushToTalkEnabled: false)
        _ = machine.touchDown(at: 10.0, isIdle: true, supportsPreRoll: true)
        XCTAssertEqual(machine.touchUp(at: 11.0, preferences: prefs), .none)
    }

    func testDragOffButton_cancelsPreArmedCaptureAndIgnoresRelease() {
        var machine = KeyboardMicGestureMachine()
        _ = machine.touchDown(at: 10.0, isIdle: true, supportsPreRoll: true)
        XCTAssertEqual(machine.dragMoved(distance: 20), .cancelPreArmedCapture)
        XCTAssertEqual(machine.touchUp(at: 10.5, preferences: .default), .none)
    }

    func testTapWhileAlreadyRecording_togglesStopOnRelease() {
        var machine = KeyboardMicGestureMachine()
        XCTAssertEqual(
            machine.touchDown(at: 10.0, isIdle: false, supportsPreRoll: true),
            .none
        )
        XCTAssertEqual(
            machine.touchUp(at: 10.1, preferences: .default),
            .toggleCapture
        )
    }
}
