import Foundation
@testable import SpeakDesktopHost
import XCTest

final class DesktopMixedRecordingCaptureTests: XCTestCase {
    private final class Input: DesktopRecordingCapture {
        var context: DesktopCaptureContext?
        var stopped = false
        var destroyed = false
        var failsStart = false
        var failsStop = false

        func start() throws {
            if failsStart { throw CocoaError(.fileReadUnknown) }
        }

        func send(_ samples: [Int16]) {
            samples.withUnsafeBufferPointer {
                if let pointer = $0.baseAddress { context?.receive(pointer, count: $0.count) }
            }
        }

        func stop() throws {
            stopped = true
            if failsStop { throw CocoaError(.fileReadUnknown) }
        }
        func destroy() { destroyed = true }
    }

    func testMixedPCM_OverlapsClipsAndFlushesOneSidedTail() throws {
        let output = Samples()
        let mic = Input()
        let system = Input()
        let capture = try DesktopMixedRecordingCapture(
            output: DesktopCaptureContext(onPCM: { output.append($0, count: $1) }, onFailure: { XCTFail($0) }),
            sampleRate: 16_000, microphone: { mic.context = $0; return mic },
            system: { system.context = $0; return system }
        )
        try capture.start()
        mic.send([30_000, -30_000, 4, 9])
        system.send([12_000, -12_000, 11])
        try capture.stop()
        capture.destroy()
        XCTAssertEqual(output.values, [32767, -32768, 15, 9])
        XCTAssertTrue(mic.stopped && system.stopped && mic.destroyed && system.destroyed)
    }

    func testEndpointStopFailure_DrainsAudioForHistoryRecovery() throws {
        let output = Samples()
        let mic = Input()
        let system = Input()
        system.failsStop = true
        let capture = try DesktopMixedRecordingCapture(
            output: DesktopCaptureContext(onPCM: { output.append($0, count: $1) }, onFailure: { XCTFail($0) }),
            sampleRate: 16_000, microphone: { mic.context = $0; return mic }, system: { _ in system }
        )
        defer { capture.destroy() }
        try capture.start()
        mic.send([11, 12])
        XCTAssertThrowsError(try capture.stop())
        XCTAssertTrue(mic.stopped && system.stopped)
        XCTAssertEqual(output.values, [11, 12])
    }

    func testSystemStartupFailure_StopsMicrophone() throws {
        let mic = Input()
        let system = Input()
        system.failsStart = true
        let capture = try DesktopMixedRecordingCapture(
            output: DesktopCaptureContext(onPCM: { _, _ in }, onFailure: { XCTFail($0) }),
            sampleRate: 24_000, microphone: { _ in mic }, system: { _ in system }
        )
        defer { capture.destroy() }
        XCTAssertThrowsError(try capture.start())
        XCTAssertTrue(mic.stopped)
    }

    private final class Samples: @unchecked Sendable {
        private let lock = NSLock()
        private var storage = [Int16]()
        var values: [Int16] { lock.withLock { storage } }
        func append(_ pointer: UnsafePointer<Int16>, count: Int) {
            lock.withLock { storage.append(contentsOf: UnsafeBufferPointer(start: pointer, count: count)) }
        }
    }
}
