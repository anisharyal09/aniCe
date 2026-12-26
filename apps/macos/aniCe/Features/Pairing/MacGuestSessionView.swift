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
    let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
    presentTransferAlert(alert, on: screen)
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
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @AppStorage("ui.nativeGlass") private var nativeGlass = true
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
      VStack(alignment: .leading, spacing: 20) {
        HStack {
          Text("Temporary device").font(.system(size: 20 * fontScale, weight: .medium))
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

        Text("LAN-only · File Transfer and manual Clipboard · In memory only")
          .font(.system(size: 13 * fontScale))
          .foregroundStyle(AniCePalette.secondaryText(colorScheme))
          .fixedSize(horizontal: false, vertical: true)

        if guestLan.phase == .idle || guestLan.phase == .inviting {
          VStack(alignment: .leading, spacing: 8) {
            Text("Method").font(.system(size: 12 * fontScale, weight: .medium))
              .foregroundStyle(AniCePalette.secondaryText(colorScheme))
            AniCeSegmentedControl(
              options: [(PairingMethod.qr, "QR code"), (PairingMethod.pin, "Six-digit code")],
              selection: methodSelection,
              fontScale: fontScale,
              accessibilityLabel: "Guest pairing method"
            )
          }

          VStack(alignment: .leading, spacing: 8) {
            Text("Session length").font(.system(size: 12 * fontScale, weight: .medium))
              .foregroundStyle(AniCePalette.secondaryText(colorScheme))
            AniCeSegmentedControl(
              options: MacGuestDurationOption.allCases.map { ($0, $0.title) },
              selection: durationSelection,
              fontScale: fontScale,
              accessibilityLabel: "Temporary session duration"
            )
          }
        }

        if guestLan.phase == .awaitingApproval, let peer = guestLan.pendingPeer {
          VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
              Image(systemName: "iphone")
                .font(.title2)
                .foregroundStyle(AniCePalette.accent(colorScheme))
              VStack(alignment: .leading, spacing: 2) {
                Text(peer.deviceName)
                  .font(.headline)
                Text("Temporary · \(duration.title)")
                  .font(.caption)
                  .foregroundStyle(AniCePalette.secondaryText(colorScheme))
              }
            }
            Text("Fingerprint: \(peer.groupedFingerprint)")
              .font(.caption.monospaced())
              .foregroundStyle(AniCePalette.secondaryText(colorScheme))
              .textSelection(.enabled)
              .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
              Button(guestLan.localApproved ? "Approved" : "Approve") { guestLan.approvePending() }
                .buttonStyle(AniCeButtonStyle(prominent: true))
                .disabled(guestLan.localApproved)
              Button("Decline") { guestLan.declinePending() }
                .buttonStyle(AniCeButtonStyle())
            }
            if guestLan.localApproved {
              HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Waiting for \(peer.deviceName) to approve…")
                  .font(.caption)
                  .foregroundStyle(AniCePalette.secondaryText(colorScheme))
              }
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        } else if guestLan.phase == .inviting {
          if method == .qr, let qrText = guestLan.qrText, let qrImage = MacGuestQRGenerator.image(for: qrText) {
            VStack(spacing: 12) {
              ZStack {
                RoundedRectangle(cornerRadius: 12).fill(Color.white)
                Image(nsImage: qrImage)
                  .interpolation(.none)
                  .resizable()
                  .scaledToFit()
                  .padding(14)
              }
              .frame(width: 200, height: 200)
              .overlay {
                RoundedRectangle(cornerRadius: 12).stroke(AniCePalette.separator(colorScheme), lineWidth: 0.75)
              }
              .accessibilityLabel("Scan this temporary guest QR code with aniCe on Android")
              Text("Scan this QR code in aniCe on Android (Devices → Temporary Mac).")
                .font(.caption)
                .foregroundStyle(AniCePalette.secondaryText(colorScheme))
                .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 6)
          } else if method == .pin, let pin = guestLan.pin {
            VStack(spacing: 12) {
              HStack(spacing: 8) {
                ForEach(Array(pin.enumerated()), id: \.offset) { index, char in
                  Text(String(char))
                    .font(.system(size: 26, weight: .semibold, design: .monospaced))
                    .frame(width: 38, height: 46)
                    .background(
                      AniCePalette.secondarySurface(colorScheme),
                      in: RoundedRectangle(cornerRadius: 8)
                    )
                    .overlay(
                      RoundedRectangle(cornerRadius: 8).stroke(
                        AniCePalette.separator(colorScheme), lineWidth: 1)
                    )
                  if index == 2 {
                    Spacer().frame(width: 8)
                  }
                }
              }
              .accessibilityLabel("Temporary pairing code " + pin)

              Text("Enter this code in aniCe on Android, then select this Mac.")
                .font(.caption)
                .foregroundStyle(AniCePalette.secondaryText(colorScheme))
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 6)
          }
        } else if guestLan.phase == .authenticating || guestLan.phase == .reconnecting {
          HStack(spacing: 10) {
            ProgressView()
            Text(guestLan.phase == .reconnecting ? "Connecting encrypted session…" : guestLan.status)
              .font(.system(size: 13 * fontScale))
          }
        } else if guestLan.phase == .connected {
          HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
              .foregroundStyle(AniCePalette.success(colorScheme))
            Text(guestLan.status).font(.system(size: 13 * fontScale))
          }
          Button("Done") { dismiss() }
            .buttonStyle(AniCeButtonStyle(prominent: true))
        }

        if guestLan.phase != .connected && guestLan.phase != .reconnecting && guestLan.phase != .authenticating {
          Text(guestLan.status)
            .font(.system(size: 12 * fontScale))
            .foregroundStyle(AniCePalette.secondaryText(colorScheme))
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .padding(24)
    }
    .frame(minWidth: 420, idealWidth: 460, maxHeight: 620)
    .preferredColorScheme(colorScheme)
    .background(AniCePalette.surface(colorScheme))
    .foregroundStyle(AniCePalette.primaryText(colorScheme))
    .tint(AniCePalette.primaryText(colorScheme))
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
  var workspaceHeader: Bool = false
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @AppStorage("ui.nativeGlass") private var nativeGlass = true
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

  private var statusLabel: String {
    switch guestLan.state {
    case "Secured": "Connected"
    case "Connecting": "Connecting"
    case "Draining": "Expiring"
    default: guestLan.phase == .reconnecting ? "Reconnecting" : "Disconnected"
    }
  }

  private var sendDisabled: Bool {
    !guestTransfer.peerConnected || !guestTransfer.peerCompatible || guestTransfer.preparing || guestTransfer.isBusy || guestLan.draining
  }

  var body: some View {
    VStack(alignment: .leading, spacing: compact ? 8 : workspaceHeader ? 8 : 6) {
      if compact {
        compactHeader
      } else if workspaceHeader {
        workspaceSummaryHeader
      } else {
        overviewHeader
      }

      if guestLan.state == "Secured" || guestLan.state == "Draining" {
        if compact {
          HStack(spacing: 8) {
            Button { promptAndSendTransferFiles(model: guestTransfer) } label: {
              compactPill(title: "Send files", symbol: "paperplane", disabled: sendDisabled)
            }
            .buttonStyle(AniCeHoverButtonStyle())
            .disabled(sendDisabled)

            Button {
              draftText = ""
              showingTextPopover = true
            } label: {
              compactPill(title: "Send text", symbol: "doc.on.clipboard", disabled: guestLan.draining)
            }
            .buttonStyle(AniCeHoverButtonStyle())
            .disabled(guestLan.draining)
            .popover(isPresented: $showingTextPopover) {
              sendTextPopover
            }
          }
        } else {
          HStack(spacing: 8) {
            Button { promptAndSendTransferFiles(model: guestTransfer) } label: {
              Label {
                Text("Send files")
                  .foregroundStyle(AniCePalette.primaryText(colorScheme).opacity(colorScheme == .dark ? 0.86 : 0.95))
              } icon: {
                Image(systemName: "arrow.up.doc")
                  .foregroundStyle(AniCePalette.secondaryText(colorScheme))
              }
              .padding(.horizontal, 4)
            }
            .buttonStyle(AniCeButtonStyle(compact: true))
            .disabled(sendDisabled)

            Button {
              draftText = ""
              showingTextPopover = true
            } label: {
              Label {
                Text("Send text")
                  .foregroundStyle(AniCePalette.primaryText(colorScheme).opacity(colorScheme == .dark ? 0.86 : 0.95))
              } icon: {
                Image(systemName: "doc.on.clipboard")
                  .foregroundStyle(AniCePalette.secondaryText(colorScheme))
              }
              .padding(.horizontal, 4)
            }
            .buttonStyle(AniCeButtonStyle(compact: true))
            .disabled(guestLan.draining)
            .popover(isPresented: $showingTextPopover) {
              sendTextPopover
            }
          }
        }
      } else {
        Text(guestLan.status)
          .font(.system(size: 12 * fontScale))
          .foregroundStyle(AniCePalette.secondaryText(colorScheme))
          .lineLimit(2)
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
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, compact ? 8 : 0)
    .padding(.bottom, compact ? 0 : workspaceHeader ? 16 : 12)
    .overlay(alignment: .bottom) {
      if !compact { Divider() }
    }
  }

  private func statusLine(color: Color) -> some View {
    HStack(spacing: 6) {
      Text(statusLabel)
      if guestLan.state == "Secured" {
        Text(Image(systemName: "wifi")).baselineOffset(1)
      }
      Text("·").foregroundStyle(color.opacity(0.6))
      Text("Temporary · \(timeLabel)").foregroundStyle(color.opacity(0.85))
    }
    .foregroundStyle(color)
  }

  private func compactPill(title: String, symbol: String, disabled: Bool) -> some View {
    HStack(spacing: 6) {
      Image(systemName: symbol)
        .font(.system(size: 11 * fontScale))
        .foregroundStyle(AniCePalette.secondaryText(colorScheme).opacity(disabled ? 0.45 : 0.85))
      Text(title)
        .font(.system(size: 11.5 * fontScale, weight: .medium))
        .foregroundStyle(AniCePalette.primaryText(colorScheme).opacity(disabled ? 0.45 : (colorScheme == .dark ? 0.82 : 0.90)))
        .lineLimit(1)
    }
    .frame(maxWidth: .infinity)
    .padding(.horizontal, 9).padding(.vertical, 5)
    .background(
      AniCePalette.primaryText(colorScheme).opacity(colorScheme == .dark ? 0.05 : 0.04),
      in: RoundedRectangle(cornerRadius: 6)
    )
    .overlay {
      RoundedRectangle(cornerRadius: 6)
        .stroke(AniCePalette.separator(colorScheme).opacity(0.65), lineWidth: 0.75)
    }
  }

  private var compactHeader: some View {
    HStack(alignment: .center, spacing: 8) {
      VStack(alignment: .leading, spacing: 3) {
        Text(peerName)
          .font(.subheadline.weight(.medium))
          .lineLimit(1)
        statusLine(color: guestLan.state == "Secured" ? AniCePalette.success(colorScheme) : AniCePalette.secondaryText(colorScheme))
          .font(.caption)
      }
      Spacer(minLength: 4)
      Button { guestLan.endSession(reason: "Ended by user.") } label: {
        Text("End")
          .font(.caption.weight(.medium))
          .foregroundStyle(AniCePalette.secondaryText(colorScheme).opacity(0.88))
          .padding(.horizontal, 8).padding(.vertical, 4)
          .background(
            AniCePalette.primaryText(colorScheme).opacity(colorScheme == .dark ? 0.05 : 0.04),
            in: RoundedRectangle(cornerRadius: 6)
          )
          .overlay {
            RoundedRectangle(cornerRadius: 6)
              .stroke(AniCePalette.separator(colorScheme).opacity(0.65), lineWidth: 0.75)
          }
      }
      .buttonStyle(AniCeHoverButtonStyle())
    }
  }

  private var workspaceSummaryHeader: some View {
    HStack(spacing: 16) {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 8) {
          Image(systemName: "iphone")
            .foregroundStyle(AniCePalette.secondaryText(colorScheme))
            .accessibilityHidden(true)
          Text(peerName)
            .font(.system(size: 15, weight: .medium))
            .lineLimit(1)
        }
        statusLine(color: AniCePalette.secondaryText(colorScheme))
          .font(.callout)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      Button { guestLan.endSession(reason: "Ended by user.") } label: {
        Text("End")
          .foregroundStyle(AniCePalette.secondaryText(colorScheme))
          .padding(.horizontal, 4)
      }
      .buttonStyle(AniCeButtonStyle(compact: true))
    }
  }

  private var overviewHeader: some View {
    HStack(spacing: 16) {
      Image(systemName: "iphone")
        .font(.system(size: 24))
        .foregroundStyle(AniCePalette.secondaryText(colorScheme))
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 6) {
        Text(peerName)
          .font(.system(size: 14, weight: .medium))
          .lineLimit(1)
        statusLine(color: AniCePalette.secondaryText(colorScheme))
          .font(.callout)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      Button { guestLan.endSession(reason: "Ended by user.") } label: {
        Text("End")
          .foregroundStyle(AniCePalette.secondaryText(colorScheme))
          .padding(.horizontal, 4)
      }
      .buttonStyle(AniCeButtonStyle(compact: true))
    }
    .padding(.top, 10)
    .padding(.bottom, 2)
  }

  private var sendTextPopover: some View {
    let trimmed = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
    let useNativeGlass = nativeGlass && !reduceTransparency
    return VStack(alignment: .leading, spacing: 10) {
      Text("Send text to \(peerName)").font(.headline)
      TextField("Paste or type text…", text: $draftText, axis: .vertical)
        .textFieldStyle(.plain)
        .lineLimit(2...5)
        .padding(8)
        .frame(width: 260)
        .background(
          AniCePalette.primaryText(colorScheme).opacity(colorScheme == .dark ? 0.07 : 0.05),
          in: RoundedRectangle(cornerRadius: 8)
        )
        .overlay {
          RoundedRectangle(cornerRadius: 8)
            .stroke(AniCePalette.separator(colorScheme).opacity(0.65), lineWidth: 0.75)
        }
      HStack {
        Button(trimmed.isEmpty ? "Send Mac clipboard" : "Send") {
          guestClipboard.send(pasted: trimmed.isEmpty ? nil : trimmed)
          showingTextPopover = false
        }
        .buttonStyle(AniCeButtonStyle(prominent: true, compact: true))
        Button("Cancel") { showingTextPopover = false }
          .buttonStyle(AniCeButtonStyle(compact: true))
      }
    }
    .padding(14)
    .foregroundStyle(AniCePalette.primaryText(colorScheme))
    .background {
      if !useNativeGlass {
        AniCePalette.surface(colorScheme)
      }
    }
    .environment(\.aniCeGlassButtons, true)
    .aniCeAppearance()
  }
}
