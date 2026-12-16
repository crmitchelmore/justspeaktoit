import SpeakCore
import SwiftUI
import UIKit

/// Keep the mic, spacing, deletion and submission keys in the same row
/// throughout dictation. Suggestions take the place of the model picker.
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
        VStack(spacing: 6) {
            if !typesManually {
                accessory
            }
            HStack(spacing: 4) {
                if showsInputModeSwitch {
                    InputModeSwitchButton(action: showInputModeList)
                        .frame(width: 44, height: 46)
                        .background(keyBackground)
                        .accessibilityLabel("Next keyboard")
                        .accessibilityHint("Touch and hold to choose another keyboard")
                }
                Button(action: toggleTyping) {
                    Image(systemName: typesManually ? "waveform" : "keyboard")
                        .frame(width: 44, height: 46)
                }
                .background(keyBackground)
                .disabled(model.isBusy)
                .accessibilityLabel("Keyboard mode")
                .accessibilityValue(typesManually ? "Typing" : "Dictation")
                .accessibilityIdentifier("keyboardTypingToggle")

                if typesManually {
                    KeyboardTypingBottomRow(page: $typingPage, insert: insertText)
                } else {
                    micButton
                    editingKeys
                }
            }
        }
        .foregroundStyle(.primary)
    }

    @ViewBuilder
    private var accessory: some View {
        if !model.composer.choices.isEmpty || model.composer.selection != nil {
            HStack(spacing: 4) {
                if model.composer.choices.isEmpty {
                    Text(model.composer.selection?.length == 0 ? "Editing here" : "Tap again to place the cursor")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
                ForEach(model.composer.choices) { choice in
                    Button {
                        model.chooseWord(choice)
                    } label: {
                        Text(choice.word)
                            .font(.body.weight(.medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(keyBackground)
                    }
                    .accessibilityLabel("Replace with \(choice.word)")
                    .accessibilityIdentifier("keyboardWordChoice")
                }
                Button(action: model.clearWordSelection) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                }
                .accessibilityLabel("Dismiss suggestions")
                .accessibilityIdentifier("keyboardDismissSuggestions")
            }
        } else if model.canSplit || model.continuing != nil {
            HStack(spacing: 8) {
                Text(model.liveText.isEmpty ? "Keep speaking" : "Tap a word to edit")
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(model.offersSend ? "Send keeps listening" : "Insert keeps listening")
            }
            .font(.footnote)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .padding(.horizontal, 4)
            .frame(height: 40)
        } else if !surface.isBlocked {
            HStack(spacing: 6) {
                if let chip = model.languageChipLabel, model.showsLanguageChip {
                    chipButton(
                        label: chip,
                        accessibilityLabel: "Dictation language \(chip). Tap to switch.",
                        identifier: "keyboardLanguageChip",
                        action: model.cycleLanguage
                    )
                }
                if let chip = model.profileChipLabel {
                    profileMenu(label: chip)
                }
            }
        }
    }

    private var acceptsEdit: Bool {
        if model.editsPreview { return !model.liveText.isEmpty }
        return !surface.controlsDisabled && model.continuing == nil
    }

    @ViewBuilder
    private var editingKeys: some View {
        let editing = model.editsPreview
        Button {
            if editing { model.editPreview(delete: false) } else if !model.isBusy { insertText(" ") }
        } label: {
            Image(systemName: "space")
                .font(.title2)
                .frame(width: 48, height: 46)
        }
        .background(keyBackground)
        .disabled(!acceptsEdit)
        .accessibilityLabel("Space")
        .accessibilityIdentifier("keyboardSpaceButton")

        KeyboardTypingKey(title: "⌫", label: "Delete backward", identifier: "keyboardDeleteButton",
                          modifier: true, repeats: true) {
            if editing { model.editPreview(delete: true) } else if !model.isBusy { deleteBackward() }
        }
        // A held key must never switch its repeat action from draft to host.
        .id(editing)
        .frame(width: 44, height: 46)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .disabled(!acceptsEdit)
        .opacity(acceptsEdit ? 1 : 0.45)

        if model.canSplit || model.continuing != nil {
            continueButton(send: model.offersSend)
        } else {
            Button {
                if !model.isBusy { insertText("\n") }
            } label: {
                Image(systemName: model.offersSend ? "paperplane.fill" : "return")
                    .font(.body.weight(.medium))
                    .frame(width: 56, height: 46)
            }
            .background(keyBackground)
            .disabled(surface.controlsDisabled)
            .accessibilityLabel(model.offersSend ? "Send" : "Return")
            .accessibilityIdentifier("keyboardReturnButton")
        }
    }

    private func continueButton(send: Bool) -> some View {
        Button {
            model.finishPart(send: send)
        } label: {
            Text(send ? "Send" : "Insert")
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.72)
                .frame(width: 56, height: 46)
                .background(Color.accentColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 12))
        }
        .foregroundStyle(Color.accentColor)
        .disabled(!model.canFinishPart)
        .accessibilityLabel(send ? "Send and continue" : "Insert and continue")
        .accessibilityHint(send
            ? "Asks the app to send the entire message and keeps listening."
            : "Inserts this part into the field and keeps listening. Use the app to send.")
        .accessibilityIdentifier("keyboardContinueButton")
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
}

private extension KeyboardControlRow {
    var micButton: some View {
        HStack(spacing: 8) {
            if surface.micShowsProgress || model.continuing != nil {
                ProgressView()
            } else {
                Image(systemName: surface.micSymbol)
                    .font(.title3.weight(.semibold))
            }
            if let caption = surface.micCaption, !showsInputModeSwitch {
                Text(caption)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
        }
        .frame(minWidth: 44, maxWidth: .infinity, minHeight: 46)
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
                    guard !surface.micDisabled, model.continuing == nil else { return }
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
            guard !surface.micDisabled, model.continuing == nil else { return }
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
