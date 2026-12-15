import SpeakCore
import SwiftUI
import UIKit

/// The keyboard's single control row:
/// globe · language chip · profile chip · mic/stop · delete · return.
///
/// Each chip appears only when it has somewhere to switch to, and the mic
/// drops its caption once both are present so the row never wraps.
struct KeyboardControlRow: View {
    @ObservedObject var model: KeyboardViewModel
    let surface: KeyboardSurfaceState
    let typesManually: Bool
    @Binding var typingPage: KeyboardTypingPage
    let toggleTyping: () -> Void
    let showsInputModeSwitch: Bool
    let insertText: (String) -> Void
    let deleteBackward: () -> Void
    let showInputModeList: (UIButton, UIEvent) -> Void

    var body: some View {
        HStack(spacing: 4) {
            if showsInputModeSwitch {
                InputModeSwitchButton(action: showInputModeList)
                    .frame(width: 46, height: 46)
                    .background(keyBackground)
                    .accessibilityLabel("Next keyboard")
                    .accessibilityHint("Touch and hold to choose another keyboard")
            }

            Button(action: toggleTyping) {
                Image(systemName: typesManually ? "waveform" : "keyboard")
                    .frame(minWidth: 36, minHeight: 46)
            }
            .background(keyBackground)
            .disabled(model.isBusy)
            .accessibilityLabel("Keyboard mode")
            .accessibilityValue(typesManually ? "Typing" : "Dictation")
            .accessibilityIdentifier("keyboardTypingToggle")

            if !typesManually, let chip = model.languageChipLabel, model.showsLanguageChip, !surface.isBlocked {
                chipButton(
                    label: chip,
                    accessibilityLabel: "Dictation language \(chip). Tap to switch.",
                    identifier: "keyboardLanguageChip",
                    action: model.cycleLanguage
                )
            }

            if !typesManually, let chip = model.profileChipLabel, !surface.isBlocked {
                profileMenu(label: chip)
            }

            if typesManually {
                KeyboardTypingBottomRow(page: $typingPage, insert: insertText)
            } else {
                micButton

                Button {
                    deleteBackward()
                } label: {
                    Image(systemName: "delete.left")
                        .font(.body.weight(.medium))
                        .frame(width: 46, height: 46)
                }
                .background(keyBackground)
                .disabled(surface.controlsDisabled)
                .accessibilityLabel("Delete backward")
                .accessibilityIdentifier("keyboardDeleteButton")

                Button {
                    insertText("\n")
                } label: {
                    Image(systemName: "return")
                        .font(.body.weight(.medium))
                        .frame(width: 46, height: 46)
                }
                .background(keyBackground)
                .disabled(surface.controlsDisabled)
                .accessibilityLabel("Return")
                .accessibilityIdentifier("keyboardReturnButton")
            }
        }
        .foregroundStyle(.primary)
    }

    /// One quick-switch chip: a key-sized button whose single tap advances the
    /// preference ring, disabled while capture or post-processing runs.
    private func chipButton(
        label: String,
        accessibilityLabel: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(label)
                .font(.footnote.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 8)
                .frame(minWidth: 44, minHeight: 46)
        }
        .background(keyBackground)
        .disabled(surface.isBusy)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityIdentifier(identifier)
    }

    private func profileMenu(label: String) -> some View {
        Menu {
            ForEach(model.profileOptions) { profile in
                profileMenuItem(profile)
            }
        } label: {
            HStack(spacing: 4) {
                if model.profileUnavailableNote != nil {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .accessibilityHidden(true)
                }
                Text(label)
                    .font(.footnote.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 8)
            .frame(minWidth: 44, minHeight: 46)
        }
        .background(keyBackground)
        .disabled(surface.isBusy)
        .accessibilityLabel(profileChipAccessibilityLabel)
        .accessibilityIdentifier("keyboardProfileChip")
    }

    private func detailForMenu(_ profile: KeyboardDictationProfileOption) -> String {
        guard profile.id == model.selectedProfileIdentifier, model.mode == .direct,
              model.localDecision?.recordsHere == true, profile.polishes else { return profile.transcriptionSummary }
        let mode = profile.transcriptionMode == .batch ? "Batch" : "Streaming"
        return "On device · \(mode) · No polish"
    }

    private var profileChipAccessibilityLabel: String {
        let profile = model.selectedProfile
        let base = "\(profile.route.displayName), \(profile.keyboardName), \(detailForMenu(profile))."
        guard let note = model.profileUnavailableNote else { return base + " Choose profile." }
        return base + " \(note). Choose profile."
    }

    /// An unavailable profile stays selectable (the app may gain the key
    /// later) but says why it cannot run, so a checkmark never implies it will.
    private func profileMenuItem(_ profile: KeyboardDictationProfileOption) -> some View {
        let title = profile.keyboardName
        let mode = profile.transcriptionMode == .batch ? "Batch" : "Streaming"
        let local = model.mode == .direct && profile.id == model.selectedProfileIdentifier
        let item = profile.route == .appHandoff && !local ? "\(title) · \(mode)" : title
        let detail = detailForMenu(profile)
        let isSelected = profile.id == model.selectedProfileIdentifier
        let note = isSelected ? model.profileUnavailableNote : profile.unavailableNote
        let symbol = isSelected ? "checkmark" : note == nil ? "circle" : "exclamationmark.triangle"
        return Button {
            model.selectProfile(profile.id)
        } label: {
            // The compact keyboard has room for two short choices. The status
            // strip and VoiceOver carry location, polish and availability.
            Label(item, systemImage: symbol)
        }
        .accessibilityLabel([title, detail, note].compactMap { $0 }.joined(separator: ". "))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("keyboardProfileOption-\(profile.id)")
    }

    @State private var micTouchActive = false

    private var micButton: some View {
        HStack(spacing: 8) {
            if surface.micShowsProgress {
                ProgressView()
            } else {
                Image(systemName: surface.micSymbol)
                    .font(.title3.weight(.semibold))
            }
            if let caption = surface.micCaption {
                Text(caption)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 46)
        .foregroundStyle(.white)
        .background(
            micTint,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .contentShape(Rectangle())
        .opacity(micTouchActive ? 0.85 : 1)
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    guard !surface.micDisabled else { return }
                    if !micTouchActive {
                        micTouchActive = true
                        model.micTouchDown()
                    }
                    let distance = hypot(value.translation.width, value.translation.height)
                    model.micDragMoved(distance: distance)
                }
                .onEnded { _ in
                    guard micTouchActive else { return }
                    micTouchActive = false
                    model.micTouchUp()
                }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel(surface.micAccessibilityLabel)
        .accessibilityHint(surface.micConnectsApp
            ? "Shows how to start the microphone in Just Speak."
            : "Tap to toggle dictation, or press and hold for push-to-talk.")
        .accessibilityAction {
            guard !surface.micDisabled else { return }
            model.micTapped()
        }
        .accessibilityIdentifier("keyboardMicButton")
    }

    private var micTint: Color {
        if surface.isActivelyCapturing {
            return .red
        }
        return surface.micDisabled ? Color.gray.opacity(0.5) : .blue
    }

    private var keyBackground: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color(uiColor: .secondarySystemGroupedBackground))
    }
}
