import AppKit
import SpeakCore
import SwiftUI

/// This Mac's Send to Mac receiver, its pairing code and the devices
/// connected to it. The iOS app pairs and sends from Settings › Sync & Transfer.
struct SendToMacSettingsCard: View, AppSettingsBindingProviding {
  @ObservedObject var server: TransportServer
  @EnvironmentObject var settings: AppSettings

  var body: some View {
    SettingsCard(title: "Send to Mac", systemImage: "iphone.and.arrow.forward", tint: Color.green) {
      VStack(alignment: .leading, spacing: 12) {
        Text("Receive finished transcripts from Just Speak to It on iPhone, iPad or Android over the local network. "
          + "They're pasted where your cursor is.")
          .font(.callout)
          .foregroundStyle(.secondary)

        settingsToggle(
          "Enable Send to Mac",
          isOn: Binding(
            get: { settings.enableSendToMac },
            set: { newValue in
              settings.enableSendToMac = newValue
              if newValue {
                do {
                  try server.start()
                } catch {
                  // Reflect reality: the listener did not start, so flip the
                  // toggle back off and let the error label explain why.
                  settings.enableSendToMac = false
                }
              } else {
                server.stop()
              }
            }
          ),
          tint: .green
        )
        .speakTooltip(
          "Let phones and tablets pair with this Mac and send it transcripts over the local network."
        )

        if let transportError = server.error, !server.isRunning {
          Label(
            "Send to Mac could not start: \(transportError.localizedDescription)",
            systemImage: "exclamationmark.triangle.fill"
          )
          .font(.caption.weight(.semibold))
          .foregroundStyle(.orange)
        }

        if settings.enableSendToMac {
          Divider()

          VStack(alignment: .leading, spacing: 8) {
            HStack {
              Text("Pairing Code:")
                .font(.headline)
              Spacer()
              Text(PairingManager.shared.pairingCode)
                .font(.system(.title2, design: .monospaced))
                .fontWeight(.bold)
                .foregroundStyle(.green)
              CopyButton(title: "Copy pairing code") {
                CopyFeedback.writeToPasteboard(PairingManager.shared.pairingCode)
              }
              .buttonStyle(.borderless)
              .speakTooltip("Copy pairing code to clipboard")
            }

            Text("Enter this code on iPhone or iPad in Settings › Sync & Transfer › Send to Mac. "
              + "On Android, use Settings › Send to Mac with the Stable Mac app. "
              + "Apple devices must use matching releases (Alpha with Alpha, Stable with Stable).")
              .font(.caption)
              .foregroundStyle(.secondary)

            DestructiveConfirmButton(
              "Regenerate Code",
              dialogTitle: "Regenerate Pairing Code?",
              message: "This disconnects and forgets every device. Each must pair again.",
              confirmTitle: "Regenerate Code"
            ) {
              server.regeneratePairingCode()
            }
            .buttonStyle(.bordered)
            .speakTooltip("Generate a new pairing code.")

            Text("Regenerating forgets every device. Each must pair again.")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          .padding()
          .background(
            RoundedRectangle(cornerRadius: 8)
              .fill(Color.green.opacity(0.1))
          )

          if server.isRunning {
            HStack(spacing: 6) {
              Circle()
                .fill(.green)
                .frame(width: 8, height: 8)
              Text("Server running, ready for connections")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
          }

          if !server.connectedDevices.isEmpty {
            Divider()

            VStack(alignment: .leading, spacing: 8) {
              Text("Connected Devices:")
                .font(.headline)

              ForEach(server.connectedDevices) { device in
                HStack {
                  Image(systemName: "iphone")
                    .foregroundStyle(Color.brandLagoon)
                  VStack(alignment: .leading, spacing: 2) {
                    Text(device.name)
                      .font(.subheadline)
                    Text("Connected \(device.connectedAt, style: .relative) ago")
                      .font(.caption2)
                      .foregroundStyle(.secondary)
                  }
                  Spacer()
                  Button {
                    server.disconnectDevice(id: device.id)
                  } label: {
                    Image(systemName: "xmark.circle.fill")
                  }
                  .buttonStyle(.borderless)
                  .foregroundStyle(.secondary)
                  .speakTooltip("Disconnect this session; the device stays paired.")
                  .accessibilityLabel("Disconnect \(device.name)")
                  .accessibilityIdentifier("transportDisconnectDevice-\(device.id)")
                }
                .padding(8)
                .background(
                  RoundedRectangle(cornerRadius: 6)
                    .fill(Color(nsColor: .controlBackgroundColor))
                )
              }
            }
          }
        }
        if !server.pairedDevices.isEmpty {
          pairedDevices
        }
      }
    }
    .speakTooltip("Send transcripts from a paired device to this Mac, where they are pasted at the cursor.")
  }

  private var pairedDevices: some View {
    VStack(alignment: .leading, spacing: 8) {
      Divider()
      Text("Paired Devices").font(.headline)
      ForEach(server.pairedDevices.keys.sorted(), id: \.self) { id in
        let name = server.pairedDevices[id] ?? id
        let label = "\(name) · \(id.suffix(8))"
        HStack {
          Text(label)
          Spacer()
          DestructiveConfirmButton(
            "Forget",
            dialogTitle: "Forget \(label)?",
            message: "This disconnects this device and requires it to pair again. Other devices stay paired.",
            confirmTitle: "Forget Device"
          ) {
            server.forgetDevice(id: id)
          }
          .accessibilityLabel("Forget \(label)")
          .accessibilityIdentifier("transportForgetDevice-\(id)")
        }
      }
    }
  }
}
