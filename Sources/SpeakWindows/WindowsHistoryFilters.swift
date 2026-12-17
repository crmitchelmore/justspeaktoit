import Foundation
import CWindowsSupport
import SpeakDesktop
import SpeakDesktopHost

/// History filters, deletion, recordings folder, cleanup and migration
/// events, in settings order. False for others.
func windowsHistoryManagementEvent(
    _ event: DesktopNativeWindowEvent, value: String, index: Int, holder: WindowsEventContext
) -> Bool {
    let controller = holder.controller
    switch event {
    case .historyFilters: holder.submitHistoryPlayback(.filter(value))
    case .historyDelete:
        holder.enqueueSettings { await controller.beginHistoryDeletion(value, deleteAudio: index == 1) }
    case .recordingsFolder: Task { await controller.revealRecordingsDirectory() }
    case .audioCleanup: holder.enqueueSettings { await controller.beginAudioCleanupConfirmation() }
    case .audioCleanupResponse:
        holder.enqueueSettings { await controller.answerAudioCleanup(value, delete: index == 1) }
    case .migrationExport:
        let url = URL(fileURLWithPath: value)
        holder.enqueueSettings { await controller.beginMigrationExport(url, nativeFlags: index) }
    case .migrationInspect:
        holder.enqueueSettings { await controller.beginMigrationInspection(URL(fileURLWithPath: value)) }
    case .migrationRestore:
        let url = URL(fileURLWithPath: value)
        holder.enqueueSettings { await controller.beginMigrationRestore(url, nativeFlags: index) }
    case .migrationRestoreResponse:
        holder.enqueueSettings { await controller.answerMigrationRestore(value, choice: index) }
    default: return false
    }
    return true
}

func windowsCloudSharingEvent(
    _ event: DesktopNativeWindowEvent, value: String, index: Int, holder: WindowsEventContext
) -> Bool {
    let controller = holder.controller
    switch event {
    case .cloudConsentResponse:
        holder.enqueueSettings { await controller.answerCloudSharing(value, allow: index == 1) }
    case .cloudSharingWithdraw:
        holder.enqueueSettings { await controller.withdrawCloudSharing(providerID: value) }
    default: return false
    }
    return true
}
