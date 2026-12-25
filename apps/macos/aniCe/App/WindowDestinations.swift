// SPDX-License-Identifier: GPL-3.0-or-later
// Composes the device overview, nested management and settings through application-scoped owners.
import SwiftUI
import AppKit
import ServiceManagement
import UserNotifications

protocol LaunchAtLoginServing {
  var status: SMAppService.Status { get }
  var isInApplications: Bool { get }
  func register() throws
  func unregister() throws
  func openLoginItemsSettings()
}

private struct SystemLaunchAtLoginService: LaunchAtLoginServing {
  var status: SMAppService.Status { SMAppService.mainApp.status }
  var isInApplications: Bool { Bundle.main.bundleURL.path.hasPrefix("/Applications/") }
  func register() throws { try SMAppService.mainApp.register() }
  func unregister() throws { try SMAppService.mainApp.unregister() }
  func openLoginItemsSettings() { SMAppService.openSystemSettingsLoginItems() }
}

@Observable @MainActor final class LaunchAtLoginModel {
  private let service: any LaunchAtLoginServing
  private(set) var status: SMAppService.Status
  private(set) var errorMessage: String?

  init(service: any LaunchAtLoginServing = SystemLaunchAtLoginService()) {
    self.service = service
    self.status = IdentityView.isTesting && service is SystemLaunchAtLoginService ? .notRegistered : service.status
  }

  var isEnabled: Bool { status == .enabled }
  var isRegistered: Bool { status == .enabled || status == .requiresApproval }

  func refresh() {
    guard !(IdentityView.isTesting && service is SystemLaunchAtLoginService) else { return }
    status = service.status
  }

  func setEnabled(_ enabled: Bool) {
    errorMessage = nil
    do {
      if enabled { try service.register() }
      else { try service.unregister() }
      status = service.status
    } catch {
      status = service.status
      if enabled && status == .requiresApproval {
        errorMessage = nil
      } else if enabled && !service.isInApplications {
        errorMessage = "Move aniCe to Applications to open automatically at login."
      } else {
        errorMessage = error.localizedDescription
      }
    }
  }

  func openLoginItemsSettings() {
    service.openLoginItemsSettings()
  }
}

struct MacPermissionSummary: View {
  let clipboard: MacClipboardModel
  let notifications: UNAuthorizationStatus?
  let showGranted: Bool
  var audioCapturePrepared: Bool = false
  var screenRecordingAllowed: Bool = true
  var onRequestScreenRecording: (() -> Void)? = nil
  var onPermissionsChanged: () -> Void = {}
  @State private var requestingNotifications = false
  @State private var notificationError: String?
  @Environment(\.colorScheme) private var scheme
  @AppStorage("ui.fontScale") private var fontScale = 1.0

  static func notificationsAllowed(_ status: UNAuthorizationStatus?) -> Bool {
    status == .authorized || status == .provisional
  }

  private var notificationStatus: String {
    switch notifications {
    case .authorized?, .provisional?: "Allowed"
    case .denied?: "Not allowed"
    case .notDetermined?: "Not requested"
    case nil: "Checking"
    default: "Unavailable"
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      if showGranted || notifications != nil && !Self.notificationsAllowed(notifications) {
        permission("Notifications", status: notificationStatus,
          purpose: "Show phone alerts, Messages, Find Device, transfers and updates.")
        if notifications == .notDetermined {
          Button("Allow notifications") {
            guard !requestingNotifications else { return }
            requestingNotifications = true
            notificationError = nil
            Task {
              defer { requestingNotifications = false }
              do { _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
              catch { notificationError = "Notification access could not be requested. Open notification settings." }
              onPermissionsChanged()
            }
          }.buttonStyle(AniCeButtonStyle()).disabled(requestingNotifications)
        } else if notifications != nil, !Self.notificationsAllowed(notifications) {
          Button("Notification settings") {
            openSettings("x-apple.systempreferences:com.apple.Notifications-Settings.extension")
          }.buttonStyle(AniCeButtonStyle())
        }
        if let notificationError {
          Text(notificationError).font(.system(size: 12 * fontScale))
            .foregroundStyle(AniCePalette.error(scheme)).fixedSize(horizontal: false, vertical: true)
          Button("Notification settings") {
            openSettings("x-apple.systempreferences:com.apple.Notifications-Settings.extension")
          }.buttonStyle(AniCeButtonStyle())
        }
      }
      if showGranted || !clipboard.automaticAccessAllowed {
        permission("Automatic pasteboard reading",
          status: clipboard.automaticAccessAllowed ? "Available" : "Not allowed",
          purpose: "Read copied text for enabled history or automatic sharing.")
        if !clipboard.automaticAccessAllowed {
          Button("Pasteboard settings") {
            openSettings("x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension")
          }.buttonStyle(AniCeButtonStyle())
        }
      }
      if showGranted || !screenRecordingAllowed {
        permission("Screen Recording",
          status: screenRecordingAllowed ? "Allowed" : "Not allowed",
          purpose: "Capture Mac full-screen screenshots from Desk Deck.")
        if !screenRecordingAllowed {
          let actions = Group {
            if let onRequestScreenRecording {
              Button("Request Screen Recording") { onRequestScreenRecording() }
                .buttonStyle(AniCeButtonStyle())
            }
            Button("Screen Recording settings") {
              openSettings("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
            }.buttonStyle(AniCeButtonStyle())
          }
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { actions }
            VStack(alignment: .leading, spacing: 8) { actions }
          }
          Text("If already allowed in System Settings, restart aniCe once.")
            .font(.system(size: 12 * fontScale))
            .foregroundStyle(AniCePalette.secondaryText(scheme))
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      if showGranted {
        permission("System audio recording",
          status: audioCapturePrepared ? "Prepared this session" : "On demand",
          purpose: "Captures Mac system audio for Audio Sharing (Mac → Phone). Requested when you prepare audio in Audio Sharing.")
        permission("Login Keychain",
          status: "System prompt",
          purpose: "Stores this Mac’s identity signing key for pairing and encrypted sessions. macOS may prompt when opening aniCe or connecting—choose Always Allow; updates with a new signature can prompt again.")
      }
    }
  }
  private func permission(_ title: String, status: String, purpose: String) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(alignment: .firstTextBaseline, spacing: 12) {
        Text(title)
        Spacer(minLength: 8)
        Text(status).foregroundStyle(AniCePalette.secondaryText(scheme))
          .fixedSize(horizontal: true, vertical: false)
      }
      if showGranted {
        Text(purpose).font(.system(size: 12 * fontScale))
          .foregroundStyle(AniCePalette.secondaryText(scheme))
          .fixedSize(horizontal: false, vertical: true)
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
  private func openSettings(_ address: String) {
    if let url = URL(string: address) { NSWorkspace.shared.open(url) }
  }
}

struct AboutFeedbackLinks: View {
  var reportURL: URL
  var fontScale: Double = 1.0
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 12) {
        reportTitle
        Spacer(minLength: 12)
        actions
      }
      VStack(alignment: .leading, spacing: 0) {
        reportTitle
        actions.frame(maxWidth: .infinity, alignment: .trailing)
      }
    }
    .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
    .overlay(alignment: .bottom) { AniCePalette.separator(colorScheme).frame(height: 0.5) }
  }

  private var reportTitle: some View {
    Link(destination: reportURL) {
      Text("Report an issue").font(.system(size: 13 * fontScale))
        .foregroundStyle(AniCePalette.primaryText(colorScheme)).fixedSize()
        .frame(minHeight: 36).contentShape(Rectangle())
    }
    .buttonStyle(AniCeHoverButtonStyle())
    .accessibilityLabel("Report an issue")
  }

  private var actions: some View {
    HStack(spacing: 8) {
      Link(destination: reportURL) {
        Label("GitHub form", systemImage: "arrow.up.right")
          .font(.system(size: 12 * fontScale)).fixedSize()
          .padding(.horizontal, 4).frame(minHeight: 36).contentShape(Rectangle())
      }
      .buttonStyle(AniCeHoverButtonStyle())
      .accessibilityLabel("GitHub issue form")
      Link(destination: IssueReport.emailURL) {
        Label("Email", systemImage: "envelope")
          .font(.system(size: 12 * fontScale)).fixedSize()
          .padding(.horizontal, 4).frame(minHeight: 36).contentShape(Rectangle())
      }
      .buttonStyle(AniCeHoverButtonStyle())
      .accessibilityLabel("Email aniCe")
      .help("Email anish.creations.hq@gmail.com")
    }
    .foregroundStyle(AniCePalette.secondaryText(colorScheme)).fixedSize()
  }
}

struct AboutSupportLinks: View {
  var fontScale: Double = 1.0
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    VStack(spacing: 0) {
      Link(destination: AniCeSupport.url) {
        HStack(spacing: 6) {
          Image(systemName: "heart").font(.system(size: 13 * fontScale, weight: .semibold)).accessibilityHidden(true)
          AniCeWordmark(size: 13 * fontScale, weight: .semibold, prefix: "Support ", suffix: " :)")
            .multilineTextAlignment(.center)
        }
        .foregroundStyle(AniCePalette.secondaryText(colorScheme))
        .padding(.horizontal, 8).padding(.vertical, 4)
        .frame(minHeight: 32)
        .contentShape(Rectangle())
      }
      .buttonStyle(AniCeHoverButtonStyle())
      .accessibilityIdentifier("about.support")
      .accessibilityLabel("Support aniCe")
      .help("Support aniCe")

      Link(destination: URL(string: "https://github.com/anisharyal09/aniCe")!) {
        AniCeWordmark(size: 12 * fontScale, weight: .regular, prefix: "☆ Star ", suffix: " on GitHub")
          .foregroundStyle(AniCePalette.secondaryText(colorScheme))
          .multilineTextAlignment(.center)
          .fixedSize(horizontal: false, vertical: true)
          .padding(.horizontal, 8).padding(.vertical, 4)
          .frame(minHeight: 32)
          .contentShape(Rectangle())
      }
      .buttonStyle(AniCeHoverButtonStyle())
      .accessibilityIdentifier("about.star")
      .accessibilityLabel("Star aniCe on GitHub")
      .help("Open aniCe on GitHub to star the repository")
    }
    .frame(maxWidth: .infinity)
  }
}

extension MainWindowView {
  @ViewBuilder var homeContent: some View {
    GeometryReader { geometry in
      let activityWidth = geometry.size.width - 56
      AniCeScrollView {
        VStack(alignment: .leading, spacing: 20) {
          Text("Overview").font(.system(size: 20 * fontScale, weight: .medium))
          if pairing.hasTrustedAndroid {
            MacSessionView(peers: pairing.peers, model: session, lan: lan,
              connectionPause: connectionPause, phonePower: phonePower,
              details: $navigation.details, diagnostics: $navigation.diagnostics, workspaceHeader: true,
              focusedPeer: navigation.focusedPeer, discovery: discovery,
              canDiscover: !pairing.active && !session.allowing, automaticEnabled: !pairing.active,
              onManageDevices: { navigation.show(.devices) },
              onOpenDevice: { navigation.show(.devices, peer: $0) })
            HomeFeatureAccess(
              onOpen: { navigation.openFeature($0) },
              onBrowse: { navigation.show(.features) })
          } else {
            VStack(alignment: .leading, spacing: 12) {
              Text("Connect your Android phone").font(.title3.weight(.semibold))
              Text("Open aniCe on your Android phone and bring it close. Confirm the matching code on both screens. Use Add device for QR or manual-code pairing.")
                .font(.callout).foregroundStyle(AniCePalette.secondaryText(colorScheme))
              Button("Add device") { navigation.show(.devices, route: .pairing) }.buttonStyle(AniCeButtonStyle())
            }
          }
          if let guestLan, let guestTransfer, let guestClipboard, guestLan.phase != .idle {
            MacGuestSessionRow(guestLan: guestLan, guestTransfer: guestTransfer, guestClipboard: guestClipboard, workspaceHeader: true)
          }
          if transfer.pendingOffer != nil {
            TransferView(model: transfer, peers: pairing.peers, overview: true, open: { navigation.openFeature(.files) })
          }
          if pairing.hasTrustedAndroid {
            HStack(spacing: 8) {
              let primaryReady = transfer.peerConnected && transfer.peerCompatible && !transfer.preparing && transfer.state == .idle
              let guestReady = guestTransfer.map { $0.peerConnected && $0.peerCompatible && !$0.preparing && $0.state == .idle && guestLan?.draining != true } ?? false
              Button {
                if primaryReady && guestReady, let guestTransfer {
                  let pName = session.authenticatedPeer?.displayName ?? lan.authenticatedPeer?.displayName ?? "Primary"
                  let gName = guestLan?.authenticatedPeer?.deviceName ?? "Guest"
                  switch MacSendTargetChoice.choose(actionTitle: "Send files", primaryName: pName, guestName: gName) {
                  case .primary: promptAndSendTransferFiles(model: transfer)
                  case .guest: promptAndSendTransferFiles(model: guestTransfer)
                  case nil: break
                  }
                } else if primaryReady {
                  promptAndSendTransferFiles(model: transfer)
                } else if let guestTransfer, guestReady {
                  promptAndSendTransferFiles(model: guestTransfer)
                }
              } label: {
                Label("Send files…", systemImage: "arrow.up.doc")
              }.buttonStyle(AniCeButtonStyle()).controlSize(.small)
                .disabled(!primaryReady && !guestReady)
              ClipboardSendButton(model: clipboard)
            }
            if clipboard.status != "Ready to share text" && clipboard.status != "Confirm sending sensitive text" {
              Text(clipboard.status).font(.caption).foregroundStyle(AniCePalette.secondaryText(colorScheme))
            }
          }
          let isResult: Bool = switch transfer.state {
          case .completed, .rejected, .failed, .cancelled: true
          default: false
          }
          homeActivities(isResult: isResult, availableWidth: activityWidth)
          if clipboard.recent != nil {
            Text("Recent").font(.callout).foregroundStyle(AniCePalette.secondaryText(colorScheme))
            ClipboardActivityView(model: clipboard, compact: true, open: { navigation.openFeature(.clipboard) })
          }
        }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
          .transferFileDropTarget(model: transfer, cornerRadius: 0)
      }
    }
  }

  @ViewBuilder private func homeActivities(isResult: Bool, availableWidth: CGFloat) -> some View {
    VStack(alignment: .leading, spacing: 20) {
      // Surface active audio, built-in mirroring, and scrcpy sessions with inline Stop controls on Overview.
      if audioSharing.active || phoneAudio.active {
        let reverse = phoneAudio.active
        homeLiveActivityRow(
          symbol: AppFeature.audioSharing.symbol,
          title: reverse ? "Audio Sharing · Phone → Mac" : "Audio Sharing · Mac → Phone",
          subtitle: reverse ? phoneAudio.status : audioSharing.status,
          open: { navigation.openFeature(.audioSharing) },
          stop: { if reverse { phoneAudio.stop() } else { audioSharing.stop() } }
        )
      }
      if screenMirroring.active {
        homeLiveActivityRow(
          symbol: AppFeature.screenMirroring.symbol,
          title: "Screen Mirroring",
          subtitle: screenMirroring.peer.map { "\($0.displayName) · \(screenMirroring.status)" } ?? screenMirroring.status,
          open: { navigation.openFeature(.screenMirroring) },
          stop: { screenMirroring.stop() }
        )
      }
      if !advanced.runningSerials.isEmpty {
        let runningNames = advanced.devices
          .filter { advanced.runningSerials.contains($0.serial) }
          .map(\.displayName)
        let count = advanced.runningSerials.count
        let subtitle = runningNames.isEmpty
          ? "Mirroring \(count) \(count == 1 ? "device" : "devices")"
          : "\(runningNames.joined(separator: ", ")) · Active"
        homeLiveActivityRow(
          symbol: AppFeature.screenMirroring.symbol,
          title: "Screen Mirroring · scrcpy",
          subtitle: subtitle,
          open: { navigation.openFeature(.screenMirroring) },
          stop: {
            for serial in advanced.runningSerials {
              advanced.stopMirroring(serial: serial)
            }
          }
        )
      }
      if availableWidth >= 720 {
        let showPlayback = playback.showOnMac && playback.compactVisible
        let showFileTransfer = pairing.hasTrustedAndroid && transfer.pendingOffer == nil && !isResult
        if showPlayback || showFileTransfer {
          HStack(alignment: .top, spacing: 16) {
            if showPlayback {
              MediaView(model: playback, compact: true, overview: true, origin: identity.local?.identity.deviceName,
                visible: playback.mainVisible, open: { navigation.openFeature(.playback) })
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if showPlayback && showFileTransfer {
              Rectangle()
                .fill(AniCePalette.separator(colorScheme))
                .frame(width: 1)
                .frame(maxHeight: .infinity)
            }
            if showFileTransfer {
              homeFileTransferActivity()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
          }.frame(maxWidth: .infinity, alignment: .leading)
        }
      } else {
        if playback.showOnMac && playback.compactVisible {
          MediaView(model: playback, compact: true, overview: true, origin: identity.local?.identity.deviceName,
            visible: playback.mainVisible, open: { navigation.openFeature(.playback) })
        }
        if pairing.hasTrustedAndroid && transfer.pendingOffer == nil && !isResult {
          homeFileTransferActivity()
        }
      }
      if isResult { TransferView(model: transfer, peers: pairing.peers, overview: true, open: { navigation.openFeature(.files) }) }
    }
  }

  private func homeLiveActivityRow(
    symbol: String,
    title: String,
    subtitle: String,
    open: @escaping () -> Void,
    stop: @escaping () -> Void
  ) -> some View {
    HStack(spacing: 12) {
      Button(action: open) {
        HStack(spacing: 10) {
          Image(systemName: symbol)
            .font(.system(size: 16 * fontScale))
            .foregroundStyle(AniCePalette.accent(colorScheme))
          VStack(alignment: .leading, spacing: 2) {
            Text(title)
              .font(.system(size: 14 * fontScale, weight: .medium))
              .foregroundStyle(AniCePalette.primaryText(colorScheme))
            Text(subtitle)
              .font(.callout)
              .foregroundStyle(AniCePalette.secondaryText(colorScheme))
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(AniCeHoverButtonStyle())
      Button("Stop", action: stop)
        .buttonStyle(AniCeButtonStyle(compact: true))
    }
  }

  @ViewBuilder private func homeFileTransferActivity() -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HomeTransferHeading { navigation.openFeature(.files) }
      if transfer.state == .idle && !transfer.preparing {
        HStack(spacing: 16) {
          Image(systemName: "arrow.up.to.line").font(.system(size: 24)).foregroundStyle(AniCePalette.secondaryText(colorScheme))
          VStack(alignment: .leading, spacing: 6) {
            Text("Send files").font(.system(size: 14 * fontScale, weight: .medium))
            Text(transfer.connectedAndroidRecipient.map { "Drop files here to send to " + $0.displayName } ?? "Connect a compatible Android phone to send files")
              .font(.callout).foregroundStyle(AniCePalette.secondaryText(colorScheme))
          }
          Spacer(minLength: 12)
          Button("Choose files") { promptAndSendTransferFiles(model: transfer) }
            .buttonStyle(AniCeButtonStyle()).disabled(!transfer.peerConnected || !transfer.peerCompatible)
        }.padding(24).frame(maxWidth: .infinity, minHeight: 104, alignment: .leading)
          .overlay { RoundedRectangle(cornerRadius: 8).stroke(AniCePalette.separator(colorScheme), style: StrokeStyle(lineWidth: 1, dash: [4, 3])) }
          .transferFileDropTarget(model: transfer, cornerRadius: 8)
        if let dropStatus = transfer.dropStatus {
          Text(dropStatus).font(.caption).foregroundStyle(AniCePalette.secondaryText(colorScheme))
        }
      } else { TransferView(model: transfer, peers: pairing.peers, overview: true) }
    }
  }

  @ViewBuilder var devicesContent: some View {
    AniCeScrollView {
      VStack(alignment: .leading, spacing: 4) {
        ViewThatFits(in: .horizontal) {
          HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
              Text("Devices").font(.system(size: 20 * fontScale, weight: .medium))
              Text("Connection and trust.").font(.callout).foregroundStyle(AniCePalette.secondaryText(colorScheme))
            }
            Spacer()
            HStack(spacing: 8) {
              if let guestLan, guestLan.phase == .idle {
                Button { showingGuestSetup = true } label: {
                  Label("Temporary device", systemImage: "clock")
                }
                .buttonStyle(AniCeButtonStyle())
              }
              Button { navigation.show(.devices, route: .pairing) } label: { Label("Add device", systemImage: "plus") }
                .buttonStyle(AniCeButtonStyle())
            }
          }
          VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
              Text("Devices").font(.system(size: 20 * fontScale, weight: .medium))
              Text("Connection and trust.").font(.callout).foregroundStyle(AniCePalette.secondaryText(colorScheme))
            }
            HStack(spacing: 8) {
              if let guestLan, guestLan.phase == .idle {
                Button { showingGuestSetup = true } label: {
                  Label("Temporary device", systemImage: "clock")
                }
                .buttonStyle(AniCeButtonStyle())
              }
              Button { navigation.show(.devices, route: .pairing) } label: { Label("Add device", systemImage: "plus") }
                .buttonStyle(AniCeButtonStyle())
            }
          }
        }
          if let guestLan, let guestTransfer, let guestClipboard, guestLan.phase != .idle {
            MacGuestSessionRow(guestLan: guestLan, guestTransfer: guestTransfer, guestClipboard: guestClipboard)
          }
          let phones = pairing.peers.filter { $0.peer.platform == "android" }
          let primary = ConnectionPresentation.primaryPeers(phones) { record in
            let bluetooth = session.authenticatedPeer ?? session.selectedPeer
            return (session.state == "Secured" && bluetooth?.deviceId == record.peer.deviceId && bluetooth?.fingerprint == record.peer.fingerprint)
              || (lan.state == "Secured" && lan.authenticatedPeer?.deviceId == record.peer.deviceId && lan.authenticatedPeer?.fingerprint == record.peer.fingerprint)
          }
          ForEach(primary) { record in
            MacSessionView(peers: pairing.peers, model: session, lan: lan,
              connectionPause: connectionPause, phonePower: phonePower,
              details: Binding(get: { navigation.details && navigation.focusedPeer == record.peer.deviceId },
                set: { navigation.focusedPeer = record.peer.deviceId; navigation.details = $0 }),
              diagnostics: $navigation.diagnostics, focusedPeer: record.peer.deviceId, discovery: discovery,
               canDiscover: !pairing.active && !session.allowing, automaticEnabled: !pairing.active,
               onManageDevices: { navigation.show(.devices, route: .pairing) },
               onRenamePeer: { nicknamePeer = $0 })
          }
          if pairing.hasTrustedAndroid || pairing.trustRecoveryNeeded {
            DisclosureGroup("Trust and saved devices") {
              MacPairingView(model: pairing, showPairingControls: false, identityModel: identity)
            }.font(.callout).frame(minHeight: 36, alignment: .leading).padding(.top, 8)
          }

        Divider()
        Button { showingLocalIdentity = true } label: {
          HStack(spacing: 12) {
            Image(systemName: "laptopcomputer").font(.title3).accessibilityHidden(true)
            Text("This device")
            Text(identity.local?.identity.deviceName ?? "This Mac").foregroundStyle(AniCePalette.secondaryText(colorScheme))
            Spacer()
            Image(systemName: "chevron.forward").accessibilityHidden(true)
          }.frame(minHeight: 36).contentShape(Rectangle())
         }.buttonStyle(AniCeHoverButtonStyle())
           .contextMenu { Button("Edit name…") { editingLocalName = true } }
           .highPriorityGesture(LongPressGesture().onEnded { _ in editingLocalName = true })
           .accessibilityAction(named: "Edit device name") { editingLocalName = true }
      }.padding(28).frame(maxWidth: .infinity, alignment: .leading)
    }
    .sheet(isPresented: $showingGuestSetup) {
      if let guestLan {
        MacGuestSetupSheet(guestLan: guestLan)
      }
    }
    .sheet(isPresented: Binding(get: { navigation.deviceRoute == .pairing }, set: { if !$0 { navigation.show(.devices) } })) {
      AniCeScrollView {
        VStack(alignment: .leading, spacing: 20) {
          HStack {
            Text("Pair a device").font(.system(size: 20 * fontScale, weight: .medium))
            Spacer()
            Button { navigation.show(.devices) } label: { Image(systemName: "xmark") }
              .buttonStyle(AniCeHoverButtonStyle()).accessibilityLabel("Close pairing")
          }
          Toggle("Reconnect automatically", isOn: Binding(
            get: { navigation.automaticAfterPairing && navigation.automaticLanAfterPairing },
            set: { navigation.automaticAfterPairing = $0; navigation.automaticLanAfterPairing = $0 }))
            .toggleStyle(.checkbox).aniCeControlFeedback(feedbackPadding: 3).disabled(pairing.phase == "paired")
          MacPairingView(model: pairing, embedded: true, showTrustedDevices: false, identityModel: identity)
          if !pairing.nearbyEnabled {
            HStack {
              Spacer()
              Button("Cancel") { pairing.cancel(); navigation.show(.devices) }
                .buttonStyle(AniCeButtonStyle()).keyboardShortcut(.cancelAction)
            }
          }
        }.padding(24)
      }.frame(minWidth: 400, idealWidth: 460, maxHeight: 680)
        .preferredColorScheme(colorScheme).background(AniCePalette.surface(colorScheme))
        .foregroundStyle(AniCePalette.primaryText(colorScheme))
    }
  }
  var aboutContent: some View {
    AniCeScrollView {
      VStack(alignment: .leading, spacing: 16) {
        Text("About").font(.system(size: 18 * fontScale, weight: .medium))
        Text("Connect Android and Mac seamlessly, like never before.")
          .font(.system(size: 14 * fontScale, weight: .regular))
          .foregroundStyle(AniCePalette.secondaryText(colorScheme))
        VStack(spacing: 0) {
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
              aboutMark
              AniCeWordmark(size: 18 * fontScale, weight: .semibold)
              Spacer(minLength: 8)
              aboutProductDetails(alignment: .trailing)
            }
            VStack(alignment: .leading, spacing: 6) {
              HStack(spacing: 12) {
                aboutMark
                AniCeWordmark(size: 18 * fontScale, weight: .semibold)
              }
              aboutProductDetails(alignment: .leading).padding(.leading, 32)
            }
          }
          .padding(.vertical, 16)
          .overlay(alignment: .bottom) { AniCePalette.separator(colorScheme).frame(height: 0.5) }
          aboutLink("Website", detail: "getanice.app", destination: "https://getanice.app")
          aboutLink("Source code", detail: "GitHub", destination: "https://github.com/anisharyal09/aniCe")
          aboutLink("License", detail: "GPL-3.0-or-later", destination: "https://github.com/anisharyal09/aniCe/blob/main/LICENSE")
          AboutFeedbackLinks(reportURL: IssueReport.currentURL, fontScale: fontScale)
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
              Text("Reach out").font(.system(size: 13 * fontScale)).fixedSize()
              Spacer(minLength: 12)
              aboutContactLinks
            }
            VStack(alignment: .trailing, spacing: 4) {
              Text("Reach out").font(.system(size: 13 * fontScale))
                .frame(maxWidth: .infinity, alignment: .leading)
              aboutContactLinks
            }
          }
          .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
          .overlay(alignment: .bottom) { AniCePalette.separator(colorScheme).frame(height: 0.5) }
        }
        .frame(maxWidth: 660, alignment: .leading)

        VStack(alignment: .leading, spacing: 14) {
          Text("No account needed to connect your devices. No telemetry. Updates and issue reports use GitHub.")
            .font(.system(size: 13 * fontScale))
            .foregroundStyle(AniCePalette.secondaryText(colorScheme))
            .fixedSize(horizontal: false, vertical: true)

          AboutSupportLinks(fontScale: fontScale)
        }
        .padding(.top, 4)
        .frame(maxWidth: 660, alignment: .leading)
      }
      .frame(maxWidth: 660, alignment: .leading).padding(24)
      .frame(maxWidth: .infinity, alignment: .center)
    }
  }

  private var aboutContactLinks: some View {
    HStack(spacing: 8) {
      Link(destination: URL(string: "https://github.com/anisharyal09")!) {
        HStack(spacing: 4) {
          Text("@anisharyal09").font(.system(size: 13 * fontScale))
          Image(systemName: "arrow.up.right").font(.system(size: 11)).accessibilityHidden(true)
        }.frame(minHeight: 36).contentShape(Rectangle())
      }
      .buttonStyle(AniCeHoverButtonStyle()).accessibilityLabel("GitHub profile, @anisharyal09")
      aboutProfileLinks
    }.foregroundStyle(AniCePalette.secondaryText(colorScheme)).fixedSize()
  }

  private var aboutProfileLinks: some View {
    HStack(spacing: 2) {
      Link(destination: URL(string: "https://x.com/anisharyal09")!) {
        ZStack {
          Path { path in
            path.move(to: CGPoint(x: 3, y: 2)); path.addLines([CGPoint(x: 7.2, y: 2), CGPoint(x: 21, y: 22), CGPoint(x: 16.8, y: 22)]); path.closeSubpath()
            path.move(to: CGPoint(x: 5.4, y: 3.4)); path.addLines([CGPoint(x: 6.4, y: 3.4), CGPoint(x: 18.6, y: 20.6), CGPoint(x: 17.6, y: 20.6)]); path.closeSubpath()
          }.fill(style: FillStyle(eoFill: true))
          Path { path in
            path.move(to: CGPoint(x: 19.2, y: 2)); path.addLines([CGPoint(x: 21.6, y: 2), CGPoint(x: 4.8, y: 22), CGPoint(x: 2.4, y: 22)]); path.closeSubpath()
          }.fill()
        }
        .frame(width: 24, height: 24).scaleEffect(0.67)
        .frame(width: 36, height: 36).contentShape(RoundedRectangle(cornerRadius: 7))
      }
      .buttonStyle(AniCeHoverButtonStyle()).accessibilityLabel("X profile").help("X profile")
      Link(destination: URL(string: "https://www.linkedin.com/in/anisharyal09/")!) {
        Text("in").font(.system(size: 14, weight: .bold))
          .frame(width: 36, height: 36).contentShape(RoundedRectangle(cornerRadius: 7))
      }
      .buttonStyle(AniCeHoverButtonStyle()).accessibilityLabel("LinkedIn profile").help("LinkedIn profile")
    }.foregroundStyle(AniCePalette.secondaryText(colorScheme)).fixedSize()
  }

  private var aboutVersion: String? {
    guard let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else { return nil }
    return "Version \(version)"
  }

  private var aboutMark: some View {
    Image("BrandMark").resizable().scaledToFit()
      .frame(width: 28, height: 28).accessibilityHidden(true)
  }

  private func aboutProductDetails(alignment: HorizontalAlignment) -> some View {
    VStack(alignment: alignment, spacing: 2) {
      Text("macOS + Android").font(.system(size: 13 * fontScale)).foregroundStyle(AniCePalette.secondaryText(colorScheme)).fixedSize(horizontal: true, vertical: false)
      if let version = aboutVersion { Text(version).font(.system(size: 12 * fontScale)).foregroundStyle(AniCePalette.secondaryText(colorScheme)).fixedSize(horizontal: true, vertical: false) }
    }
  }

  @ViewBuilder private func aboutLink(_ title: String, detail: String, destination: String, showSeparator: Bool = true) -> some View {
    if let url = URL(string: destination) {
      let hovered = hoveredAboutLink == title
      Link(destination: url) {
        HStack(spacing: 16) {
          Text(title).font(.system(size: 13 * fontScale)).foregroundStyle(AniCePalette.primaryText(colorScheme))
          Spacer()
          HStack(spacing: 8) {
            Text(detail).font(.system(size: 12 * fontScale)).fixedSize(horizontal: true, vertical: false).foregroundStyle(hovered ? AniCePalette.primaryText(colorScheme) : AniCePalette.secondaryText(colorScheme))
            Image(systemName: "arrow.up.right").font(.system(size: 11)).foregroundStyle(hovered ? AniCePalette.primaryText(colorScheme) : AniCePalette.secondaryText(colorScheme))
              .accessibilityHidden(true)
          }
        }
        .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(AniCeHoverButtonStyle())
      .onHover { isHovered in hoveredAboutLink = isHovered ? title : (hoveredAboutLink == title ? nil : hoveredAboutLink) }
      .animation(.easeOut(duration: 0.14), value: hovered)
      .overlay(alignment: .bottom) { if showSeparator { AniCePalette.separator(colorScheme).frame(height: 0.5) } }
      .accessibilityLabel("\(title), \(detail)")
    }
  }

  @ViewBuilder var settingsContent: some View {
    if navigation.settingsRoute == .about {
      aboutContent
    } else {
      Group {
        GeometryReader { geometry in
          AniCeScrollView {
            VStack(alignment: .leading, spacing: 0) {
              ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                  ForEach(MacSettingsCategory.allCases, id: \.self) { category in settingsCategoryButton(category) }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 110 * fontScale))]) {
                  ForEach(MacSettingsCategory.allCases, id: \.self) { category in settingsCategoryButton(category) }
                }
              }.padding(.bottom, 12)
              VStack(alignment: .leading, spacing: 0) {
                settingsCategoryHeading(.general)
                preferenceSection("Appearance", id: "appearance") {
                  VStack(alignment: .leading, spacing: 8) {
                    AniCePreferenceRow("Window appearance", fontScale: fontScale) {
                      Picker("Window appearance", selection: Binding(
                        get: { WindowAppearance.stored(appearance).rawValue }, set: { appearance = $0 })) {
                          ForEach(WindowAppearance.allCases, id: \.self) { Text($0.rawValue).tag($0.rawValue) }
                      }
                      .labelsHidden().pickerStyle(.menu).aniCeControlFeedback()
                    }.frame(minHeight: 40)
                    Divider()
                    HStack(spacing: 8) {
                      Text("Text size").font(.system(size: 13 * fontScale))
                      Spacer()
                      Text("\(Int(round(fontScale * 100)))%")
                        .font(.system(size: 12 * fontScale, design: .monospaced))
                        .foregroundStyle(AniCePalette.secondaryText(colorScheme))
                        .frame(width: 44, alignment: .trailing)
                      Slider(value: $fontScale, in: 0.80...1.20, step: 0.05)
                        .frame(width: 130)
                        .accessibilityLabel("Text size")
                      if abs(fontScale - 1.0) > 0.01 {
                        Button("Reset") { fontScale = 1.0 }
                          .buttonStyle(AniCeHoverButtonStyle())
                          .font(.system(size: 12 * fontScale))
                          .foregroundStyle(AniCePalette.secondaryText(colorScheme))
                      }
                    }.frame(minHeight: 40)
                    Divider()
                    NativeGlassPreferencesView()
                  }
                }
                preferenceSection("Startup", id: "startup") {
                  LaunchAtLoginSection(fontScale: fontScale)
                }
                preferenceSection("Updates", id: "updates") {
                  VStack(alignment: .leading, spacing: 8) {
                    BetaUpdatePreference(checked: $updates.includeBeta)
                    if let message = updates.recoveryMessage {
                      Text(message).font(.system(size: 12 * fontScale)).foregroundStyle(AniCePalette.secondaryText(colorScheme))
                    }
                    if !updates.status.isEmpty {
                      Text(updates.status).font(.system(size: 12 * fontScale)).foregroundStyle(AniCePalette.secondaryText(colorScheme))
                    }
                    if updates.installing {
                      HStack(spacing: 8) {
                        ProgressView(value: updates.progress) { Text("Downloading update…") }
                        Button("Cancel") { updates.cancelInstall() }
                          .buttonStyle(AniCeButtonStyle())
                      }
                    } else if updates.installProblem == nil, let release = updates.release {
                      Button("Install \(release.version.tag)") { updates.install(release.version) }
                        .buttonStyle(AniCeButtonStyle()).disabled(updates.checking)
                    }
                    if let error = updates.installError {
                      Text(error).font(.system(size: 12 * fontScale)).foregroundStyle(AniCePalette.error(colorScheme))
                    } else if updates.release != nil, let problem = updates.installProblem {
                      Text(problem).font(.system(size: 12 * fontScale)).foregroundStyle(AniCePalette.secondaryText(colorScheme))
                    }
                    if let release = updates.release, updates.installProblem != nil || updates.installError != nil {
                      Button("Open \(release.version.tag) on GitHub") { NSWorkspace.shared.open(release.pageURL) }
                        .buttonStyle(AniCeButtonStyle())
                    }
                    MacUpdateActions(
                      automaticChecks: $updates.automaticChecks,
                      checkDisabled: updates.checking || updates.installing,
                      onCheck: { Task { await updates.check(force: true) } },
                      onWhatsNew: BundledWhatsNew.installed == nil ? nil : { showingWhatsNew = true }
                    )
                  }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
                }
                preferenceSection("Connection", id: "connection") {
                  Toggle("Use local network automatically", isOn: Binding(get: { lan.automatic }, set: { lan.setAutomatic($0) }))
                    .toggleStyle(AniCePreferenceToggleStyle(description: "Enable on both devices to use Wi-Fi."))
                    .padding(.vertical, 10)
                }
                preferenceSection("This device", id: "this-device") {
                  Button { showingLocalIdentity = true } label: {
                    HStack(spacing: 10) {
                      VStack(alignment: .leading, spacing: 2) {
                        Text(identity.local?.identity.deviceName ?? "This Mac")
                        Text("Identity and security").font(.system(size: 12 * fontScale)).foregroundStyle(AniCePalette.secondaryText(colorScheme))
                      }
                      Spacer()
                      Image(systemName: "chevron.right").font(.system(size: 12, weight: .medium))
                        .foregroundStyle(AniCePalette.secondaryText(colorScheme)).accessibilityHidden(true)
                    }.frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).contentShape(Rectangle())
                  }.buttonStyle(AniCeHoverButtonStyle()).accessibilityLabel("This device, identity and security")
                }
                preferenceSection("Guide", id: "guide") {
                  Button { navigation.openGuide(nil) } label: {
                    HStack(spacing: 10) {
                      VStack(alignment: .leading, spacing: 2) {
                        Text("aniCe Guide")
                        Text("Features, Paste tray, shortcuts, and setup")
                          .font(.system(size: 12 * fontScale)).foregroundStyle(AniCePalette.secondaryText(colorScheme))
                      }
                      Spacer()
                      Image(systemName: "chevron.right").font(.system(size: 12, weight: .medium))
                        .foregroundStyle(AniCePalette.secondaryText(colorScheme)).accessibilityHidden(true)
                    }.frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).contentShape(Rectangle())
                  }.buttonStyle(AniCeHoverButtonStyle()).accessibilityLabel("aniCe Guide")
                }
                if settingsCategory == .permissions || hasMissingPermissions {
                  settingsCategoryHeading(.permissions)
                  preferenceSection("Access", id: "permissions") {
                    VStack(alignment: .leading, spacing: 24) {
                      if settingsCategory == .permissions || phoneInput.needsPostEventAccess {
                        MacPhoneInputView(model: phoneInput, showGranted: settingsCategory == .permissions)
                      }
                      if settingsCategory == .permissions || !clipboard.automaticAccessAllowed || !deskDeck.hasScreenRecordingAccess ||
                        notificationPermissionStatus.map({ !MacPermissionSummary.notificationsAllowed($0) }) == true {
                        MacPermissionSummary(clipboard: clipboard, notifications: notificationPermissionStatus,
                          showGranted: settingsCategory == .permissions,
                          audioCapturePrepared: audioSharing.capturePrepared,
                          screenRecordingAllowed: deskDeck.hasScreenRecordingAccess,
                          onRequestScreenRecording: {
                            deskDeck.requestScreenRecordingAccess()
                            Task { await refreshPermissionStatus() }
                          },
                          onPermissionsChanged: { Task { await refreshPermissionStatus() } })
                      }
                    }.padding(.vertical, 14)
                  }
                }
                settingsCategoryHeading(.features)
                preferenceSection("Desk Deck", id: "desk-deck") {
                  DeskDeckSettingsView(model: deskDeck, peers: pairing.peers)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
                }
                preferenceSection("Do Not Disturb", id: "dnd-sync") {
                  DndSyncSettingsView(model: dndSync, deskDeck: deskDeck)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
                }
                preferenceSection("Clipboard", id: "clipboard") {
                  ClipboardSettingsView(model: clipboard, peers: pairing.peers, compactSettings: true)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
                }
                preferenceSection("Messages", id: "messages") {
                  SmsSettingsView(preferences: smsPreferences, peers: pairing.peers, showTitle: false)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
                }
                preferenceSection("File transfer", id: "file-transfer") {
                  VStack(alignment: .leading, spacing: 8) {
                    TransferNotificationControls(preferences: transfer.notificationPreferences, settingsFontScale: fontScale)
                    Divider().overlay(AniCePalette.separator(colorScheme))
                    TransferAutoReceiveSettings(preferences: transfer.autoReceivePreferences, peers: pairing.peers,
                      compact: true, settingsFontScale: fontScale)
                    Divider().overlay(AniCePalette.separator(colorScheme))
                    TransferReceiveDestinationControls(model: transfer, settingsFontScale: fontScale)
                    Divider().overlay(AniCePalette.separator(colorScheme))
                    EdgeDropSettingsView(controller: edgeDrop, settingsFontScale: fontScale)
                  }
                  .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
                }
                preferenceSection("Now Playing", id: "now-playing") {
                  Toggle("Show on Overview and menu bar", isOn: Binding(get: { playback.showOnMac }, set: { playback.setShowOnMac($0) }))
                    .toggleStyle(AniCePreferenceToggleStyle())
                }
                VStack(alignment: .leading, spacing: 6) {
                  HStack(spacing: 12) {
                    Toggle("Advanced", isOn: $advancedToolsEnabled)
                      .toggleStyle(AniCePreferenceToggleStyle(description: "USB and Wireless ADB tools, including scrcpy."))
                  }
                  if advancedToolsEnabled {
                    HStack {
                      Spacer()
                      Button { navigation.select(.advanced) } label: {
                        HStack(spacing: 4) {
                          Text("Open Advanced")
                          Image(systemName: "chevron.right").font(.system(size: 11, weight: .medium))
                        }
                        .font(.system(size: 12 * fontScale))
                        .foregroundStyle(AniCePalette.accent(colorScheme))
                      }
                      .buttonStyle(AniCeHoverButtonStyle(feedbackPadding: 4))
                    }
                  }
                }
                .id("advanced")
                .padding(.vertical, 8)
                .padding(.horizontal, 12)
                .background(
                  focusedSettingsSection == "advanced"
                    ? AniCePalette.accent(colorScheme).opacity(colorScheme == .dark ? 0.14 : 0.08)
                    : Color.clear,
                  in: RoundedRectangle(cornerRadius: 8)
                )
                settingsCategoryHeading(.shortcuts)
                preferenceSection("Shortcuts", id: "shortcuts") {
                  GlobalShortcutSettingsView(openGuide: navigation.openGuide)
                }
              }
            }
            .padding(24)
            .frame(maxWidth: 680, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .top)
          }
        }
      }
      // Repeated jumps restart the highlight lifetime; replacing the task cancels the previous fade.
      .task(id: settingsFocusToken) {
        guard focusedSettingsSection != nil else { return }
        try? await Task.sleep(for: .milliseconds(700))
        guard !Task.isCancelled else { return }
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { focusedSettingsSection = nil }
      }
       .task(id: SettingsScrollRequest(section: navigation.settingsSection, revision: navigation.settingsSectionRequest)) {
        guard let section = navigation.settingsSection else { return }
        settingsCategory = MacSettingsCategory.category(for: section)
        settingsScroller.request(section) {
          focusedSettingsSection = section
          settingsFocusToken = UUID()
        }
      }
      .task { await refreshPermissionStatus() }
      .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
        Task { await refreshPermissionStatus() }
      }
    }
  }

  private var hasMissingPermissions: Bool {
    phoneInput.needsPostEventAccess || !clipboard.automaticAccessAllowed || !deskDeck.hasScreenRecordingAccess ||
      notificationPermissionStatus.map { !MacPermissionSummary.notificationsAllowed($0) } == true
  }

  private func refreshPermissionStatus() async {
    notificationPermissionStatus = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    phoneInput.refreshAccessState()
    clipboard.refreshAccess()
    deskDeck.refreshCapabilities()
    await sms.refreshNotificationSettings()
  }

  @ViewBuilder private func preferenceSection<Content: View>(
    _ title: String,
    id: String,
    @ViewBuilder content: () -> Content
  ) -> some View {
    if settingsCategory == .all || MacSettingsCategory.category(for: id) == settingsCategory {
      let focused = focusedSettingsSection == id
      let group = VStack(alignment: .leading, spacing: 0, content: content)
        .font(.system(size: 13 * fontScale))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .background(focused ? AniCePalette.subtleAccent(colorScheme) : AniCePalette.surface(colorScheme), in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).stroke(focused ? AniCePalette.accent(colorScheme) : AniCePalette.separator(colorScheme), lineWidth: focused ? 1 : 0.5) }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: focused)
      VStack(alignment: .leading, spacing: 8) {
        if id != "permissions" {
          Text(title).font(.system(size: 13 * fontScale, weight: .medium)).foregroundStyle(AniCePalette.primaryText(colorScheme))
        }
        group
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.bottom, 18)
      .background(SettingsScrollAnchor(id: id, coordinator: settingsScroller))
      .id(id)
    }
  }

  private func settingsCategoryButton(_ category: MacSettingsCategory) -> some View {
    Button {
      settingsCategory = category
      focusedSettingsSection = nil
    } label: {
      Text(category.rawValue)
        .font(.system(size: 12 * fontScale, weight: settingsCategory == category ? .semibold : .regular))
        .padding(.horizontal, 9).padding(.vertical, 8)
        .background(settingsCategory == category ? AniCePalette.subtleAccent(colorScheme) : .clear,
          in: RoundedRectangle(cornerRadius: 6))
    }.buttonStyle(AniCeHoverButtonStyle())
      .accessibilityAddTraits(settingsCategory == category ? .isSelected : [])
  }

  @ViewBuilder private func settingsCategoryHeading(_ category: MacSettingsCategory) -> some View {
    if settingsCategory == .all || settingsCategory == category {
      Text(category.rawValue)
        .font(.system(size: 16 * fontScale, weight: .semibold))
        .foregroundStyle(AniCePalette.primaryText(colorScheme))
        .accessibilityAddTraits(.isHeader)
        .padding(.top, 12).padding(.bottom, 16)
    }
  }

}


private struct SettingsScrollRequest: Equatable {
  let section: String?
  let revision: Int
}

@MainActor final class SettingsScrollCoordinator {
  var anchors: [String: NSView] = [:]
  private var pending: (String, @MainActor @Sendable () -> Void)?

  func request(_ id: String, completion: @escaping @MainActor @Sendable () -> Void) {
    pending = (id, completion)
    resolvePending()
  }

  func resolvePending() {
    guard let (id, completion) = pending, anchors[id]?.enclosingScrollView != nil else { return }
    pending = nil
    scroll(to: id, animated: false, completion: completion)
  }

  func scroll(to id: String, animated: Bool, completion: @escaping @MainActor @Sendable () -> Void) {
    guard let anchor = anchors[id], let scroll = anchor.enclosingScrollView,
          let document = scroll.documentView else { return }
    document.layoutSubtreeIfNeeded()
    var target = anchor.convert(anchor.bounds, to: document)
    let clip = scroll.contentView
    let visible = scroll.documentVisibleRect
    // Oversized groups reveal their heading rather than trying to fit the entire group.
    if target.height > visible.height - 24 {
      let height = max(0, visible.height - 24)
      if !document.isFlipped { target.origin.y = target.maxY - height }
      target.size.height = height
    }
    var desired = clip.bounds.origin.y
    if target.minY < visible.minY { desired -= visible.minY - target.minY + 12 }
    else if target.maxY > visible.maxY { desired += target.maxY - visible.maxY + 12 }
    else { completion(); return }
    let lower = document.bounds.minY
    let upper = max(lower, document.bounds.maxY - clip.bounds.height)
    let origin = NSPoint(x: clip.bounds.origin.x, y: min(upper, max(lower, desired)))
    // Detached or reduced-motion views reveal directly; AppKit cannot reliably complete offscreen animations.
    if animated, scroll.window?.isVisible == true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
      NSAnimationContext.runAnimationGroup { context in
        context.duration = 0.18
        clip.animator().setBoundsOrigin(origin)
      } completionHandler: {
        Task { @MainActor in
          scroll.reflectScrolledClipView(clip)
          completion()
        }
      }
    } else {
      clip.scroll(to: origin)
      scroll.reflectScrolledClipView(clip)
      completion()
    }
  }
}

private struct SettingsScrollAnchor: NSViewRepresentable {
  let id: String
  let coordinator: SettingsScrollCoordinator
  func makeNSView(context: Context) -> NSView {
    let view = SettingsAnchorView()
    view.didAttach = { [weak coordinator] in coordinator?.resolvePending() }
    view.didDetach = { [weak coordinator, weak view] in
      if coordinator?.anchors[id] === view { coordinator?.anchors.removeValue(forKey: id) }
    }
    coordinator.anchors[id] = view
    return view
  }
  func updateNSView(_ view: NSView, context: Context) {
    coordinator.anchors[id] = view
  }
  static func dismantleNSView(_ view: NSView, coordinator: ()) {
    (view as? SettingsAnchorView)?.didAttach = {}
    (view as? SettingsAnchorView)?.didDetach()
    (view as? SettingsAnchorView)?.didDetach = {}
  }
}

@MainActor private final class SettingsAnchorView: NSView {
  var didAttach: () -> Void = {}
  var didDetach: () -> Void = {}
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil {
      DispatchQueue.main.async { [weak self] in self?.didAttach() }
    } else { didDetach() }
  }
}

private struct DeskDeckSettingsView: View {
  @Bindable var model: MacDeskDeckModel
  let peers: [PeerTrustRecord]
  @Environment(\.colorScheme) private var colorScheme
  @State private var notice = ""
  @AppStorage("ui.fontScale") private var fontScale = 1.0

  private var androidPeers: [PeerTrustRecord] { peers.filter { $0.peer.platform == "android" } }

  var body: some View {
    let catalogGeneration = model.catalogGeneration
    return VStack(alignment: .leading, spacing: 8) {
      Text("Choose which apps each phone can launch from Desk Deck.")
        .font(.system(size: 12 * fontScale)).foregroundStyle(AniCePalette.secondaryText(colorScheme))
      if androidPeers.isEmpty {
        Text("Pair a phone to add approved apps.").font(.system(size: 12 * fontScale))
      } else {
        ForEach(androidPeers, id: \.peer.fingerprint) { record in
          let peer = record.peer
          VStack(alignment: .leading, spacing: 4) {
            HStack {
              Text(peer.displayName).font(.system(size: 13 * fontScale, weight: .medium)).lineLimit(1)
              Spacer()
              Button("Add app…") { chooseApplication(for: peer) }
                .disabled(model.availableApprovalCount(for: peer) >= 32)
            }.frame(minHeight: 32)
            let apps = model.approvedApps(for: peer)
            if apps.isEmpty {
              Text("No apps added").font(.system(size: 12 * fontScale)).foregroundStyle(AniCePalette.secondaryText(colorScheme))
            }
            ForEach(apps) { app in
              HStack(spacing: 10) {
                Text(app.name).lineLimit(1)
                Spacer(minLength: 8)
                if !model.applicationIsAvailable(app) {
                  Text("Unavailable").font(.system(size: 12 * fontScale))
                    .foregroundStyle(AniCePalette.secondaryText(colorScheme)).lineLimit(1)
                }
                Button("Remove") { model.removeApprovedApp(id: app.id, for: peer) }
                  .accessibilityLabel("Remove \(app.name) for \(peer.displayName)")
              }.frame(minHeight: 32)
            }
            if model.availableApprovalCount(for: peer) >= 32 {
              Text("This phone has reached the 32-app limit.").font(.system(size: 12 * fontScale))
                .foregroundStyle(AniCePalette.secondaryText(colorScheme))
            }
          }.frame(maxWidth: .infinity, alignment: .leading)
          if peer.fingerprint != androidPeers.last?.peer.fingerprint {
            Divider().overlay(AniCePalette.separator(colorScheme)).padding(.vertical, 2)
          }
        }
      }
      if !notice.isEmpty { Text(notice).font(.system(size: 12 * fontScale)).foregroundStyle(AniCePalette.secondaryText(colorScheme)) }
    }
    .id(catalogGeneration)
  }

  private func chooseApplication(for peer: DeviceIdentity) {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.applicationBundle]
    panel.canChooseFiles = true
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    panel.prompt = "Add App"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    if model.addApprovedApp(at: url, for: peer) {
      notice = ""
    } else {
      notice = "App could not be approved."
    }
  }
}

private struct LaunchAtLoginSection: View {
  var fontScale: Double = 1.0
  @State private var model = LaunchAtLoginModel()
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Toggle("Open aniCe at login", isOn: Binding(get: { model.isRegistered }, set: { model.setEnabled($0) }))
        .toggleStyle(AniCePreferenceToggleStyle(description: "Opens aniCe automatically when you sign in to your Mac."))
      if model.status == .requiresApproval {
        HStack(spacing: 10) {
          Text("Approval needed in macOS Login Items.")
            .font(.system(size: 12 * fontScale))
            .foregroundStyle(AniCePalette.secondaryText(colorScheme))
          Spacer(minLength: 8)
          Button("Open Login Items") { model.openLoginItemsSettings() }
            .buttonStyle(AniCeButtonStyle())
            .controlSize(.small)
        }
      }
      if let error = model.errorMessage {
        Text(error)
          .font(.system(size: 12 * fontScale))
          .foregroundStyle(AniCePalette.error(colorScheme))
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.vertical, 10)
    .onAppear { model.refresh() }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      model.refresh()
    }
  }
}
