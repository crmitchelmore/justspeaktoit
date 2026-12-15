#if os(iOS)
import Foundation
import SpeakCore
import XCTest

@testable import SpeakiOSLib

final class AppGroupConfigurationTests: XCTestCase {
    func testSharedStateUsesEntitledAppGroup() throws {
        let entitledGroups = try appGroups(inResourceNamed: "SpeakiOS")

        XCTAssertEqual(ReleaseTrain.stable.iosAppGroup, "group.com.justspeaktoit.ios")
        XCTAssertEqual(ReleaseTrain.alpha.iosAppGroup, "group.com.justspeaktoit.ios.alpha")
        XCTAssertEqual(SharedTranscriptionState.appGroupIdentifier, ReleaseTrain.current.iosAppGroup)
        XCTAssertEqual(entitledGroups, [SharedTranscriptionState.appGroupIdentifier])
    }

    func testWidgetUsesSameEntitledAppGroup() throws {
        let entitledGroups = try appGroups(inResourceNamed: "JustSpeakToItWidgetExtension")

        XCTAssertEqual(entitledGroups, [SharedTranscriptionState.appGroupIdentifier])
    }

    #if IOS_KEYBOARD_FEATURE
    func testKeyboardUsesSameEntitledAppGroup() throws {
        let entitledGroups = try appGroups(inResourceNamed: "JustSpeakKeyboard")

        XCTAssertEqual(KeyboardHandoffStore.appGroupIdentifier, SharedTranscriptionState.appGroupIdentifier)
        XCTAssertEqual(entitledGroups, [KeyboardHandoffStore.appGroupIdentifier])
    }
    #endif

    private func appGroups(inResourceNamed resourceName: String) throws -> [String] {
        let entitlementsURL = try XCTUnwrap(
            Bundle(for: Self.self).url(forResource: resourceName, withExtension: "entitlements")
        )
        let data = try Data(contentsOf: entitlementsURL)
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        )
        let entitledGroups = try XCTUnwrap(
            plist["com.apple.security.application-groups"] as? [String]
        )

        return entitledGroups
    }
}
#endif
