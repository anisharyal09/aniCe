// SPDX-License-Identifier: GPL-3.0-or-later
// Presents temporary guest session setup, active status controls, and dual-connection send target choice.
import AppKit
import CoreImage
import SwiftUI

enum MacGuestDurationOption: UInt16, CaseIterable, Identifiable {
  case m15 = 15
  case m30 = 30
  case h1 = 60
  case untilEnded = 0

  var id: UInt16 { rawValue }
  var title: String {
    switch self {
    case .m15: "15 min"
    case .m30: "30 min"
    case .h1: "1 hour"
    case .untilEnded: "Until ended"
    }
  }
}

enum MacGuestQRGenerator {
  static func image(for text: String) -> NSImage? {
    guard let filter = CIFilter(name: "CIQRCodeGenerator"),
      let data = text.data(using: .utf8)
    else { return nil }
    filter.setValue(data, forKey: "inputMessage")
    filter.setValue("M", forKey: "inputCorrectionLevel")
    guard let output = filter.outputImage else { return nil }
    let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
    let rep = NSCIImageRep(ciImage: scaled)
    let image = NSImage(size: rep.size)
    image.addRepresentation(rep)
    return image
  }
}

enum MacSendTargetChoice {
  enum Target {
    case primary
    case guest
  }

  @MainActor
  static func choose(
    actionTitle: String,
    primaryName: String,
    guestName: String
  ) -> Target? {
    let alert = NSAlert()
    alert.messageText = "\(actionTitle) to which device?"
    alert.informativeText = "Both \(primaryName) (Primary) and \(guestName) (Temporary) are connected."
    alert.addButton(withTitle: "\(primaryName) (Primary)")
    alert.addButton(withTitle: "\(guestName) (Temporary)")
    alert.addButton(withTitle: "Cancel")
    switch alert.runModal() {
    case .alertFirstButtonReturn: return .primary
    case .alertSecondButtonReturn: return .guest
    default: return nil
    }
  }
}

struct MacGuestSetupSheet: View {
  @Bindable var guestLan: GuestLanModel
  @Environment(\.dismiss) private var dismiss
  @Environment(\.colorScheme) private var colorScheme
  @AppStorage("ui.fontScale") private var fontScale = 1.0
  @State private var duration: MacGuestDurationOption = .m30
  @State private var method: PairingMethod = .qr

  private var durationSelection: Binding<MacGuestDurationOption> {
    Binding(
      get: { duration },
      set: { newValue in
        duration = newValue
        if guestLan.phase == .inviting {
          Task { await guestLan.startInvitation(method: method, ttlMinutes: duration.rawValue) }
        }
      })
  }

  private var methodSelection: Binding<PairingMethod> {
    Binding(
      get: { method },
      set: { newMethod in
        method = newMethod
        Task { await guestLan.startInvitation(method: method, ttlMinutes: duration.rawValue) }
      })
  }

  var body: some View {
    AniCeScrollView {
      VStack(alignment: .leading, spacing: 18) {
        HStack {
          Text("Connect temporary device").font(.system(size: 20 * fontScale, weight: .medium))
          Spacer()
          Button {
            if guestLan.phase != .connected && guestLan.phase != .reconnecting && guestLan.phase != .draining {
              guestLan.endSession(reason: "Temporary guest setup closed.")
            }
            dismiss()
          } label: { Image(systemName: "xmark") }
          .buttonStyle(AniCeHoverButtonStyle())
          .accessibilityLabel("Close temporary device setup")
        }

        Text("Guest sessions are LAN-only and limited to File Transfer and manual Clipboard sharing. Trust stays in memory only.")
          .font(.system(size: 13 * fontScale))
          .foregroundStyle(AniCePalette.secondaryText(colorScheme))
          .fixedSize(horizontal: false, vertical: true)

        if guestLan.phase == .idle || guestLan.phase == .inviting {
          VStack(alignment: .leading, spacing: 8) {
            Text("Duration").font(.system(size: 13 * fontScale, weight: .semibold))
            AniCeSegmentedControl(
              options: MacGuestDurationOption.allCases.map { ($0, $0.title) },
              selection: durationSelection,
              fontScale: fontScale,
              accessibilityLabel: "Temporary session duration"
            )
          }

          VStack(alignment: .leading, spacing: 8) {
            Text("Method").font(.system(size: 13 * fontScale, weight: .semibold))
            AniCeSegmentedControl(
              options: [(PairingMethod.qr, "QR code"), (PairingMethod.pin, "6-digit PIN")],
              selection: methodSelection,
              fontScale: fontScale,
              accessibilityLabel: "Guest pairing method"
            )
          }
        }

        if guestLan.phase == .awaitingApproval, let peer = guestLan.pendingPeer {
          VStack(alignment: .leading, spacing: 10) {
            Text("Approve temporary guest?").font(.system(size: 15 * fontScale, weight: .semibold))
            Text("\(peer.deviceName) · \(duration.title)")
              .font(.system(size: 13 * fontScale, weight: .medium))
            Text("Fingerprint: \(peer.fingerprint.prefix(16))…")
              .font(.system(size: 12 * fontScale, design: .monospaced))
              .foregroundStyle(AniCePalette.secondaryText(colorScheme))
            HStack(spacing: 10) {
              Button("Approve") { guestLan.approvePending() }
                .buttonStyle(AniCeButtonStyle(prominent: true))
              Button("Decline") { guestLan.declinePending() }
                .buttonStyle(AniCeButtonStyle())
            }
          }
          .padding(14)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(AniCePalette.secondarySurface(colorScheme))
          .clipShape(RoundedRectangle(cornerRadius: 10))
        } else if guestLan.phase == .inviting {
          if method == .qr, let qrText = guestLan.qrText, let qrImage = MacGuestQRGenerator.image(for: qrText) {
            VStack(spacing: 10) {
              ZStack {
                RoundedRectangle(cornerRadius: 12).fill(Color.white)
                Image(nsImage: qrImage)
                  .interpolation(.none)
                  .resizable()
                  .scaledToFit()
                  .padding(14)
              }
              .frame(width: 200, height: 200)
              .accessibilityLabel("Scan this temporary guest QR code with aniCe on Android")
              Text("Scan with aniCe on Android (Devices → Connect temporary Mac).")
                .font(.system(size: 12 * fontScale))
                .foregroundStyle(AniCePalette.secondaryText(colorScheme))
            }
            .frame(maxWidth: .infinity, alignment: .center)
          } else if method == .pin, let pin = guestLan.pin {
            VStack(alignment: .leading, spacing: 8) {
              Text("Enter this PIN on Android").font(.system(size: 13 * fontScale, weight: .semibold))
              Text(pin)
                .font(.system(size: 28 * fontScale, weight: .semibold, design: .monospaced))
                .textSelection(.enabled)
            }
          }
        } else if guestLan.phase == .authenticating {
          HStack(spacing: 10) {
            ProgressView()
            Text(guestLan.status).font(.system(size: 13 * fontScale))
          }
        } else if guestLan.phase == .connected || guestLan.phase == .reconnecting {
          HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
              .foregroundStyle(AniCePalette.success(colorScheme))
            Text(guestLan.status).font(.system(size: 13 * fontScale))
          }
          Button("Done") { dismiss() }
            .buttonStyle(AniCeButtonStyle(prominent: true))
        }

        if guestLan.phase != .connected && guestLan.phase != .reconnecting {
          Text(guestLan.status)
            .font(.system(size: 12 * fontScale))
            .foregroundStyle(AniCePalette.secondaryText(colorScheme))
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .padding(24)
    }
    .frame(width: 440, height: 470)
    .task {
      if guestLan.phase == .idle {
        await guestLan.startInvitation(method: method, ttlMinutes: duration.rawValue)
      }
    }
    .onChange(of: guestLan.phase) { _, newPhase in
      if newPhase == .connected { dismiss() }
    }
  }
}

struct MacGuestSessionRow: View {
  @Bindable var guestLan: GuestLanModel
  @Bindable var guestTransfer: MacTransferModel
  @Bindable var guestClipboard: MacClipboardModel
  var compact: Bool = false
  @Environment(\.colorScheme) private var colorScheme
  @AppStorage("ui.fontScale") private var fontScale = 1.0
  @State private var showingTextPopover = false
  @State private var draftText = ""

  private var peerName: String {
    guestLan.authenticatedPeer?.deviceName ?? guestLan.pendingPeer?.deviceName ?? "Guest Android"
  }

  private var timeLabel: String {
    if guestLan.draining { return "Draining" }
    if guestLan.ttlMinutes == 0 { return "Until ended" }
    guard let remaining = guestLan.remainingSeconds else { return "\(guestLan.ttlMinutes)m" }
    let minutes = max(1, (remaining + 59) / 60)
    return "\(minutes)m left"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Circle()
          .fill(guestLan.state == "Secured" ? AniCePalette.success(colorScheme) : AniCePalette.warning(colorScheme))
          .frame(width: 8, height: 8)
        Text("\(peerName) · Temporary · \(timeLabel)")
          .font(.system(size: (compact ? 12 : 14) * fontScale, weight: .semibold))
          .lineLimit(1)
        Spacer()
        Text(guestLan.state)
          .font(.system(size: 11 * fontScale))
          .foregroundStyle(AniCePalette.secondaryText(colorScheme))
      }

      if guestLan.state == "Secured" || guestLan.state == "Draining" {
        HStack(spacing: 8) {
          Button("Send files") { promptAndSendTransferFiles(model: guestTransfer) }
            .buttonStyle(AniCeButtonStyle(compact: compact))
            .disabled(!guestTransfer.peerConnected || !guestTransfer.peerCompatible || guestTransfer.preparing || guestTransfer.isBusy || guestLan.draining)

          Button("Send text") {
            draftText = ""
            showingTextPopover = true
          }
          .buttonStyle(AniCeButtonStyle(compact: compact))
          .disabled(guestLan.draining)
          .popover(isPresented: $showingTextPopover) {
            VStack(alignment: .leading, spacing: 10) {
              Text("Send text to \(peerName)").font(.headline)
              TextField("Paste or type text…", text: $draftText, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(2...5)
                .frame(width: 260)
              HStack {
                Button("Send pasted") {
                  let text = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
                  guestClipboard.send(pasted: text.isEmpty ? nil : text)
                  showingTextPopover = false
                }
                .buttonStyle(AniCeButtonStyle(prominent: true, compact: true))
                Button("Cancel") { showingTextPopover = false }
                  .buttonStyle(AniCeButtonStyle(compact: true))
              }
            }
            .padding(12)
          }

          Button("End") { guestLan.endSession(reason: "Ended by user.") }
            .buttonStyle(AniCeButtonStyle(compact: compact))
        }
      } else {
        HStack(spacing: 8) {
          Text(guestLan.status)
            .font(.system(size: 12 * fontScale))
            .foregroundStyle(AniCePalette.secondaryText(colorScheme))
            .lineLimit(2)
          Spacer()
          Button("End") { guestLan.endSession(reason: "Ended by user.") }
            .buttonStyle(AniCeButtonStyle(compact: true))
        }
      }

      if guestTransfer.pendingOffer != nil || guestTransfer.state != .idle {
        TransferView(model: guestTransfer, peers: [], compact: compact, overview: true)
      }

      if guestClipboard.recent != nil || !["Ready to share text", "Clipboard received", "Clipboard delivered"].contains(guestClipboard.status) {
        if guestClipboard.recent != nil {
          ClipboardActivityView(model: guestClipboard, compact: true, open: {})
        }
        if !["Ready to share text", "Clipboard received", "Clipboard delivered"].contains(guestClipboard.status) {
          Text(guestClipboard.status)
            .font(.system(size: 11 * fontScale))
            .foregroundStyle(AniCePalette.secondaryText(colorScheme))
        }
      }
    }
    .padding(compact ? 10 : 14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(AniCePalette.secondarySurface(colorScheme))
    .clipShape(RoundedRectangle(cornerRadius: 10))
    .overlay {
      RoundedRectangle(cornerRadius: 10).stroke(AniCePalette.separator(colorScheme), lineWidth: 0.75)
    }
  }
}
