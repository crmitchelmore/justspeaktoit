#if os(macOS)
import XCTest

@testable import SpeakHotKeys

/// Raw press edges let the host warm capture before a gesture is known. They
/// must arrive in order, ahead of the gesture for the same edge, and must not
/// change which gestures fire.
@MainActor
final class GesturePressEdgeTests: XCTestCase {
    private let configuration = HotKeyConfiguration(holdThreshold: 0.02, doubleTapWindow: 0.05)

    func testPress_reportsDownBeforeTheHoldStarts() async {
        let log = EdgeLog()
        let detector = makeDetector(log: log)

        detector.keyDown(source: "test")
        XCTAssertEqual(log.entries, ["pressed"])
        await log.waitFor("holdStart", in: self)
        detector.keyUp(source: "test")

        XCTAssertEqual(log.entries, ["pressed", "holdStart", "released", "holdEnd"])
    }

    func testDoubleTap_reportsTheSecondUpBeforeTheDoubleTap() {
        let log = EdgeLog()
        let detector = makeDetector(log: log)

        detector.keyDown(source: "test")
        detector.keyUp(source: "test")
        detector.keyDown(source: "test")
        detector.keyUp(source: "test")

        XCTAssertEqual(log.entries, ["pressed", "released", "pressed", "released", "doubleTap"])
    }

    func testRepeatedKeyDown_reportsOneDown() {
        let log = EdgeLog()
        let detector = makeDetector(log: log)

        detector.keyDown(source: "test")
        detector.keyDown(source: "test")
        detector.keyUp(source: "test")
        detector.keyUp(source: "test")

        XCTAssertEqual(log.entries, ["pressed", "released"])
    }

    func testReset_reportsAResetEdgeBeforeTheBalancedHoldEnd() async {
        let log = EdgeLog()
        let detector = makeDetector(log: log)

        detector.keyDown(source: "test")
        await log.waitFor("holdStart", in: self)
        detector.reset()

        XCTAssertEqual(log.entries, ["pressed", "holdStart", "reset", "holdEnd"])
    }

    func testDownEdge_carriesAMonotonicTime() {
        var received: [HotKeyPressEvent] = []
        let detector = GestureDetector(configuration: configuration)
        detector.onPress = { received.append($0) }
        let before = ProcessInfo.processInfo.systemUptime

        detector.keyDown(source: "carbon")
        detector.keyUp(source: "carbon")

        XCTAssertEqual(received.map(\.phase), [.pressed, .released])
        XCTAssertEqual(received.first?.source, "carbon")
        XCTAssertGreaterThanOrEqual(received.first?.uptime ?? 0, before)
        XCTAssertGreaterThanOrEqual(received.last?.uptime ?? 0, received.first?.uptime ?? .infinity)
    }

    func testEngine_deliversPressEdgesUntilUnregistered() {
        let engine = HotKeyEngine(configuration: configuration)
        var phases: [HotKeyPressPhase] = []
        let token = engine.registerPress { phases.append($0.phase) }

        engine.gestureDetector.keyDown(source: "test")
        engine.gestureDetector.keyUp(source: "test")
        engine.unregister(token)
        engine.gestureDetector.keyDown(source: "test")

        XCTAssertEqual(phases, [.pressed, .released])
        engine.stop()
    }

    func testAdditionalHotKey_usesTheExistingHoldAndReleaseGestures() async {
        let engine = HotKeyEngine(configuration: configuration)
        let log = EdgeLog()
        engine.register(gesture: .holdStart) { log.record("holdStart") }
        engine.register(gesture: .holdEnd) { log.record("holdEnd") }
        engine.registerPress { log.record($0.phase.rawValue) }

        engine.receiveKeyDown(source: "additional", label: "additional")
        await log.waitFor("holdStart", in: self)
        engine.receiveKeyUp(source: "additional", label: "additional")

        XCTAssertEqual(log.entries, ["pressed", "holdStart", "released", "holdEnd"])
        XCTAssertFalse(engine.isKeyDown)
        engine.stop()
    }

    func testAdditionalAndPrimaryHotKeys_shareDoubleTapDetection() {
        let engine = HotKeyEngine(configuration: configuration)
        var doubleTaps = 0
        engine.register(gesture: .doubleTap) { doubleTaps += 1 }

        engine.receiveKeyDown(source: "additional", label: "additional")
        engine.receiveKeyUp(source: "additional", label: "additional")
        engine.receiveKeyDown(source: "carbon", label: "carbon")
        engine.receiveKeyUp(source: "carbon", label: "carbon")

        XCTAssertEqual(doubleTaps, 1)
        engine.stop()
    }

    func testAdditionalHotKey_usesTheExistingSingleTapGesture() async {
        let engine = HotKeyEngine(configuration: configuration)
        let log = EdgeLog()
        engine.register(gesture: .singleTap) { log.record("singleTap") }

        engine.receiveKeyDown(source: "additional", label: "additional")
        engine.receiveKeyUp(source: "additional", label: "additional")
        await log.waitFor("singleTap", in: self)

        XCTAssertEqual(log.entries, ["singleTap"])
        engine.stop()
    }

    func testOverlappingHotKeys_holdUntilBothRelease() {
        let engine = HotKeyEngine(configuration: configuration)
        var phases: [HotKeyPressPhase] = []
        engine.registerPress { phases.append($0.phase) }

        engine.receiveKeyDown(source: "carbon", label: "carbon")
        engine.receiveKeyDown(source: "additional", label: "additional")
        engine.receiveKeyUp(source: "carbon", label: "carbon")
        XCTAssertTrue(engine.isKeyDown)
        XCTAssertEqual(phases, [.pressed])
        engine.receiveKeyUp(source: "additional", label: "additional")
        XCTAssertFalse(engine.isKeyDown)
        XCTAssertEqual(phases, [.pressed, .released])
        engine.stop()
    }

    func testInputDisconnect_endsHoldWithoutFiringATap() async {
        let engine = HotKeyEngine(configuration: configuration)
        let log = EdgeLog()
        engine.register(gesture: .holdStart) { log.record("holdStart") }
        engine.register(gesture: .holdEnd) { log.record("holdEnd") }
        engine.register(gesture: .singleTap) { log.record("singleTap") }

        engine.receiveKeyDown(source: "additional", label: "additional")
        await log.waitFor("holdStart", in: self)
        engine.cancelSource("additional")
        engine.receiveKeyUp(source: "additional", label: "additional")

        XCTAssertEqual(log.entries, ["holdStart", "holdEnd"])
        XCTAssertFalse(engine.isKeyDown)
        engine.stop()
    }

    func testInputDisconnect_doesNotReleaseAnotherHeldShortcut() {
        let engine = HotKeyEngine(configuration: configuration)
        engine.receiveKeyDown(source: "additional", label: "additional")
        engine.receiveKeyDown(source: "fn", label: "fn")
        engine.cancelSource("additional")
        XCTAssertTrue(engine.isKeyDown)
        engine.receiveKeyUp(source: "fn", label: "fn")
        XCTAssertFalse(engine.isKeyDown)
        engine.stop()
    }

    func testEngineStop_balancesReleaseAndForgetsSources() async {
        let engine = HotKeyEngine(configuration: configuration)
        let log = EdgeLog()
        engine.register(gesture: .holdStart) { log.record("holdStart") }
        engine.register(gesture: .holdEnd) { log.record("holdEnd") }
        engine.receiveKeyDown(source: "additional", label: "additional")
        await log.waitFor("holdStart", in: self)

        engine.stop()
        XCTAssertFalse(engine.isKeyDown)
        XCTAssertEqual(log.entries, ["holdStart", "holdEnd"])
        engine.receiveKeyDown(source: "additional", label: "additional")
        XCTAssertTrue(engine.isKeyDown)
        engine.stop()
    }

    func testMultipleCarbonBindings_registerIndependentlyAndIgnoreDuplicates() {
        let engine = HotKeyEngine(configuration: configuration)
        defer { engine.stop() }
        let keys: [HotKey] = [64, 79, 80].map {
            .custom(keyCode: $0, modifiers: [.control, .option, .shift, .command])
        }

        engine.start(for: keys + keys)

        XCTAssertTrue(engine.isMonitoring)
        XCTAssertEqual(engine.activeHotKey, keys.first)
        XCTAssertEqual(engine.failedHotKeys, [])
    }

    private func makeDetector(log: EdgeLog) -> GestureDetector {
        let detector = GestureDetector(configuration: configuration)
        detector.onGesture = { log.record($0.gesture.rawValue) }
        detector.onPress = { log.record($0.phase.rawValue) }
        return detector
    }
}

@MainActor
private final class EdgeLog {
    private(set) var entries: [String] = []
    private var waiting: (name: String, expectation: XCTestExpectation)?

    func record(_ entry: String) {
        entries.append(entry)
        if let waiting, waiting.name == entry {
            waiting.expectation.fulfill()
            self.waiting = nil
        }
    }

    func waitFor(_ entry: String, in testCase: XCTestCase) async {
        guard !entries.contains(entry) else { return }
        let expectation = testCase.expectation(description: entry)
        waiting = (entry, expectation)
        await testCase.fulfillment(of: [expectation], timeout: 1)
    }
}
#endif
