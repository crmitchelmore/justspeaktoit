import SpeakCore
import XCTest

final class ObservedMicrophoneTests: XCTestCase {
    func testMismatchUsesEndpointIdentityNotSharedDeviceName() {
        let first = ObservedMicrophone(preferred: "a", observed: "a", name: "USB")
        let second = ObservedMicrophone(preferred: "a", observed: "b", name: "USB")
        XCTAssertFalse(first.mismatch)
        XCTAssertTrue(second.mismatch)
        XCTAssertNotEqual(first.caption, second.caption)
    }

    func testUnobservedDeviceDoesNotBorrowThePreferenceOrDeclareMismatch() {
        let unavailable = ObservedMicrophone(preferred: "private-id", observed: nil, name: nil)
        XCTAssertFalse(unavailable.mismatch)
        XCTAssertTrue(unavailable.caption.contains("route unknown"))
        XCTAssertFalse(unavailable.caption.contains("private-id"))
        XCTAssertFalse(ObservedMicrophone(preferred: nil, observed: "usb", name: "USB").mismatch)
    }
}
