import Foundation

@MainActor
protocol KeyboardPCMSource: AnyObject {
    var onStarted: ((Double) -> Void)? { get set }
    var onPCM: (([Int16], Double) -> Void)? { get set }
    var onError: (() -> Void)? { get set }
    var onStopped: (() -> Void)? { get set }
    func start(id: UUID, voiceIsolation: Bool)
    func stop()
    func cancel()
}

/// One physical microphone, separate recognizer runs. At an explicit split only
/// callbacks already received may contribute to the outgoing message. Buffer the
/// next frames locally while the first final and the host field settle.
@MainActor
final class KeyboardContinuationAudio {
    var onStarted: ((Double, Int) -> Void)?
    var onReady: (() -> Void)?
    var onPCM: (([Int16], Double) -> Void)?
    var onError: (() -> Void)?
    var onInterruption: (() -> Void)?
    var onStopped: (() -> Void)?

    private enum Phase { case idle, live, finalizing, waiting, preparing }
    private var phase = Phase.idle
    private let source: any KeyboardPCMSource
    private var sampleRate: Double?
    private var frames: [[Int16]] = []
    private var sampleCount = 0
    private var splitRequested = false
    private var expiry: Task<Void, Never>?
    private var captureID: UUID?

    init(source: any KeyboardPCMSource) {
        self.source = source
    }

    var waitingForNextRun: Bool { phase == .waiting }

    func continueAfterStop() {
        guard phase == .live, sampleRate != nil else { return }
        splitRequested = true
    }

    /// Ordinary Stop still waits for the last packet and closes the microphone.
    func stop() {
        guard phase == .live else { return }
        guard splitRequested else { source.stop(); return }
        splitRequested = false
        phase = .finalizing
        onStopped?()
    }

    /// The caller may now issue one new start. A lost host callback must
    /// never leave a microphone running indefinitely between messages.
    func holdForRestart(
        grace: Duration = .seconds(2), onExpiry: @escaping @MainActor () -> Void
    ) -> Bool {
        guard phase == .finalizing else { return false }
        phase = .waiting
        expiry = Task { [weak self] in
            try? await Task.sleep(for: grace)
            guard !Task.isCancelled, let self, self.waitingForNextRun else { return }
            self.interruptIfBuffering()
            onExpiry()
        }
        return true
    }

    /// Call before asynchronously preparing the recognizer. Refuse a late
    /// restart if the next message was interrupted or exceeded its budget.
    func prepare() -> Bool {
        guard waitingForNextRun else { return phase == .idle }
        expiry?.cancel()
        expiry = nil
        guard sampleRate != nil else { return false }
        phase = .preparing
        return true
    }

    func start(id: UUID, voiceIsolation: Bool) {
        if phase == .preparing, let rate = sampleRate {
            phase = .live
            begin(rate: rate)
            return
        }
        guard phase == .idle else { onInterruption?(); return }
        phase = .live
        captureID = id
        source.onStarted = { [weak self] rate in
            guard let self, self.captureID == id, self.phase == .live, self.sampleRate == nil else { return }
            guard (8_000...96_000).contains(rate) else { self.onError?(); return }
            self.sampleRate = rate
            self.begin(rate: rate)
        }
        source.onPCM = { [weak self] samples, rate in
            guard let self, self.captureID == id else { return }
            self.receive(samples, rate: rate)
        }
        source.onStopped = { [weak self] in
            guard let self, self.captureID == id, self.phase == .live else { return }
            self.onStopped?()
        }
        source.onError = { [weak self] in
            guard let self, self.captureID == id else { return }
            if self.phase == .live { self.onError?() } else { self.interruptIfBuffering() }
        }
        source.start(id: id, voiceIsolation: voiceIsolation)
    }

    private func begin(rate: Double) {
        guard let captureID else { return }
        let pending = frames
        let seconds = Int((Double(sampleCount) / rate).rounded(.up))
        clearFrames()
        onStarted?(rate, seconds)
        for frame in pending {
            guard self.captureID == captureID, phase == .live else { return }
            onPCM?(frame, rate)
        }
        if self.captureID == captureID, phase == .live { onReady?() }
    }

    private func receive(_ samples: [Int16], rate: Double) {
        guard let sampleRate else { return }
        if phase == .live {
            onPCM?(samples, rate)
            return
        }
        // Eight seconds at the preferred 16 kHz costs 256 KB. Bound the
        // number of retained allocations even for unusually small packets.
        guard rate == sampleRate, !samples.isEmpty, frames.count < 512,
              samples.count <= Int(sampleRate * 8) - sampleCount else {
            interruptIfBuffering()
            return
        }
        frames.append(samples)
        sampleCount += samples.count
    }

    /// Preserve the message already being finalized. Report the interrupted
    /// next message on admission, or immediately if its start is in progress.
    func interruptIfBuffering() {
        guard phase != .live, phase != .idle, sampleRate != nil else { return }
        close()
        if phase == .preparing { onInterruption?() }
    }

    func discardContinuation() {
        splitRequested = false
        guard phase != .live, phase != .idle else { return }
        let preparing = phase == .preparing
        cancel()
        if preparing { onInterruption?() }
    }

    func cancel() {
        expiry?.cancel()
        expiry = nil
        phase = .idle
        splitRequested = false
        close()
    }

    private func close() {
        sampleRate = nil
        clearFrames()
        guard captureID != nil else { return }
        captureID = nil
        source.cancel()
    }

    private func clearFrames() {
        frames.removeAll()
        sampleCount = 0
    }
}
