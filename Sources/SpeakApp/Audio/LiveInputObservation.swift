import AudioToolbox
import AVFoundation
import CoreAudio

@MainActor
protocol LiveInputObservation: AnyObject {
    var runningInput: AVAudioEngine { get }
}

extension SharedClientLiveController: LiveInputObservation {}
extension AppleSpeechAnalyzerLiveController: LiveInputObservation {}
extension NativeOSXLiveTranscriber: LiveInputObservation {}
extension OpenAIRealtimeLiveController: LiveInputObservation {}
#if !APP_STORE
extension SherpaOnnxLiveController: LiveInputObservation {}
#endif

extension LiveInputObservation {
    /// An engine's selected device is meaningful only once it has rendered
    /// input. A default-device query can name a different microphone entirely.
    var renderedInputDevice: AudioDeviceID? {
        guard runningInput.isRunning, runningInput.inputNode.lastRenderTime != nil,
              let unit = runningInput.inputNode.audioUnit else { return nil }
        var device = AudioDeviceID()
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioUnitGetProperty(
            unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, &size
        )
        guard status == noErr, device != kAudioObjectUnknown else { return nil }
        return device
    }
}
