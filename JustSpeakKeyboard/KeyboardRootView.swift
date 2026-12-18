import SpeakCore
import SwiftUI
import UIKit

/// The typing keys use only the host document proxy.
struct KeyboardRootView: View {
    @ObservedObject var model: KeyboardViewModel
    let showsInputModeSwitch: Bool
    let insertText: (String) -> Void
    let deleteBackward: () -> Void
    let showInputModeList: (UIButton, UIEvent) -> Void

    @State private var typesManually = false
    @State private var typingPage: KeyboardTypingPage = .letters
    let setTypingHeight: (Bool) -> Void

    var body: some View {
        let surface = model.surface
        let document = model.activeDocumentIdentifier
        let insert: (String) -> Void = { text in
            if model.canEditHost(document) { insertText(text) }
        }
        let delete: () -> Void = {
            if model.canEditHost(document) { deleteBackward() }
        }
        VStack(spacing: 8) {
            if case let .chip(chip) = model.pickupOffering, !model.isBusy {
                KeyboardPickupChipRow(
                    chip: chip,
                    insert: { model.insertPendingPickup() },
                    dismiss: { model.dismissPendingPickup() }
                )
            }
            if typesManually {
                KeyboardTypingRows(page: $typingPage, insert: insert, delete: delete)
                    .id(model.activeDocumentIdentifier)
            } else {
                transcriptStrip(surface)
            }
            KeyboardControlRow(
                model: model,
                surface: surface,
                typesManually: typesManually,
                typingPage: $typingPage,
                toggleTyping: {
                    typesManually.toggle()
                    setTypingHeight(typesManually)
                },
                showsInputModeSwitch: showsInputModeSwitch,
                insertText: insert,
                deleteBackward: delete,
                showInputModeList: showInputModeList
            )
            .id(model.activeDocumentIdentifier)
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemGroupedBackground))
        // The keyboard has a fixed height; larger accessibility sizes overlap the keys (#1399).
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
    }

    private func transcriptStrip(_ surface: KeyboardSurfaceState) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: surface.stripSymbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Self.tint(surface.stripTone))
                .padding(.top, 2)
                .accessibilityHidden(true)
            transcriptContent(surface)
            if surface.localDecision == .polish, surface.micConnectsApp {
                Button("Skip polish") { model.skipPolishForThisKeyboard() }
                    .font(.footnote.weight(.semibold))
                    .frame(minHeight: 44)
                    .accessibilityHint("Use this keyboard without polish until you switch away.")
                    .accessibilityIdentifier("keyboardSkipPolishHere")
            } else if case .handoff(.targetChanged, _) = surface.phase, let id = model.handoff.savedElsewhere {
                Button("Keep in History") {
                    model.handoff.keepInHistory(id)
                }
                .font(.footnote.weight(.semibold))
                .accessibilityHint("Leaves the previous dictation in History so you can start a new one here.")
                .accessibilityIdentifier("keyboardKeepInHistory")
            } else if surface.showsCancel || model.continuing != nil {
                Button("Cancel") {
                    model.cancelTapped()
                }
                .font(.footnote.weight(.semibold))
                .accessibilityIdentifier("keyboardCancelButton")
            } else if model.canUndoLastDictation {
                Button {
                    model.undoLastDictation()
                } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                        .font(.footnote.weight(.semibold))
                }
                .accessibilityLabel("Undo dictation")
                .accessibilityIdentifier("keyboardUndoButton")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, minHeight: 62, alignment: .topLeading)
        .background(.background.opacity(0.72), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

    }

    private func transcriptContent(_ surface: KeyboardSurfaceState) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            let label = model.continuing == nil ? surface.recognitionLabel : "Listening · Finishing previous part…"
            if let label {
                Text(label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                    .accessibilityIdentifier("keyboardRecognitionModels")
            }
            if model.editsPreview, !model.liveText.isEmpty {
                let rendered = model.liveText
                KeyboardPreviewText(text: rendered, selection: model.composer.selection) { offset, caret in
                    model.selectPreview(at: offset, in: rendered, caret: caret)
                }
                .frame(minHeight: 48, maxHeight: 62)
                .clipped()
            } else {
                Text(statusText(surface))
                    .font(.subheadline.weight(surface.showsLiveText ? .medium : .regular))
                    .foregroundStyle(surface.showsLiveText ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                    .lineLimit(surface.recognitionLabel == nil ? 3 : 2)
                    .truncationMode(surface.showsLiveText ? .head : .tail)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.updatesFrequently)
                    .accessibilityLabel(receipt(surface) ?? model.partNotice ?? surface.stripAccessibilityLabel)
                    .accessibilityIdentifier("keyboardLiveTranscript")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func statusText(_ surface: KeyboardSurfaceState) -> String {
        if let receipt = receipt(surface) { return receipt }
        if let notice = model.partNotice { return notice }
        return surface.stripText
    }

    private func receipt(_ surface: KeyboardSurfaceState) -> String? {
        switch surface.phase {
        case .handoff(.targetChanged, _), .handoff(.idle, _), .handoff(.waitingForApp, _):
            return model.handoff.pickupReceipt
        default:
            return nil
        }
    }

    private static func tint(_ tone: KeyboardSurfaceState.Tone) -> Color {
        switch tone {
        case .success: return .green
        case .warning: return .orange
        case .live: return .red
        case .neutral: return .secondary
        }
    }
}
