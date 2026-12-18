import Foundation
import CLinuxSupport
import SpeakDesktop
import SpeakDesktopHost
import SpeakLinuxPlatform

extension LinuxHostPlatform {
    package static var migrationRestorer: DesktopHostMigrationRestorer? {
        .init(reader: .init { try LinuxMigrationArchive.read($0) }, digests: LinuxSHA256Hasher.provider,
              confirm: { token, text, offersReplace in
            guard jsti_window_confirm_migration_restore(token, text, offersReplace ? 1 : 0) == 0 else {
                throw DesktopHostError(message: "The native backup restore preview is unavailable.")
            }
        })
    }
}

/// Queue admission only. Archive reading, apply and rollback keep their shared
/// owned workers, so Cancel and window shutdown never wait on the settings queue.
func linuxMigrationEvent(
    _ event: DesktopNativeWindowEvent, value: String, slot: Int, holder: LinuxEventContext
) -> Bool {
    let controller = holder.controller
    switch event {
    case .migrationInspect:
        holder.enqueueSettings {
            await controller.beginMigrationInspection(URL(fileURLWithPath: value), verifySavedBackup: slot == 1)
        }
    case .migrationExport:
        holder.enqueueSettings {
            await controller.beginMigrationExport(URL(fileURLWithPath: value), nativeFlags: slot) { destination in
                guard jsti_window_offer_migration_verification(destination.path) == 0 else {
                    throw DesktopHostError(message: "The backup verification prompt is unavailable.")
                }
            }
        }
    case .migrationRestore:
        holder.enqueueSettings {
            await controller.beginMigrationRestore(URL(fileURLWithPath: value), nativeFlags: slot)
        }
    case .migrationRestoreResponse:
        holder.enqueueSettings { await controller.answerMigrationRestore(value, choice: slot) }
    default: return false
    }
    return true
}
