import Foundation
import SpeakCore
import XCTest

final class KeyboardAudioPreferencesTests: XCTestCase {
    func testDefaults_MatchFiveMinuteWarmMicAndRawAudio() {
        let prefs = KeyboardAudioPreferences.default
        XCTAssertEqual(prefs.warmMicDuration, .fiveMinutes)
        XCTAssertEqual(prefs.warmMicDuration.timeInterval, 300)
        XCTAssertFalse(prefs.voiceIsolationEnabled)
        XCTAssertFalse(prefs.onDeviceFoundationCleanupEnabled)
    }

    func testCodableRoundTrip_PreservesAllFields() throws {
        let original = KeyboardAudioPreferences(
            warmMicDuration: .oneHour,
            voiceIsolationEnabled: true,
            onDeviceFoundationCleanupEnabled: true
        )
        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(KeyboardAudioPreferences.self, from: encoded)
        XCTAssertEqual(decoded, original)
        XCTAssertEqual(decoded.warmMicDuration.timeInterval, 3600)
    }

    func testAllDurations_HaveExpectedIntervals() {
        XCTAssertEqual(KeyboardWarmMicDuration.off.timeInterval, 0)
        XCTAssertEqual(KeyboardWarmMicDuration.fiveMinutes.timeInterval, 300)
        XCTAssertEqual(KeyboardWarmMicDuration.fifteenMinutes.timeInterval, 900)
        XCTAssertEqual(KeyboardWarmMicDuration.oneHour.timeInterval, 3600)
    }
}
