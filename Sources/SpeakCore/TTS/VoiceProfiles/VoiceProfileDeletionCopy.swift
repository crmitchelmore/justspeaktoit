import Foundation

/// Shared wording for deleting a voice profile and offering to delete its remote clones.
public enum VoiceProfileDeletionCopy {
    /// Native editors look for this line before offering a remote-deletion choice.
    public static let remoteOfferMarker = "Also delete remote clones?"

    public static func confirmation(name: String, remotes: [VoiceProfileRemoteBinding]) -> String {
        var summary = "Delete “\(name)” and its local reference clips, embeddings and bindings?"
        guard !remotes.isEmpty else { return summary }
        summary += "\nRemote cloud clones linked to this profile:"
        for remote in remotes {
            summary += "\n\(remote.providerDisplayName): \(remote.remoteVoiceID)"
        }
        summary += "\n\(remoteOfferMarker)"
        summary += "\nRequesting remote deletion only remembers it on this device."
        summary += " You can instead delete only the copy on this device, or keep the profile."
        summary += " Providers are not contacted until cloud clone deletion is available."
        return summary
    }

    public static func notice(for result: VoiceProfileStore.DeletionResult) -> String {
        if result.remoteDeletionRequested {
            return "Deleted “\(result.deletedProfileName)” from this device. "
                + "A request to delete its remote clones was saved. "
                + "Providers are not contacted until cloud clone deletion is available."
        }
        if !result.remoteBindings.isEmpty {
            return "Deleted “\(result.deletedProfileName)” from this device. "
                + "Remote clones were left at their providers."
        }
        return "Deleted “\(result.deletedProfileName)” from this device."
    }
}
