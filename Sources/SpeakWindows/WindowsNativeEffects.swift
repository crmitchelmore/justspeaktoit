import Foundation
import SpeakCore
import SpeakDesktop
import SpeakDesktopHost
import SpeakWindowsPlatform
import CWindowsSupport

struct WindowsNativeEffects: WindowsControllerEffects {
    /// Deliberately not selected by Main. The caller must supply actual native
    /// qualification and permission evidence, not a saved setting.
    static func ownedDictationCapability(
        capability: DesktopPressCaptureCapability, permission: DesktopPressCapturePermission
    ) -> DesktopHostOwnedDictationCapability {
        DesktopHostOwnedDictationCapability(capability: capability, permission: permission) {
            DesktopOwnedCaptureWorker(factory: WindowsOwnedCaptureDriverFactory())
        }
    }

    func apiKey(name: String) throws -> String { try WindowsNative.apiKey(name: name) }

    func warmPostProcessingConnection() async throws {
        try await OpenRouterConnectionWarmer.warmUp()
    }

    func makeCapture(
        context: WindowsCaptureContext, deviceID: String, sampleRate: Int, frameMilliseconds: Int
    ) throws -> any WindowsRecordingCapture {
        func capture(_ input: WindowsCaptureContext, _ device: String) throws -> WindowsNativeCapture {
            try WindowsNativeCapture(
                context: input, deviceID: device, sampleRate: sampleRate, frameMilliseconds: frameMilliseconds
            )
        }
        guard deviceID.hasPrefix(desktopMixedInputPrefix) else { return try capture(context, deviceID) }
        let microphone = String(deviceID.dropFirst(desktopMixedInputPrefix.count))
        return try DesktopMixedRecordingCapture(
            output: context, sampleRate: sampleRate,
            microphone: { try capture($0, microphone) },
            system: { try capture($0, WindowsHostPlatform.defaultMonitorDeviceID) }
        )
    }

    func makeLiveClient(
        model: String, key: String, language: String?, azureEndpoint: String
    ) -> (any FinalizingStreamingTranscriptionClient)? {
        makeLiveClient(model: model, key: key, language: language, azureEndpoint: azureEndpoint, options: .init())
    }

    func makeLiveClient(
        model: String, key: String, language: String?, azureEndpoint: String, options: LiveClientOptions
    ) -> (any FinalizingStreamingTranscriptionClient)? {
        DesktopLiveTranscription.makeClient(
            model: model, apiKey: key, language: language, azureEndpoint: azureEndpoint, options: options,
            makeConnection: { WinHTTPStreamingConnection(request: $0) }
        )
    }

    func transcribe(
        _ request: WindowsTranscriptionRequest, with controller: WindowsAppController
    ) async throws -> TranscriptionResult {
        try await controller.transcribePreparedAudio(request)
    }

    func perform(_ job: WindowsOutputJob, text: String) -> DesktopTextOutputResult { job.performResult(text) }

    func captureInsertionTarget() async throws -> WindowsInsertionTarget? {
        try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try WindowsInsertionTarget.capture()
        }.value
    }

    /// Clipboard-only utterances read the foreground app without probing its field.
    /// An unreadable app identity keeps normal app settings rather than failing output.
    func captureUtteranceContext(
        requiresInsertionTarget: Bool
    ) async throws -> DesktopHostUtteranceContext<WindowsInsertionTarget> {
        try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let notice = "The current app could not be identified. Normal app settings apply."
            if requiresInsertionTarget {
                let target = try WindowsInsertionTarget.capture()
                let path = try? target.executablePathChecked()
                return DesktopHostUtteranceContext(
                    target: target, executablePath: path, profileNotice: path == nil ? notice : nil
                )
            }
            do {
                return try DesktopHostUtteranceContext<WindowsInsertionTarget>(
                    target: nil, executablePath: WindowsInsertionTarget.foregroundExecutablePath()
                )
            } catch {
                return DesktopHostUtteranceContext<WindowsInsertionTarget>(
                    target: nil, executablePath: nil, profileNotice: notice
                )
            }
        }.value
    }

    func writeSettings(_ data: Data, to url: URL) throws { try data.write(to: url, options: .atomic) }

    func prepareCaptureWhileIdle(
        deviceID: String, lifetimeMilliseconds: UInt32
    ) -> (any DesktopCapturePreparation)? {
        WindowsCapturePreparation(deviceID: deviceID, lifetimeMilliseconds: lifetimeMilliseconds)
    }

    func voiceCommandClipboardText() async throws -> String? {
        try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            var pointer: UnsafeMutablePointer<CChar>?
            var error = [CChar](repeating: 0, count: 256)
            let result = jsti_voice_command_clipboard_read(&pointer, &error, error.count)
            defer { jsti_voice_command_clipboard_free(pointer) }
            guard result >= 0 else { throw WindowsNativeError(message: String(cString: error)) }
            guard result == 0, let pointer else { return nil }
            return String(cString: pointer)
        }.value
    }
}

/// WASAPI capture. Owns the context its native callbacks borrow until destroy
/// has joined the capture worker.
final class WindowsNativeCapture: WindowsRecordingCapture {
    private let native: OpaquePointer
    private let callbacks: NativeCallbackContext<WindowsCaptureContext>

    init(context: WindowsCaptureContext, deviceID: String, sampleRate: Int, frameMilliseconds: Int) throws {
        let callbacks = NativeCallbackContext(context)
        do {
            native = try WindowsNative.createCapture(
                callbacks: callbacks.pointer, deviceID: deviceID, sampleRate: sampleRate,
                frameMilliseconds: frameMilliseconds
            )
        } catch {
            callbacks.release()
            throw error
        }
        self.callbacks = callbacks
    }

    func start() throws { try WindowsNative.checked { jsti_capture_start(native, $0, $1) } }

    func inputLookup() -> (@Sendable () -> (id: String, name: String?))? {
        guard let observed = jsti_capture_input_id(native) else { return nil }
        let identifier = String(cString: observed)
        return { (identifier, WindowsNative.microphoneName(for: identifier)) }
    }

    func stop() throws { try WindowsNative.checked { jsti_capture_stop(native, $0, $1) } }

    func destroy() {
        jsti_capture_destroy(native)
        callbacks.release()
    }
}
