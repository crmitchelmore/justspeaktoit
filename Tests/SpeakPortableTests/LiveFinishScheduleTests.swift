import Foundation
import XCTest
@testable import SpeakCore

/// Reproduce a failure with the seed and first failing prefix printed by XCTest.
final class LiveFinishScheduleTests: XCTestCase {
    private enum Step: String, CaseIterable {
        case lastSend, deadline, cancelWaiter, restart
    }

    func testEveryFinishInterleavingIsBoundToItsOriginalSocketAndWaiters() async {
        // Factorial indexing gives each ordering exactly once, independently of Swift's RNG.
        for seed in 0..<24 {
            var choices = Step.allCases
            var index = seed
            var steps: [Step] = []
            while !choices.isEmpty {
                let choice = index % choices.count
                index /= choices.count
                steps.append(choices.remove(at: choice))
            }
            for revAI in [false, true] {
                await exercise(steps, seed: seed, revAI: revAI)
            }
        }
    }

    private func exercise(_ steps: [Step], seed: Int, revAI: Bool) async {
        let run = ScheduledClient(revAI: revAI)
        let old = run.start()
        old.keepCallbacksAfterCancel()
        run.client.sendAudio(CartesiaLiveFixture.frame(1))
        run.emit("Old.", on: old)
        let budget = run.clock.armed.count
        let done = expectation(description: "Both finish callers returned once: \(seed), Rev.ai: \(revAI)")
        done.expectedFulfillmentCount = 2
        done.assertForOverFulfill = true
        let waiters = run.finishTwice(done)
        defer { run.client.cancel() }
        guard await run.waitForRegistration(after: budget) else {
            waiters.forEach { $0.cancel() }
            return XCTFail("Finish registration stalled: seed \(seed), Rev.ai: \(revAI)")
        }
        var trace = "seed \(seed), Rev.ai: \(revAI): stop × 2"
        var replacement: CartesiaTestSocket?
        for step in steps {
            trace += " → \(step.rawValue)"
            switch step {
            case .lastSend: old.completeSend()
            case .deadline: run.clock.fire(budget)
            case .cancelWaiter: waiters[0].cancel()
            case .restart:
                replacement = run.start()
                run.emit("Stale.", on: old)
            }
            if let replacement {
                guard replacement.sent.isEmpty, replacement.cancels == 0,
                      run.log.transcripts == [.transcript("Old.", final: true)] else {
                    return XCTFail("Old work reached replacement: \(trace)")
                }
            }
        }
        await fulfillment(of: [done], timeout: 2)
        XCTAssertEqual(run.log.entries.filter { $0 == .finished("Old.") }.count, 2, trace)
        XCTAssertEqual(old.cancels, 1, trace)
        guard let replacement else { return XCTFail(trace) }
        run.client.sendAudio(CartesiaLiveFixture.frame(2))
        run.emit("New.", on: replacement)
        XCTAssertEqual(replacement.binary, [CartesiaLiveFixture.frame(2)], trace)
        XCTAssertEqual(run.log.transcripts.last, .transcript("New.", final: true), trace)
    }
}

private final class ScheduledClient: @unchecked Sendable {
    let factory = CartesiaSocketFactory()
    let clock = RevAIDeadlineRecord()
    let log = CartesiaEventLog()
    let client: any FinalizingStreamingTranscriptionClient
    let pendingCount: () -> Int
    let revAI: Bool
    var pending: Int { pendingCount() }

    init(revAI: Bool) {
        self.revAI = revAI
        let factory = factory, clock = clock
        if revAI {
            let provider = RevAILiveClient(
                accessToken: "synthetic", language: "en_GB", sampleRate: 16_000,
                makeConnection: { factory.make($0) }, schedule: { _ = clock.arm($0, $1) }
            )
            client = provider
            pendingCount = { provider.pendingFinishes }
        } else {
            let provider = CartesiaLiveClient(
                apiKey: "synthetic", model: "ink-2", sampleRate: 16_000, postStopFinalizeBudget: 3,
                makeConnection: { factory.make($0) }, schedule: { _ = clock.arm($0, $1) }
            )
            client = provider
            pendingCount = { provider.pendingFinishes }
        }
    }

    func finishTwice(_ done: XCTestExpectation) -> [Task<Void, Never>] {
        (0..<2).map { _ in
            Task {
                let text = await self.client.finishAndWait()
                self.log.finished(text)
                done.fulfill()
            }
        }
    }

    func waitForRegistration(after budget: Int) async -> Bool {
        let limit = ContinuousClock.now.advanced(by: .seconds(2))
        while pending != 2 || clock.armed.count <= budget {
            guard ContinuousClock.now < limit else { return false }
            await Task.yield()
        }
        return true
    }

    func start() -> CartesiaTestSocket {
        client.start(onTranscript: { [log] in log.transcript($0, final: $1) }, onError: { [log] in log.fail($0) })
        let socket = factory.sockets[factory.sockets.count - 1]
        socket.open()
        if revAI { socket.revAIConnected() }
        return socket
    }

    func emit(_ text: String, on socket: CartesiaTestSocket) {
        if revAI { socket.revAIFinal(text) } else { socket.turnEnd(text) }
    }
}
