#if os(macOS)
import XCTest

@testable import SpeakHotKeys

final class ExtendedHotKeyStateTests: XCTestCase {
    private var state = ExtendedHotKeyState()

    func testExtendedFunctionKeys_areConfigurableWithoutDeviceIdentity() {
        for usage: UInt32 in 0x70...0x73 {
            let event = send(usage)
            XCTAssertEqual(event?.hotKey, .hid(usage: usage, modifiers: []))
            XCTAssertEqual(event?.phase, .pressed)
            XCTAssertNil(send(usage))
            XCTAssertEqual(send(usage, down: false)?.phase, .released)
        }
    }

    func testModifierChord_balancesReleaseAfterModifiersChange() {
        _ = send(0xE3)
        _ = send(0xE1)
        let pressed = send(0x72)
        _ = send(0xE3, down: false)
        _ = send(0xE1, down: false)
        let released = send(0x72, down: false)
        XCTAssertEqual(pressed?.hotKey, .hid(usage: 0x72, modifiers: [.command, .shift]))
        XCTAssertEqual(released?.hotKey, pressed?.hotKey)
        XCTAssertEqual(released?.source, pressed?.source)
    }

    func testModifiersCanComeFromAnotherKeyboard_andEitherSide() {
        _ = send(0xE7, device: 2)
        _ = send(0xE5, device: 2)
        XCTAssertEqual(send(0x72, device: 1)?.hotKey, .hid(usage: 0x72, modifiers: [.command, .shift]))
    }

    func testSimultaneousKeyboards_haveIndependentReleaseIdentities() {
        let first = send(0x72, device: 1)
        let second = send(0x72, device: 2)
        XCTAssertEqual(first?.hotKey, second?.hotKey)
        XCTAssertNotEqual(first?.source, second?.source)
        XCTAssertEqual(state.remove(device: 1).first?.source, first?.source)
        XCTAssertEqual(send(0x72, down: false, device: 2)?.source, second?.source)
    }

    func testDisconnect_cancelsHeldKeysAndForgetsModifiers() {
        _ = send(0xE3)
        _ = send(0x72)
        let cancelled = state.remove(device: 1)
        XCTAssertEqual(cancelled.count, 1)
        XCTAssertEqual(cancelled.first?.phase, .reset)
        XCTAssertNil(send(0x72, down: false))
        XCTAssertEqual(send(0x72)?.hotKey, .hid(usage: 0x72, modifiers: []))
    }

    func testOrdinaryKeysAndUnmatchedReleases_areIgnored() {
        XCTAssertNil(send(0x04))
        XCTAssertNil(send(0x72, down: false))
    }

    func testExtendedBinding_roundTripsThroughPreferences() throws {
        let binding = HotKey.hid(usage: 0x72, modifiers: [.command, .shift])
        XCTAssertEqual(try JSONDecoder().decode(HotKey.self, from: JSONEncoder().encode(binding)), binding)
        XCTAssertEqual(binding.displayString, "⇧⌘F23")
        XCTAssertTrue(binding.isSupportedForGlobalMonitoring)
        XCTAssertFalse(HotKey.hid(usage: 0x04, modifiers: []).isSupportedForGlobalMonitoring)
    }

    private func send(_ usage: UInt32, down: Bool = true, device: UInt32 = 1) -> ExtendedHotKeyState.Event? {
        state.receive(device: device, usage: usage, isDown: down)
    }
}
#endif
