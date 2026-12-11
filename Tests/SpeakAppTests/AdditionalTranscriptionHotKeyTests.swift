import SpeakCore
import SpeakHotKeys
import XCTest

@testable import SpeakApp

@MainActor
final class AdditionalTranscriptionHotKeyTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite: String!
    private let primary = HotKey.custom(keyCode: 10, modifiers: [])
    private let additional = HotKey.hid(usage: 0x72, modifiers: [.command, .shift])

    override func setUp() {
        super.setUp()
        suite = "AdditionalTranscriptionHotKeyTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        defaults = nil
        super.tearDown()
    }

    func testAddingAndRemoving_preservesThePrimaryAndPersists() {
        let settings = AppSettings(defaults: defaults)
        settings.chooseGlobalHotKey(primary)
        XCTAssertNil(settings.setAdditionalTranscriptionHotKey(additional))

        let restored = AppSettings(defaults: defaults)
        XCTAssertEqual(restored.selectedHotKey, primary)
        XCTAssertEqual(restored.globalHotKeys, [primary, additional])
        restored.removeAdditionalTranscriptionHotKey(additional)
        XCTAssertEqual(AppSettings(defaults: defaults).globalHotKeys, [primary])
    }

    func testMultipleAdditionalBindings_haveNoFixedCountLimit() {
        let settings = AppSettings(defaults: defaults)
        settings.chooseGlobalHotKey(primary)
        for code: UInt16 in 0..<40 {
            let hotKey = HotKey.custom(keyCode: code, modifiers: [.command, .control])
            XCTAssertNil(settings.setAdditionalTranscriptionHotKey(hotKey))
        }
        XCTAssertEqual(AppSettings(defaults: defaults).additionalTranscriptionHotKeys.count, 40)
        XCTAssertEqual(settings.selectedHotKey, primary)
    }

    func testDuplicateAndUnsupportedBindings_areRejectedWithoutChangingSettings() {
        let settings = AppSettings(defaults: defaults)
        settings.chooseGlobalHotKey(primary)
        XCTAssertNotNil(settings.setAdditionalTranscriptionHotKey(primary))
        XCTAssertNotNil(settings.setAdditionalTranscriptionHotKey(.custom(keyCode: 0, modifiers: [])))
        XCTAssertNil(settings.setAdditionalTranscriptionHotKey(additional))
        XCTAssertNotNil(settings.setAdditionalTranscriptionHotKey(additional))
        XCTAssertEqual(settings.additionalTranscriptionHotKeys, [additional])
    }

    func testEditingAnAdditionalBinding_preservesOrderAndPrimary() {
        let settings = AppSettings(defaults: defaults)
        settings.chooseGlobalHotKey(primary)
        XCTAssertNil(settings.setAdditionalTranscriptionHotKey(additional))
        XCTAssertNil(settings.setAdditionalTranscriptionHotKey(.fnKey))
        let replacement = HotKey.custom(keyCode: 64, modifiers: .option)

        XCTAssertNil(settings.setAdditionalTranscriptionHotKey(replacement, replacing: additional))
        XCTAssertEqual(settings.additionalTranscriptionHotKeys, [replacement, .fnKey])
        XCTAssertEqual(settings.selectedHotKey, primary)
    }

    func testAlphaAdditionalBinding_doesNotEnableAnUnchosenPrimary() {
        let settings = AppSettings(defaults: defaults)
        XCTAssertEqual(settings.globalHotKeys(for: .alpha), [])
        XCTAssertNil(settings.setAdditionalTranscriptionHotKey(additional))

        XCTAssertEqual(settings.globalHotKeys(for: .alpha), [additional])
        XCTAssertEqual(settings.selectedHotKey, .fnKey)
        settings.removeAdditionalTranscriptionHotKey(additional)
        XCTAssertFalse(settings.isGlobalHotKeyConfigured(for: .alpha))
    }

    func testStoredDuplicatesAndUnsupportedBindings_areNotArmed() throws {
        defaults.set(try JSONEncoder().encode([
            additional, additional, .custom(keyCode: 0, modifiers: [])
        ]), forKey: ApplicationPreferenceKey.additionalTranscriptionHotKeys.rawValue)
        XCTAssertEqual(AppSettings(defaults: defaults).additionalTranscriptionHotKeys, [additional])
    }

    func testAlphaUnchosenPrimary_cannotDuplicateAnAdditionalFnBinding() {
        let settings = AppSettings(defaults: defaults)
        settings.additionalTranscriptionHotKeys = [.fnKey]

        XCTAssertEqual(settings.globalHotKeys(for: .alpha), [.fnKey])
        XCTAssertNotNil(settings.primaryTranscriptionHotKeyValidation(.fnKey))
        XCTAssertNil(settings.primaryTranscriptionHotKeyValidation(primary))
        XCTAssertEqual(settings.additionalTranscriptionHotKeys, [.fnKey])
    }

    func testActionShortcutConflicts_areReportedBeforeSaving() {
        let shortcuts = ShortcutManager(
            permissionsManager: PermissionsManager(statusProvider: { _ in .granted }),
            defaults: defaults
        )
        shortcuts.setBinding(KeyBinding(keyCode: 64, modifiers: [.command, .option]), for: .showHistory)
        let hotKey = HotKey.custom(keyCode: 64, modifiers: [.command, .option])
        XCTAssertNotNil(shortcuts.transcriptionHotKeyConflict(hotKey))
        shortcuts.setEnabled(false, for: .showHistory)
        XCTAssertNil(shortcuts.transcriptionHotKeyConflict(hotKey))
    }

    func testOverlappingHotKeyRecorders_resumeOnlyAfterBothStop() {
        let monitoring = HotKeyManagerMonitorSpy()
        let manager = makeManager(monitoring: monitoring)
        defer { manager.stopMonitoring() }
        manager.startMonitoring(requestPermission: false)
        manager.pauseForHotKeyRecording()
        manager.pauseForHotKeyRecording()
        XCTAssertEqual(monitoring.liveLocalMonitors, 0)

        manager.resumeAfterHotKeyRecording()
        XCTAssertEqual(monitoring.liveLocalMonitors, 0)
        manager.resumeAfterHotKeyRecording()
        XCTAssertEqual(monitoring.liveLocalMonitors, 1)
    }

    func testHotKeyRecorders_doNotStartPreviouslyStoppedMonitoring() {
        let monitoring = HotKeyManagerMonitorSpy()
        let manager = makeManager(monitoring: monitoring)
        defer { manager.stopMonitoring() }
        manager.pauseForHotKeyRecording()
        manager.pauseForHotKeyRecording()
        manager.resumeAfterHotKeyRecording()
        manager.resumeAfterHotKeyRecording()
        manager.resumeAfterHotKeyRecording()

        XCTAssertEqual(monitoring.liveLocalMonitors, 0)
    }

    func testEngineStopping_refreshesTheMonitoringStatus() async throws {
        let monitoring = HotKeyManagerMonitorSpy()
        let settings = AppSettings(defaults: defaults)
        settings.chooseGlobalHotKey(.custom(keyCode: 80, modifiers: [.control, .option]))
        let manager = HotKeyManager(
            permissionsManager: PermissionsManager(statusProvider: { _ in .granted }),
            appSettings: settings, eventMonitoring: monitoring
        )
        defer { manager.stopMonitoring() }
        manager.startMonitoring(requestPermission: false)
        XCTAssertEqual(manager.monitoringState, .active)

        manager.engine.stop()
        try await Task.sleep(for: .milliseconds(20))

        XCTAssertEqual(manager.monitoringState, .registrationFailed)
    }

    func testRuntimeRefresh_keepsIntentionallyStoppedMonitoringStopped() {
        let monitoring = HotKeyManagerMonitorSpy()
        let manager = makeManager(monitoring: monitoring)
        manager.restartWithCurrentHotKey()

        XCTAssertEqual(manager.monitoringState, .stopped)
        XCTAssertEqual(monitoring.liveLocalMonitors, 0)
        XCTAssertFalse(manager.engine.isMonitoring)
    }

    private func makeManager(monitoring: HotKeyManagerMonitorSpy) -> HotKeyManager {
        let settings = AppSettings(defaults: defaults)
        // Avoid registering native hotkeys while checking recorder pause ownership.
        settings.chooseGlobalHotKey(.custom(keyCode: 0, modifiers: []))
        return HotKeyManager(
            permissionsManager: PermissionsManager(statusProvider: { _ in .granted }),
            appSettings: settings,
            eventMonitoring: monitoring
        )
    }
}
