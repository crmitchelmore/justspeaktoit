#if canImport(CWindowsSupport)
import CWindowsSupport
#else
import CLinuxSupport
#endif
import Foundation
import SpeakCore
import SpeakDesktopHost

package enum DesktopNativeAudioImport {
    package static func inspect(_ file: URL) -> AudioImportPreview {
        var duration = 0.0
        var channels: Int32 = 0
        let decoded = jsti_audio_inspect(file.path, &duration, &channels) == 0
        return AudioImportPreview(duration: duration, channels: Int(channels), decodable: decoded)
    }

    package static func present(id: UUID, message: String) throws {
        guard jsti_window_confirm_audio_import(id.uuidString, message) == 0 else {
            throw DesktopHostError(message: "Could not show the audio import preview. Nothing was sent.")
        }
    }
}
