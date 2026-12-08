import Foundation
import SpeakCore
import SpeakDesktop

extension DesktopHostController where Platform: DesktopNativeWindowPlatform {
    func presentProfileList(_ draft: DesktopHostVoiceProfileDraft) {
        showVoiceProfile(draft, phase: 7, status: "")
        do {
            for profile in try loadVoiceProfiles() {
                showVoiceProfile(draft, phase: 6, status: profile.id.uuidString, transcript: profile.name)
            }
        } catch {
            showVoiceProfile(draft, phase: -1, status: error.localizedDescription)
        }
    }

    func manageVoiceProfile(_ command: DesktopVoiceProfileCommand, draft: DesktopHostVoiceProfileDraft) throws {
        guard let id = UUID(uuidString: command.reference), let profile = try voiceProfiles.profile(id: id) else {
            draft.deletion = nil
            throw DesktopHostError(message: "Choose a saved voice profile.")
        }
        if command.operation == .inspectDeletion {
            draft.deletion = profile
            let summary = VoiceProfileDeletionCopy.confirmation(name: profile.name, remotes: profile.remoteBindings)
            showVoiceProfile(draft, phase: 8, status: summary, transcript: id.uuidString)
        } else {
            guard draft.deletion == profile else { throw DesktopHostError(message: "Review this profile again.") }
            draft.deletion = nil
            let requested = command.text == "remote"
            let result = try deleteVoiceProfile(id: id, alsoRequestRemoteDeletion: requested)
            presentProfileList(draft)
            showVoiceProfile(draft, status: VoiceProfileDeletionCopy.notice(for: result))
        }
    }
}
