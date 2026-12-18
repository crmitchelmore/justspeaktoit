import SpeakDesktopHost
import XCTest

final class DesktopSyncCadenceTests: XCTestCase {
    func testIdleHourSkipsSixPollsAndBoundsDetectionToThreeTicks() {
        var cadence = DesktopSyncCadence()
        var polls: [Int] = []
        for minute in stride(from: 0, to: 60, by: 5) {
            if let token = cadence.tick() {
                polls.append(minute)
                cadence.finish(token, unchanged: true)
            }
        }
        XCTAssertEqual(polls, [0, 5, 10, 25, 40, 55])
        XCTAssertTrue(cadence.activate())
        XCTAssertFalse(cadence.activate())
        XCTAssertNotNil(cadence.tick())
    }

    func testLocalRequestSupersedesInFlightIdleResultAndRemoteChangeRestoresPolling() throws {
        var cadence = DesktopSyncCadence()
        for _ in 0..<3 {
            let token = try XCTUnwrap(cadence.tick())
            cadence.finish(token, unchanged: true)
        }
        XCTAssertNil(cadence.tick())
        cadence.reset()
        for _ in 0..<3 {
            let token = try XCTUnwrap(cadence.tick())
            cadence.finish(token, unchanged: true)
        }
        XCTAssertNil(cadence.tick())
        XCTAssertNil(cadence.tick())
        let remote = try XCTUnwrap(cadence.tick())
        cadence.finish(remote, unchanged: false)
        let late = try XCTUnwrap(cadence.tick())
        cadence.reset()
        for _ in 0..<3 { cadence.finish(late, unchanged: true) }
        XCTAssertNotNil(cadence.tick())
    }
}
