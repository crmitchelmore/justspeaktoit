#if os(iOS)
import SpeakCore
import SwiftUI

extension ContentView {
    var floatingControls: some View {
        styledCaptureControls
            .animation(.spring(response: 0.3, dampingFraction: 0.7), value: canActOnTranscript)
    }

    @ViewBuilder
    private var styledCaptureControls: some View {
        #if compiler(>=6.1) && canImport(SwiftUI, _version: 7.0)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 8) {
                captureControls {
                    recordButton
                        .buttonStyle(.glassProminent)
                        .tint(isAnyRecording ? .red : .brandAccent)
                } transcriptActions: {
                    polishButton.buttonStyle(.glass)
                    copyButton.buttonStyle(.glass).tint(.brandAccentWarm)
                }
            }
        } else {
            fallbackCaptureControls
        }
        #else
        fallbackCaptureControls
        #endif
    }

    private var fallbackCaptureControls: some View {
        captureControls {
            recordButton
                .buttonStyle(.borderedProminent)
                .tint(isAnyRecording ? .red : .accentColor)
        } transcriptActions: {
            polishButton.buttonStyle(.bordered)
            copyButton.buttonStyle(.bordered)
        }
    }

    private func captureControls<Record: View, Actions: View>(
        @ViewBuilder record: () -> Record,
        @ViewBuilder transcriptActions: () -> Actions
    ) -> some View {
        captureControlsLayout {
            record().layoutPriority(1)
            if canActOnTranscript {
                HStack(spacing: 8, content: transcriptActions)
                    .transition(.scale.combined(with: .opacity))
            }
        }
    }

    private var captureControlsLayout: AnyLayout {
        let spacing: CGFloat = density.isCompact ? 8 : 12
        if dynamicTypeSize.isAccessibilitySize && verticalSizeClass != .compact {
            return AnyLayout(VStackLayout(spacing: spacing))
        }
        return AnyLayout(HStackLayout(spacing: spacing))
    }

    private var recordButton: some View {
        Button {
            Task { await toggleRecording() }
        } label: {
            ViewThatFits(in: .horizontal) {
                Label(recordControl.title, systemImage: recordControl.symbolName)
                    .fixedSize()
                Text(recordControl.title)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(density.isCompact ? .subheadline.weight(.semibold) : .headline)
            .padding(.horizontal, density.isCompact ? 8 : 12)
            .padding(.vertical, 4)
            .frame(minWidth: primaryControlSize, minHeight: primaryControlSize)
        }
        .clipShape(Capsule())
        .disabled(isFinishingRecording)
        .accessibilityLabel(recordControl.accessibilityLabel)
        .accessibilityInputLabels(recordControl.inputLabels)
        .accessibilityIdentifier("recordToggleButton")
    }

    private var polishButton: some View {
        Button {
            openPolishEditor(with: currentText)
        } label: {
            Image(systemName: "wand.and.stars")
                .font(.system(size: secondarySymbolSize))
                .frame(width: secondaryControlSize, height: secondaryControlSize)
        }
        .tint(.purple)
        .clipShape(Circle())
        .accessibilityLabel("Polish transcript")
        .accessibilityIdentifier("polishTranscriptButton")
    }

    private var copyButton: some View {
        Button(action: copyToClipboard) {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: secondarySymbolSize))
                .frame(width: secondaryControlSize, height: secondaryControlSize)
        }
        .clipShape(Circle())
        .accessibilityLabel(copied ? "Copied to clipboard" : "Copy transcript")
        .accessibilityIdentifier("copyTranscriptButton")
    }
}
#endif
