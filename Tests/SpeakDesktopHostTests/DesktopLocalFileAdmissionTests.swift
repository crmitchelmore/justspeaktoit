import SpeakCore
import SpeakDesktop
import XCTest
@testable import SpeakDesktopHost

final class DesktopLocalFileAdmissionTests: XCTestCase {
    func testEveryFileMustReleaseBeforeLiveCanStart() throws {
        let admission = DesktopLocalFileAdmission()
        try admission.beginFile()
        try admission.beginFile()
        XCTAssertThrowsError(try admission.beginLive())
        admission.endFile()
        XCTAssertThrowsError(try admission.requireLiveAvailable()) {
            XCTAssertEqual(($0 as? AutomationError)?.code, .transcriptionFailed)
        }
        admission.endFile()
        XCTAssertNoThrow(try admission.beginLive())
    }

    func testStartingAndActiveLiveClientsProtectTheRuntimeUntilTheySettle() throws {
        let admission = DesktopLocalFileAdmission()
        let opening = try admission.beginLive()
        XCTAssertThrowsError(try admission.beginFile()) {
            XCTAssertEqual(($0 as? AutomationError)?.code, .transcriptionFailed)
        }
        let session = DesktopLiveSession(client: RecordingLiveClient())
        opening.session = session
        opening.preparing = false
        XCTAssertThrowsError(try admission.beginFile())
        session.start()
        XCTAssertThrowsError(try admission.beginFile())
        _ = session.cancel()
        try admission.beginFile()
        admission.endFile()
    }

    func testFailedLivePreparationReleasesItsReservation() throws {
        let admission = DesktopLocalFileAdmission()
        let opening = try admission.beginLive()
        opening.preparing = false
        try admission.beginFile()
        admission.endFile()
    }
}
