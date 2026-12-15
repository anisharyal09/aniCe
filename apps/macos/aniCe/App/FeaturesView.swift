// SPDX-License-Identifier: GPL-3.0-or-later
// Presents feature-specific panels and locally saved launcher shortcuts through shared owners.
import SwiftUI

struct HomeFeatureAccess: View {
  @AppStorage("ui.favouriteFeatures") private var favouriteFeatures = AppFeature.defaultFavourites
  @AppStorage("ui.fontScale") private var fontScale = 1.0
  @Environment(\.colorScheme) private var colorScheme
  let onOpen: (AppFeature) -> Void
  let onBrowse: () -> Void

  private var favourites: [AppFeature] { AppFeature.favourites(in: favouriteFeatures) }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("Quick access").font(.system(size: 14 * fontScale, weight: .medium))
      if favourites.isEmpty {
        HStack(spacing: 12) {
          Text("Add features to Quick access to open them from Overview.")
            .font(.system(size: 13 * fontScale)).foregroundStyle(AniCePalette.secondaryText(colorScheme))
          Button("Explore features", action: onBrowse).buttonStyle(AniCeButtonStyle()).controlSize(.small)
        }
      } else {
          ShortcutFlowLayout(horizontalSpacing: 8, verticalSpacing: 5) {
            ForEach(favourites) { feature in
              Button { onOpen(feature) } label: {
                Label(feature.title, systemImage: feature.symbol)
                  .font(.system(size: 13 * fontScale))
                  .foregroundStyle(AniCePalette.secondaryText(colorScheme))
                  .padding(.horizontal, 8).padding(.vertical, 6)
                  .overlay { RoundedRectangle(cornerRadius: 6).stroke(AniCePalette.separator(colorScheme), lineWidth: 0.75) }
              }
              .buttonStyle(AniCeHoverButtonStyle())
            }
          }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct FeaturesView: View {
  let playback: MacPlaybackModel
  let transfer: MacTransferModel
  let clipboard: MacClipboardModel
  let findDevice: MacFindDeviceModel
  let sms: MacSmsModel
  @Bindable var keyboardTrackpad: MacKeyboardTrackpadModel
  let smsPreferences: SmsPreferences
  let findNotifier: MacFindDeviceNotifier?
  let peers: [PeerTrustRecord]
  let edgeDrop: MacEdgeDropController
  let audioSharing: MacAudioSharingModel
  let phoneAudio: MacPhoneAudioModel
  let screenMirroring: MacScreenMirroringModel
  let lan: MacLanSessionModel
  let selectedPhone: DeviceIdentity?
  let connectionPause: MacConnectionPauseModel
  @Bindable var navigation: ConnectionNavigation
  var advanced: MacAdvancedModel? = nil
  var onOpenAdvancedScrcpy: (() -> Void)? = nil
  var onToggleFloatingKey: (() -> Void)? = nil
  var onTogglePasteTray: (() -> Void)? = nil
  @AppStorage("ui.favouriteFeatures") private var favouriteFeatures = AppFeature.defaultFavourites
  @AppStorage("ui.featureOrder") private var featureOrder = ""
  @AppStorage("ui.companionPinnedFeatures") private var companionPinnedFeatures = AppFeature.defaultPinnedToCompanion
  @AppStorage("ui.sidebarPinnedFeatures") private var sidebarPinnedFeatures = AppFeature.defaultPinnedToSidebar
  @AppStorage("ui.advancedToolsEnabled") private var advancedToolsEnabled = false
  @AppStorage(ScreenMirroringNotificationPreferences.storageKey) private var mirroringNotificationsEnabled = true
  @State private var preferredScrcpyTransport: AdbTransportKind = .usb
  @AppStorage("ui.fontScale") private var fontScale = 1.0
  @Environment(\.colorScheme) private var colorScheme
  private var displayedFeatures: [AppFeature] {
    AppFeature.ordered(in: featureOrder)
  }
  var body: some View {
    GeometryReader { geometry in
      if navigation.featurePanel == .messages {
        VStack(alignment: .leading, spacing: 16) {
          Text(AppFeature.messages.title).font(.title2.weight(.semibold))
          SmsView(model: sms, peers: peers, preferences: smsPreferences)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      } else {
        featuresScrollContent(width: geometry.size.width)
      }
    }
  }

  private func featuresScrollContent(width: CGFloat) -> some View {
    AniCeScrollView {
      VStack(alignment: .leading, spacing: 16) {
        if let panel = navigation.featurePanel {
          Text(panel.title).font(.title2.weight(.semibold))
          if panel == .keyboardTrackpad {
            Text("Keyboard & Trackpad for your Android phone")
              .font(.callout).foregroundStyle(AniCePalette.secondaryText(colorScheme))
          }
          switch panel {
          case .playback:
            MediaView(model: playback, visible: playback.mainVisible)
            DisclosureGroup("Playback setup") { PlaybackSetupView(playback: playback) }
          case .files: TransferView(model: transfer, peers: peers, edgeDrop: edgeDrop)
          case .clipboard: ClipboardView(model: clipboard, peers: peers,
            openSettings: { navigation.openSettings(section: "clipboard") })
          case .messages: EmptyView() // Messages owns its scroll views in body.
          case .keyboardTrackpad: MacKeyboardTrackpadView(model: keyboardTrackpad, onOpenDevices: { navigation.show(.devices) })
          case .findDevice: FindDeviceView(model: findDevice, peers: peers, notifier: findNotifier)
          case .audioSharing:
            let phones = peers.filter { $0.active && $0.peer.platform == "android" }.map(\.peer)
            let target = phones.first { $0.deviceId == selectedPhone?.deviceId &&
              $0.publicKey == selectedPhone?.publicKey } ?? (phones.count == 1 ? phones.first : nil)
            AudioSharingView(model: audioSharing, phoneAudio: phoneAudio, lan: lan,
              targetPhone: target, peerPause: target.flatMap { connectionPause.status(for: $0) },
              openDevices: { navigation.show(.devices) })
          case .screenMirroring:
            screenMirroringPanel
          }
        } else {
          Text("Features").font(.system(size: 20 * fontScale, weight: .medium))
          Text("Open a feature. Right-click to reorder, add to Quick access, or pin to Sidebar and Menu Bar.")
            .font(.callout).foregroundStyle(AniCePalette.secondaryText(colorScheme))
          LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .top), count: width >= 850 ? 2 : 1), alignment: .leading, spacing: 0) {
            ForEach(displayedFeatures) { item in
              feature(item, in: displayedFeatures)
            }
          }
          moreBuiltInCard
        }
      }
      .padding(24)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private func feature(_ feature: AppFeature, in rows: [AppFeature]) -> some View {
    let selected = AppFeature.favourites(in: favouriteFeatures).contains(feature)
    return HStack(spacing: 8) {
      Button { navigation.openFeature(feature) } label: {
        HStack(spacing: 12) {
          Image(systemName: feature.symbol).font(.system(size: 17)).foregroundStyle(AniCePalette.secondaryText(colorScheme))
            .frame(width: 20).accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 2) {
            Text(feature.title).font(.system(size: 14 * fontScale, weight: .medium)).foregroundStyle(AniCePalette.primaryText(colorScheme))
            if feature == .audioSharing {
              Text("Experimental", tableName: "AudioSharing")
                .font(.system(size: 11 * fontScale, weight: .medium))
                .foregroundStyle(AniCePalette.secondaryText(colorScheme))
            }
            Text(status(for: feature)).font(.system(size: 12 * fontScale)).foregroundStyle(AniCePalette.secondaryText(colorScheme))
              .lineLimit(1).truncationMode(.tail)
          }
          Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(AniCeHoverButtonStyle())
      inlineAction(for: feature)
      Button { navigation.openFeature(feature) } label: {
        Image(systemName: "chevron.right").font(.system(size: 12, weight: .medium))
          .foregroundStyle(AniCePalette.secondaryText(colorScheme)).frame(width: 22, height: 40)
      }
      .buttonStyle(AniCeHoverButtonStyle()).accessibilityLabel("Open \(feature.title)")
    }
    .padding(.vertical, 16)
    .frame(maxWidth: .infinity, alignment: .leading)
    .overlay(alignment: .bottom) { AniCePalette.separator(colorScheme).frame(height: 0.5) }
    .contextMenu {
      if let index = rows.firstIndex(of: feature), index > 0 {
        Button("Move Up") { updateOrder(feature, in: rows, offset: -1) }
      }
      if let index = rows.firstIndex(of: feature), index < rows.count - 1 {
        Button("Move Down") { updateOrder(feature, in: rows, offset: 1) }
      }
      Divider()
      Button(selected ? "Remove from Quick access" : "Add to Quick access") {
        favouriteFeatures = feature.toggled(in: favouriteFeatures)
      }
      let isPinned = AppFeature.isPinned(feature, in: companionPinnedFeatures)
      Button(isPinned ? "Remove from Menu Bar" : "Pin to Menu Bar") {
        companionPinnedFeatures = feature.toggledPinned(in: companionPinnedFeatures)
      }
      Button(AppFeature.favourites(in: sidebarPinnedFeatures).contains(feature) ? "Unpin from Sidebar" : "Pin to Sidebar") {
        sidebarPinnedFeatures = feature.toggled(in: sidebarPinnedFeatures)
      }
    }
  }

  private func updateOrder(_ feature: AppFeature, in rows: [AppFeature], offset: Int) {
    featureOrder = AppFeature.moved(feature, in: rows, offset: offset)
  }

  @ViewBuilder
  private func inlineAction(for feature: AppFeature) -> some View {
    switch feature {
    case .playback:
      let current = playback.playback
      if !current.source.isEmpty && (current.actions & 1) != 0 {
        Button(current.state == 1 ? "Pause" : "Play") {
          playback.command(source: current.source, revision: current.revision, action: 1) { _ in }
        }
        .buttonStyle(AniCeButtonStyle(compact: true))
      }
    case .clipboard:
      if let onTogglePasteTray {
        Button("Tray", action: onTogglePasteTray)
          .buttonStyle(AniCeButtonStyle(compact: true))
          .help("Toggle Quick Paste Tray")
          .accessibilityLabel("Toggle Quick Paste Tray")
      }
    case .keyboardTrackpad:
      if keyboardTrackpad.phase != .setupNeeded, let onToggleFloatingKey {
        Button("Key", action: onToggleFloatingKey)
          .buttonStyle(AniCeButtonStyle(compact: true))
          .help("Toggle Floating Key")
          .accessibilityLabel("Toggle Floating Key")
      }
    case .findDevice:
      if !findDevice.busy, let peer = peers.map(\.peer).first(where: { findDevice.canFind($0) }) {
        Button("Ring") { findDevice.find(peer) }
          .buttonStyle(AniCeButtonStyle(compact: true))
      }
    case .audioSharing:
      if audioSharing.busy || phoneAudio.busy {
        Button("Stop") {
          if audioSharing.busy { audioSharing.stop() }
          if phoneAudio.busy { phoneAudio.stop() }
        }
        .buttonStyle(AniCeButtonStyle(compact: true))
      } else if audioSharing.capturePrepared && audioSharing.canStart {
        Button("Listen") { audioSharing.start() }
          .buttonStyle(AniCeButtonStyle(compact: true))
          .help("Start listening on phone")
      }
    case .screenMirroring:
      if screenMirroring.active {
        Button("Stop") { screenMirroring.stop() }
          .buttonStyle(AniCeButtonStyle(compact: true))
      } else if screenMirroring.invitePending {
        Button("Cancel") { screenMirroring.cancelInvite() }
          .buttonStyle(AniCeButtonStyle(compact: true))
      } else if let scrcpyDevice = selectedScrcpyDevice, let advanced {
        if advanced.runningSerials.contains(scrcpyDevice.serial) {
          Button("Stop") { advanced.stopMirroring(serial: scrcpyDevice.serial) }
            .buttonStyle(AniCeButtonStyle(compact: true))
        } else {
          Button("Start") { advanced.startMirroring(device: scrcpyDevice) }
            .buttonStyle(AniCeButtonStyle(compact: true))
        }
      } else if screenMirroring.canRequestMirroring {
        Button("Request") { screenMirroring.requestMirroring() }
          .buttonStyle(AniCeButtonStyle(compact: true))
      }
    case .files, .messages:
      EmptyView()
    }
  }

  private func status(for feature: AppFeature) -> String {
    switch feature {
    case .playback:
      let current = playback.playback
      guard !current.source.isEmpty else { return playback.phoneSubscribed ? "Waiting for playback" : "No active playback" }
      return (current.state == 1 ? "Playing" : "Paused") + (current.title.isEmpty ? "" : " · \(current.title)")
    case .files:
      return switch transfer.state {
      case .incomingOffer(let batch): "\(batch.files.count) incoming \(batch.files.count == 1 ? "file" : "files")"
      case .waitingForPeerApproval: "Waiting for approval"
      case .transferring(_, _, let name, _, _, _, _): "\(transfer.receiving ? "Receiving" : "Sending") · \(name)"
      case .paused: "Transfer paused"
      case .completed(_, let count, _): "\(count) \(count == 1 ? "file" : "files") \(transfer.receiving ? "received" : "sent")"
      case .rejected: "Transfer declined"
      case .failed: "Transfer failed"
      case .cancelled: "Transfer cancelled"
      case .idle: transfer.peerConnected ? "Ready to send" : "Device offline"
      }
    case .clipboard:
      guard clipboard.selected != nil else { return "Pair a device to share" }
      if clipboard.isPaused { return "Clipboard sharing paused" }
      return "\(clipboard.automatic ? "Automatic sharing" : "Manual sharing") · History \(clipboard.history.enabled ? "on" : "off")"
    case .messages:
      if peers.contains(where: { sms.connected($0.peer) }) { return "SMS connected" }
      return peers.isEmpty ? "Pair a phone to relay messages" : "Connect your phone"
    case .keyboardTrackpad:
      return keyboardTrackpad.featureSummary
    case .findDevice:
      if findDevice.busy { return "Request in progress" }
      if peers.contains(where: { findDevice.canFind($0.peer) }) { return "Ready to alert your device" }
      return peers.contains(where: { findDevice.connected($0.peer) }) ? "Not available on this device" : "Device offline"
    case .audioSharing:
      if phoneAudio.busy { return phoneAudio.status }
      if audioSharing.busy { return audioSharing.status }
      return "Audio between your Mac and phone"
    case .screenMirroring:
      return screenMirroring.active || screenMirroring.invitePending ? screenMirroring.status : "View your Android screen on this Mac"
    }
  }

  private var readyScrcpyDevices: (usb: AdbDevice?, wireless: AdbDevice?) {
    guard advancedToolsEnabled, let advanced, advanced.installation != nil else { return (nil, nil) }
    let ready = advanced.devices.filter { $0.state == .ready }
    let modelName = screenMirroring.peer?.deviceName ?? selectedPhone?.deviceName
    let matched = modelName.map { name in ready.filter { $0.matchesAndroidModel(name) } } ?? []
    let pool = matched.isEmpty ? ready : matched
    return (
      usb: pool.first(where: { $0.transport == .usb }),
      wireless: pool.first(where: { $0.transport == .wireless })
    )
  }

  private var selectedScrcpyDevice: AdbDevice? {
    let pair = readyScrcpyDevices
    if let advanced {
      if let usb = pair.usb, advanced.runningSerials.contains(usb.serial) { return usb }
      if let wireless = pair.wireless, advanced.runningSerials.contains(wireless.serial) { return wireless }
    }
    if let usb = pair.usb, let wireless = pair.wireless {
      return preferredScrcpyTransport == .wireless ? wireless : usb
    }
    return pair.usb ?? pair.wireless
  }

  private var screenMirroringPanel: some View {
    let pair = readyScrcpyDevices
    let hasBothTransports = pair.usb != nil && pair.wireless != nil
    let scrcpyDevice = selectedScrcpyDevice
    let scrcpyRecommendedFirst = scrcpyDevice != nil && !screenMirroring.active && !screenMirroring.invitePending
    return VStack(alignment: .leading, spacing: 12) {
      if scrcpyRecommendedFirst, let scrcpyDevice {
        scrcpyMirroringCard(device: scrcpyDevice, hasBothTransports: hasBothTransports, recommended: true)
        builtInMirroringCard(prominentPrimary: false)
      } else {
        builtInMirroringCard(prominentPrimary: true)
        if onOpenAdvancedScrcpy != nil || scrcpyDevice != nil {
          scrcpyMirroringCard(device: scrcpyDevice, hasBothTransports: hasBothTransports, recommended: false)
        }
      }
    }
    .frame(maxWidth: 680, alignment: .leading)
    .onAppear { advanced?.setMirroringPanelVisible(true) }
    .onDisappear { advanced?.setMirroringPanelVisible(false) }
    .task(id: advancedToolsEnabled) {
      guard advancedToolsEnabled, let advanced else { return }
      advanced.setMirroringPanelVisible(true)
      await advanced.ensureToolchainChecked()
      if advanced.installation != nil {
        await advanced.refreshDevices(silent: true)
      }
    }
  }

  private func builtInMirroringCard(prominentPrimary: Bool) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        Text("Built-in")
          .font(.system(size: 14 * fontScale, weight: .semibold))
          .foregroundStyle(AniCePalette.primaryText(colorScheme))
        Text("Beta")
          .font(.system(size: 11 * fontScale, weight: .medium))
          .foregroundStyle(AniCePalette.secondaryText(colorScheme))
          .padding(.horizontal, 7)
          .padding(.vertical, 2)
          .background(AniCePalette.background(colorScheme), in: RoundedRectangle(cornerRadius: 6))
        Spacer(minLength: 8)
        Text("Encrypted LAN")
          .font(.system(size: 11 * fontScale, weight: .medium))
          .foregroundStyle(AniCePalette.secondaryText(colorScheme))
          .padding(.horizontal, 7)
          .padding(.vertical, 2)
          .background(AniCePalette.background(colorScheme), in: RoundedRectangle(cornerRadius: 6))
      }

      Text(screenMirroring.peer.map { "\($0.displayName) · \(screenMirroring.status)" } ?? screenMirroring.status)
        .font(.system(size: 13 * fontScale))
        .foregroundStyle(AniCePalette.secondaryText(colorScheme))
        .fixedSize(horizontal: false, vertical: true)
      if let notice = screenMirroring.audioNotice {
        Text(notice)
          .font(.system(size: 12 * fontScale))
          .foregroundStyle(AniCePalette.secondaryText(colorScheme))
          .fixedSize(horizontal: false, vertical: true)
      }

      HStack(spacing: 8) {
        if screenMirroring.active {
          Button("Stop mirroring") { screenMirroring.stop() }
            .buttonStyle(AniCeButtonStyle())
        } else if screenMirroring.invitePending {
          Button("Cancel request") { screenMirroring.cancelInvite() }
            .buttonStyle(AniCeButtonStyle())
        } else if screenMirroring.peer == nil {
          Button("Open Devices") { navigation.show(.devices) }
            .buttonStyle(AniCeButtonStyle(prominent: prominentPrimary))
        } else {
          Button("Request mirroring") { screenMirroring.requestMirroring() }
            .buttonStyle(AniCeButtonStyle(prominent: prominentPrimary))
            .disabled(!screenMirroring.canRequestMirroring)
        }
      }
      .padding(.top, 2)

      Text("End-to-end encrypted over local Wi-Fi · no USB debugging.")
        .font(.system(size: 11.5 * fontScale))
        .foregroundStyle(AniCePalette.secondaryText(colorScheme))

      DisclosureGroup("Access & notifications") {
        VStack(alignment: .leading, spacing: 8) {
          Toggle("Allow phone to start mirroring", isOn: Binding(
            get: { screenMirroring.allowIncomingMirroring },
            set: { screenMirroring.allowIncomingMirroring = $0 }
          ))
          .toggleStyle(AniCePreferenceToggleStyle())
          Toggle("Show mirroring notifications", isOn: $mirroringNotificationsEnabled)
            .toggleStyle(AniCePreferenceToggleStyle())
        }
        .padding(.top, 6)
      }
      .disclosureGroupStyle(ClickableDisclosureStyle())
      .font(.system(size: 12 * fontScale, weight: .medium))
      .foregroundStyle(AniCePalette.secondaryText(colorScheme))
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(AniCePalette.surface(colorScheme), in: RoundedRectangle(cornerRadius: 12))
    .overlay {
      RoundedRectangle(cornerRadius: 12).stroke(AniCePalette.separator(colorScheme), lineWidth: 0.5)
    }
  }

  private func scrcpyMirroringCard(device: AdbDevice?, hasBothTransports: Bool, recommended: Bool) -> some View {
    let isRunning = device.map { advanced?.runningSerials.contains($0.serial) == true } ?? false
    return VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        Text("scrcpy")
          .font(.system(size: 14 * fontScale, weight: .semibold))
          .foregroundStyle(AniCePalette.primaryText(colorScheme))
        Spacer(minLength: 8)
        if recommended {
          Text("Recommended")
            .font(.system(size: 11 * fontScale, weight: .medium))
            .foregroundStyle(AniCePalette.accent(colorScheme))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(AniCePalette.subtleAccent(colorScheme), in: RoundedRectangle(cornerRadius: 6))
        }
      }

      if let device, let advanced {
        let transport = device.transport == .usb ? "USB" : "Wireless"
        HStack(spacing: 10) {
          Text("\(isRunning ? "Active" : "Ready") · \(device.displayName) (\(transport))")
            .font(.system(size: 13 * fontScale, weight: .medium))
            .foregroundStyle(isRunning ? AniCePalette.success(colorScheme) : AniCePalette.primaryText(colorScheme))
          Spacer(minLength: 8)
          if hasBothTransports && !isRunning {
            AniCeSegmentedControl(
              options: [(.usb, "USB"), (.wireless, "Wireless")],
              selection: $preferredScrcpyTransport,
              fontScale: fontScale,
              size: .small,
              accessibilityLabel: "Connection"
            )
          }
        }

        HStack(spacing: 8) {
          if isRunning {
            Button("Stop scrcpy") { advanced.stopMirroring(serial: device.serial) }
              .buttonStyle(AniCeButtonStyle())
          } else {
            Button("Start with scrcpy") { advanced.startMirroring(device: device) }
              .buttonStyle(AniCeButtonStyle(prominent: true))
          }
          if let onOpenAdvancedScrcpy {
            Button("Advanced…", action: onOpenAdvancedScrcpy)
              .buttonStyle(AniCeButtonStyle())
          }
        }
        .padding(.top, 2)

        if let err = advanced.launchError {
          Text(err)
            .font(.system(size: 12 * fontScale))
            .foregroundStyle(AniCePalette.error(colorScheme))
            .fixedSize(horizontal: false, vertical: true)
        }

        Text("ADB transport · smoother video, scrolling, and 1:1 control.")
          .font(.system(size: 11.5 * fontScale))
          .foregroundStyle(AniCePalette.secondaryText(colorScheme))
      } else {
        Text("For smoother video and 1:1 mouse and keyboard control, set up scrcpy over USB or Wireless ADB.")
          .font(.system(size: 13 * fontScale))
          .foregroundStyle(AniCePalette.secondaryText(colorScheme))
          .fixedSize(horizontal: false, vertical: true)
        if let onOpenAdvancedScrcpy {
          let installed = advancedToolsEnabled && advanced?.installation != nil
          Button(installed ? "Open Advanced…" : "Set up scrcpy…", action: onOpenAdvancedScrcpy)
            .buttonStyle(AniCeButtonStyle())
            .padding(.top, 2)
        }
      }
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(AniCePalette.surface(colorScheme), in: RoundedRectangle(cornerRadius: 12))
    .overlay {
      RoundedRectangle(cornerRadius: 12).stroke(AniCePalette.separator(colorScheme), lineWidth: 0.5)
    }
  }

  private var moreBuiltInCard: some View {
    HStack(spacing: 0) {
      Spacer(minLength: 0)
      Button {
        navigation.openGuide(nil)
      } label: {
        HStack(spacing: 5) {
          (
            Text("More in ")
              .foregroundColor(AniCePalette.secondaryText(colorScheme))
            + Text("aniCe")
              .foregroundColor(AniCePalette.accent(colorScheme))
            + Text(" · ")
              .foregroundColor(AniCePalette.secondaryText(colorScheme).opacity(0.6))
            + Text("Guide")
              .fontWeight(.medium)
              .foregroundColor(AniCePalette.secondaryText(colorScheme))
          )
          .font(.system(size: 12 * fontScale))
          .lineLimit(1)
          .truncationMode(.tail)
          Image(systemName: "chevron.right")
            .font(.system(size: 9.5, weight: .medium))
            .foregroundStyle(AniCePalette.secondaryText(colorScheme).opacity(0.6))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(minHeight: 32)
        .contentShape(Rectangle())
      }
      .buttonStyle(AniCeHoverButtonStyle(feedbackPadding: 4))
      .accessibilityLabel("Open aniCe Guide")
      Spacer(minLength: 0)
    }
    .padding(.top, 16)
  }

}

// Keeps playback permissions beside player setup rather than exposing another feature launcher.
struct PlaybackSetupView: View {
  let playback: MacPlaybackModel
  @Environment(\.colorScheme) private var colorScheme
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Toggle("Show on Overview and menu bar", isOn: Binding(
        get: { playback.showOnMac }, set: { playback.setShowOnMac($0) }))
        .toggleStyle(AniCePreferenceToggleStyle())
      HStack {
        Label(
          playback.phoneSubscribed ? "Active on your phone" : "Open aniCe on your phone",
          systemImage: playback.phoneSubscribed ? "iphone.radiowaves.left.and.right" : "iphone"
        )
        .font(.subheadline.weight(.medium))
        .foregroundStyle(playback.phoneSubscribed ? AniCePalette.accent(colorScheme) : AniCePalette.secondaryText(colorScheme))
        Spacer()
        Button("Refresh controls") { playback.refreshCapabilities() }
          .buttonStyle(.bordered).aniCeControlFeedback()
          .controlSize(.small)
          .disabled(playback.busy)
      }
      Text(playback.outputVolume.level != nil
        ? "Phone volume buttons control Mac output volume (\(playback.outputVolume.level!))."
        : "Phone volume buttons control Mac output volume.")
        .font(.caption)
        .foregroundStyle(AniCePalette.secondaryText(colorScheme))
      if playback.volumeCandidate && playback.playerVolume == nil {
        HStack(spacing: 8) {
          Button("Allow player volume…") { playback.requestPermission() }
            .buttonStyle(.bordered).aniCeControlFeedback()
            .controlSize(.small)
          Button("Verify player volume") { playback.verifyPlayerVolume() }
            .buttonStyle(.bordered).aniCeControlFeedback()
            .controlSize(.small)
            .disabled(playback.busy)
        }
      }
      if !playback.controlStatus.isEmpty || !playback.volumeStatus.isEmpty {
        HStack(spacing: 12) {
          if !playback.controlStatus.isEmpty {
            Text(playback.controlStatus)
              .font(.caption2)
              .foregroundStyle(AniCePalette.secondaryText(colorScheme))
          }
          if !playback.volumeStatus.isEmpty {
            Text(playback.volumeStatus)
              .font(.caption2)
              .foregroundStyle(AniCePalette.secondaryText(colorScheme))
          }
        }
      }
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(AniCePalette.surface(colorScheme), in: RoundedRectangle(cornerRadius: 12))
  }
}
