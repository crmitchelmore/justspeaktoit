import Foundation
import SpeakCore
import XCTest

final class DesktopConfigurationCapacityTests: XCTestCase {
    func testAllPreferencesFitBothNativeEditors() throws {
        let header = try String(contentsOf: repositoryFile("Sources/DesktopConfigurationCapacity.h"), encoding: .utf8)
        let prefix = "#define JSTI_MAXIMUM_CONFIGURATION_FIELDS "
        let definition = try XCTUnwrap(header.split(whereSeparator: \.isNewline).first { $0.hasPrefix(prefix) })
        let capacity = try XCTUnwrap(Int(definition.dropFirst(prefix.count)))
        let count = DesktopConfiguration.fields.count
        let report = "Native settings: \(count)/\(capacity) fields, \(capacity - count) slots remaining"
        print(report)
        XCTAssertLessThanOrEqual(count, capacity, report)
    }
}
