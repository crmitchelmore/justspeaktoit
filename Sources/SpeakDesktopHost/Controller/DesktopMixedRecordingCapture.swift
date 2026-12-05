import Foundation
import SpeakCore

/// Owns two native inputs delivering mono PCM16 at the same requested sample rate.
package final class DesktopMixedRecordingCapture: DesktopRecordingCapture {
    private let microphone: any DesktopRecordingCapture
    private let system: any DesktopRecordingCapture
    private let mixer: SystemAudioMixer
    private let output: DesktopCaptureContext

    package init(
        output: DesktopCaptureContext, sampleRate: Int,
        microphone makeMicrophone: (DesktopCaptureContext) throws -> any DesktopRecordingCapture,
        system makeSystem: (DesktopCaptureContext) throws -> any DesktopRecordingCapture
    ) throws {
        let mixer = SystemAudioMixer(source: .both, sampleRate: sampleRate)
        // Native writer threads may overlap. Preserve the mixer's drain order through delivery.
        let delivery = NSLock()
        func input(system: Bool) -> DesktopCaptureContext {
            DesktopCaptureContext(onPCM: { pointer, count in
                let samples = UnsafeBufferPointer(start: pointer, count: count).map { Float($0) / 32768 }
                delivery.withLock {
                    let ready = system ? mixer.pushSystem(samples) : mixer.pushMicrophone(samples)
                    Self.deliver(ready, to: output)
                }
            }, onFailure: { output.fail($0) })
        }
        let microphone = try makeMicrophone(input(system: false))
        do {
            system = try makeSystem(input(system: true))
        } catch {
            microphone.destroy()
            throw error
        }
        self.microphone = microphone
        self.mixer = mixer
        self.output = output
    }

    package func start() throws {
        mixer.reset()
        try microphone.start()
        do {
            try system.start()
        } catch {
            try? microphone.stop()
            throw error
        }
    }

    package func stop() throws {
        let microphoneResult = Result { try microphone.stop() }
        let systemResult = Result { try system.stop() }
        Self.deliver(mixer.flush(), to: output)
        try microphoneResult.get()
        try systemResult.get()
    }

    package func destroy() {
        microphone.destroy()
        system.destroy()
    }

    private static func deliver(_ samples: [Float], to output: DesktopCaptureContext) {
        guard !samples.isEmpty else { return }
        samples.map { Int16(clamping: Int($0 * 32768)) }.withUnsafeBufferPointer { buffer in
            if let base = buffer.baseAddress { output.receive(base, count: buffer.count) }
        }
    }
}
