import Foundation
import SpeakLinuxPlatform

extension LinuxIntegrationChecks {
    /// Each source on the isolated PipeWire server plays a different known tone.
    static func mixedCapture() throws {
        let lock = NSLock()
        var samples: [Int16] = []
        var failure: String?
        let capture = try LinuxMixedAudioCapture(
            microphone: try environment("JSTI_TEST_MICROPHONE"), sampleRate: 16_000, frameMilliseconds: 20,
            audio: { frame in lock.withLock { samples.append(contentsOf: frame) } },
            failure: { message in lock.withLock { failure = message } }
        )
        defer { capture.destroy() }
        try capture.start()
        Thread.sleep(forTimeInterval: 1.5)
        try capture.stop()
        try require(failure == nil, failure ?? "")
        try require(samples.count >= 16_000, "mixed capture returned only \(samples.count) samples")
        let window = samples.dropFirst(4_000).prefix(8_000)
        for frequency in [440.0, 880.0] {
            var real = 0.0
            var imaginary = 0.0
            for (index, sample) in window.enumerated() {
                let phase = 2 * Double.pi * frequency * Double(index) / 16_000
                real += Double(sample) * cos(phase)
                imaginary += Double(sample) * sin(phase)
            }
            let amplitude = 2 * hypot(real, imaginary) / Double(window.count)
            try require(amplitude > 1000, "missing \(frequency) Hz tone (amplitude \(amplitude))")
            print("Mixed capture: \(frequency) Hz amplitude \(Int(amplitude)).")
        }
    }
}
