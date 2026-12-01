import Foundation
import SpeakCore

package protocol LinuxRecordingInput {
    func start() throws
    func stop() throws
    func destroy()
}

extension LinuxAudioCapture: LinuxRecordingInput {}

/// Both Pulse streams deliver mono PCM16 at the requested rate. Serialize mixing and
/// delivery together so two writer threads cannot reverse consecutive output blocks.
package final class LinuxMixedAudioCapture: LinuxRecordingInput {
    private let microphone: LinuxAudioCapture
    private let system: LinuxAudioCapture
    private let mixer: SystemAudioMixer
    private let deliver: ([Float]) -> Void

    package init(
        microphone device: String, sampleRate: Int, frameMilliseconds: Int,
        audio: @escaping (UnsafeBufferPointer<Int16>) -> Void, failure: @escaping (String) -> Void
    ) throws {
        let mixer = SystemAudioMixer(source: .both, sampleRate: sampleRate)
        let delivery = NSLock()
        let deliver: ([Float]) -> Void = { samples in
            guard !samples.isEmpty else { return }
            samples.map { Int16(clamping: Int($0 * 32768)) }.withUnsafeBufferPointer(audio)
        }
        func receive(_ samples: UnsafeBufferPointer<Int16>, system: Bool) {
            let floats = samples.map { Float($0) / 32768 }
            delivery.withLock {
                deliver(system ? mixer.pushSystem(floats) : mixer.pushMicrophone(floats))
            }
        }
        self.mixer = mixer
        self.deliver = deliver
        microphone = try LinuxAudioCapture(
            device: device, sampleRate: sampleRate, frameMilliseconds: frameMilliseconds,
            audio: { receive($0, system: false) }, failure: failure
        )
        system = try LinuxAudioCapture(
            device: "@DEFAULT_MONITOR@", sampleRate: sampleRate, frameMilliseconds: frameMilliseconds,
            audio: { receive($0, system: true) }, failure: failure
        )
    }

    package func start() throws {
        mixer.reset()
        try microphone.start()
        do { try system.start() } catch {
            try? microphone.stop()
            mixer.reset()
            throw error
        }
    }

    package func stop() throws {
        let micResult = Result { try microphone.stop() }
        let systemResult = Result { try system.stop() }
        try micResult.get()
        try systemResult.get()
        deliver(mixer.flush())
    }

    package func destroy() {
        microphone.destroy()
        system.destroy()
    }
}
