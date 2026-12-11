import SpeakCore
import SpeakHotKeys
import SpeakSync
import AppKit
import SwiftUI

extension SettingsView {
  var keyboardSettings: some View {
    VStack(spacing: settings.visualDensity.sectionSpacing) {
      hotKeySettings
      ShortcutsSettingsView(shortcutManager: environment.shortcuts)
    }
  }

  private var hotKeySettings: some View {
    SpeakDensitySettingsSection(density: settings.visualDensity) {
      SettingsCard(title: "Trigger Key", systemImage: "keyboard", tint: Color.blue) {
        VStack(alignment: .leading, spacing: 12) {
          Text(settings.hasConfiguredGlobalHotKey
            ? "Choose which key triggers recording."
            : "Alpha has no global shortcut yet. Choose one different from Stable to avoid recording twice.")
            .font(.caption)
            .foregroundStyle(.secondary)

          VStack(alignment: .leading, spacing: 4) {
            Text("Custom Shortcut")
              .font(.caption)
              .foregroundStyle(.secondary)
            HotKeyRecorder(
              "Shortcut",
              hotKey: Binding(
                get: { self.settings.selectedHotKey },
                set: { newKey in
                  self.settings.chooseGlobalHotKey(newKey)
                  self.environment.hotKeys.restartWithCurrentHotKey()
                }
              ),
              validate: { hotKey in
                self.settings.primaryTranscriptionHotKeyValidation(hotKey)
                  ?? self.environment.shortcuts.transcriptionHotKeyConflict(hotKey)
              }
            )
            .frame(maxWidth: 200)
          }
        }
      }
      .speakTooltip("Pick the Fn key or record a custom keyboard shortcut for recording.")

      AdditionalTranscriptionHotKeysView(
        settings: settings,
        hotKeys: environment.hotKeys,
        shortcuts: environment.shortcuts,
        engine: environment.hotKeys.engine
      )

      SettingsCard(title: "Activation", systemImage: "command.square", tint: Color.yellow) {
        VStack(alignment: .leading, spacing: 12) {
          Text("Choose how the hotkey controls recording.")
            .font(.caption)
            .foregroundStyle(.secondary)
          Picker("Activation", selection: settingsBinding(\AppSettings.hotKeyActivationStyle)) {
            ForEach(AppSettings.HotKeyActivationStyle.allCases) { style in
              Text(style.displayName).tag(style)
            }
          }
          .settingsSegmentedPicker()
          .speakTooltip("Decide whether you press, hold, or double-tap the hotkey to start a session.")

          settingsToggle(
            "Cancel recording with Escape",
            isOn: settingsBinding(\AppSettings.cancelRecordingOnEscape),
            tint: .yellow
          )
          .speakTooltip(
            "When on, Escape discards the active dictation recording, even in another app. "
              + "When off, Escape leaves recording running; stop it with your recording hotkey or the Stop button."
          )

          settingsToggle(
            "Keep audio when a recording is cancelled",
            isOn: settingsBinding(\AppSettings.keepAudioOnCancel),
            tint: .yellow
          )
          .speakTooltip(
            "When on, a cancelled recording stays in History so you can play it or transcribe it later. "
              + "When off, cancelling deletes the audio and adds nothing to History."
          )
        }
      }
      .speakTooltip("Choose how the hotkey behaves when you start and stop recordings.")

      SettingsCard(title: "Timing", systemImage: "timer", tint: Color.orange) {
        VStack(alignment: .leading, spacing: 16) {
          VStack(alignment: .leading, spacing: 6) {
            HStack {
              Text("Hold Threshold")
              Spacer()
              Text(
                settings.holdThreshold, format: .number.precision(.fractionLength(2))
              )
              .font(.caption.monospacedDigit())
              .foregroundStyle(.secondary)
            }
            Slider(value: settingsBinding(\AppSettings.holdThreshold), in: 0.2...1.5, step: 0.05)
            .accessibilityLabel("Hold Threshold")
            .accessibilityValue(String(format: "%.2f seconds", settings.holdThreshold))
            .speakTooltip("Decide how long you must hold the shortcut before Speak starts recording.")
          }

          VStack(alignment: .leading, spacing: 6) {
            HStack {
              Text("Double Tap Window")
              Spacer()
              Text(
                settings.doubleTapWindow, format: .number.precision(.fractionLength(2))
              )
              .font(.caption.monospacedDigit())
              .foregroundStyle(.secondary)
            }
            Slider(value: settingsBinding(\AppSettings.doubleTapWindow), in: 0.2...1.0, step: 0.05)
            .accessibilityLabel("Double Tap Window")
            .accessibilityValue(String(format: "%.2f seconds", settings.doubleTapWindow))
            .speakTooltip("Set the gap allowed between taps when you double-press to trigger Speak.")
          }

          VStack(alignment: .leading, spacing: 6) {
            settingsToggle(
              "Open the microphone on key press",
              isOn: settingsBinding(\AppSettings.warmMicrophoneOnKeyPress),
              tint: .orange
            )
            Text(
              "Starts the microphone as soon as the key goes down, so recording is ready when the hold "
                + "is recognised. A tap that doesn't start a recording briefly turns on the microphone "
                + "indicator, and AirPods may switch to call mode for a moment. Nothing is recorded or sent."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
          }
          .speakTooltip("Hides microphone and Bluetooth start-up delay inside the key press.")
        }
      }
      .speakTooltip("Fine-tune how long you hold or double-tap the shortcut before Speak responds.")
    }
  }
}
