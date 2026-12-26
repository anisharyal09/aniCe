// SPDX-License-Identifier: GPL-3.0-or-later
// Projects independent transport readiness into shared device controls and explicit connection details.
import SwiftUI

struct ConnectionPresentation: Equatable {
  static func primaryPeers<T>(_ peers: [T], connected: (T) -> Bool) -> [T] {
    let ready = peers.filter(connected)
    return ready.isEmpty ? peers : ready
  }

  enum Action: String { case allow = "Connect", cancel = "Cancel", stop = "Stop", retry = "Retry", disconnect = "Disconnect" }
  let summary: String
  let connected: Bool
  let action: Action

  init(bluetooth: String, lan: String, bluetoothAllowing: Bool, lanAllowing: Bool, automatic: Bool, paused: Bool = false) {
    connected = bluetooth == "Secured" || lan == "Secured"
    if connected {
      summary = "Connected"
      action = .disconnect
    } else if paused {
      summary = "Paused"
      action = .allow
    } else if bluetooth == "Connecting" || lan == "Connecting" {
      summary = "Connecting"
      action = .cancel
    } else if automatic && (bluetoothAllowing || lanAllowing) {
      summary = "Waiting for phone"
      action = .stop
    } else if bluetoothAllowing || lanAllowing {
      summary = "Waiting for phone"
      action = .cancel
    } else if automatic {
      summary = "Waiting nearby"
      action = .stop
    } else if bluetooth == "Failed" || lan == "Failed" {
      summary = "Connection failed"
      action = .retry
    } else {
      summary = "Disconnected"
      action = .allow
    }
  }
}

private func connectionAccessibilityValue(_ text: String, bluetoothConnected: Bool, localNetworkConnected: Bool) -> String {
  let transports = [
    bluetoothConnected ? "Bluetooth" : nil,
    localNetworkConnected ? "Local network" : nil
  ].compactMap { $0 }
  return transports.isEmpty ? text : "\(text) via " + transports.joined(separator: " and ")
}

private struct ConnectionStatusLine: View {
  let text: String
  let bluetoothConnected: Bool
  let localNetworkConnected: Bool
  let color: Color
  var power: String? = nil

  var body: some View {
    HStack(spacing: 6) {
      Text(text)
      if bluetoothConnected {
        BluetoothGlyph()
          .stroke(color, style: StrokeStyle(lineWidth: 1.1, lineCap: .round, lineJoin: .round))
          .frame(width: 14, height: 14)
          .offset(y: -0.5)
          .accessibilityLabel("Bluetooth connected")
      }
      if localNetworkConnected {
        Text(Image(systemName: "wifi"))
          .baselineOffset(1)
          .accessibilityLabel("Local network connected")
      }
      if let power, !power.isEmpty {
        Text("·").foregroundStyle(color.opacity(0.6))
        Text(power).foregroundStyle(color.opacity(0.85))
      }
    }
    .foregroundStyle(color)
    .accessibilityElement(children: .combine)
    .accessibilityLabel(connectionAccessibilityValue(text,
      bluetoothConnected: bluetoothConnected,
      localNetworkConnected: localNetworkConnected) +
      (power != nil && !power!.isEmpty ? ". \(power!)" : ""))
  }
}

private struct BluetoothGlyph: Shape {
  func path(in rect: CGRect) -> Path {
    let scale = min(rect.width, rect.height) / 24
    let xOffset = (rect.width - 24 * scale) / 2
    let yOffset = (rect.height - 24 * scale) / 2
    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
      CGPoint(x: xOffset + x * scale, y: yOffset + y * scale)
    }

    var path = Path()
    path.move(to: point(12, 3))
    path.addLine(to: point(12, 21))
    path.move(to: point(12, 3))
    path.addLine(to: point(18, 8))
    path.addLine(to: point(6, 18))
    path.move(to: point(6, 6))
    path.addLine(to: point(18, 16))
    path.addLine(to: point(12, 21))
    return path
  }
}

@MainActor
final class MacPauseMenuHandler: NSObject {
  var onPause: ((TimeInterval?) -> Void)?
  var onCustom: (() -> Void)?

  @objc func select1Hour() { onPause?(60 * 60) }
  @objc func select3Hours() { onPause?(3 * 60 * 60) }
  @objc func select6Hours() { onPause?(6 * 60 * 60) }
  @objc func selectCustom() { onCustom?() }
  @objc func selectUntilResume() { onPause?(nil) }

  func makeMenu() -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false

    let item1 = NSMenuItem(title: "1 hour", action: #selector(select1Hour), keyEquivalent: "")
    item1.target = self
    menu.addItem(item1)

    let item3 = NSMenuItem(title: "3 hours", action: #selector(select3Hours), keyEquivalent: "")
    item3.target = self
    menu.addItem(item3)

    let item6 = NSMenuItem(title: "6 hours", action: #selector(select6Hours), keyEquivalent: "")
    item6.target = self
    menu.addItem(item6)

    menu.addItem(.separator())

    let itemUntilResume = NSMenuItem(title: "Until I resume", action: #selector(selectUntilResume), keyEquivalent: "")
    itemUntilResume.target = self
    menu.addItem(itemUntilResume)

    menu.addItem(.separator())
    let itemCustom = NSMenuItem(title: "Custom…", action: #selector(selectCustom), keyEquivalent: "")
    itemCustom.target = self
    menu.addItem(itemCustom)
    return menu
  }

  func show() {
    let menu = makeMenu()
    if let event = NSApp.currentEvent, let window = event.window, let contentView = window.contentView {
      let location = contentView.convert(event.locationInWindow, from: nil)
      menu.popUp(positioning: nil, at: location, in: contentView)
    } else {
      menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
  }
}

struct MacSessionView: View {
  let peers: [PeerTrustRecord]
  @Bindable var model: MacSessionModel
  @Bindable var lan: MacLanSessionModel
  @Bindable var connectionPause: MacConnectionPauseModel
  @Bindable var phonePower: MacPhonePowerModel
  @Binding var details: Bool
  @Binding var diagnostics: Bool
  var workspaceHeader = false
  var showWorkspaceDivider = true
  var companion = false
  var compact = false
  var keyboardTrackpad: MacKeyboardTrackpadModel?
  var focusedPeer: String?
  var discovery: MacDiscoveryModel?
  var canDiscover = true
  var automaticEnabled = true
  @State private var securityExpanded = false
  @State private var showCustomPause = false
  @State private var customPauseHours = 1
  @State private var customPauseMinutes = 0
  @State private var pauseMenuHandler = MacPauseMenuHandler()
  var onManageDevices: @MainActor () -> Void
  var onOpenDevice: @MainActor (String) -> Void = { _ in }
  var onRenamePeer: (@MainActor (DeviceIdentity) -> Void)?
  var onChoosePhone: @MainActor () -> Void = {}
  var onOpenDiagnostics: @MainActor () -> Void = {}
  @AppStorage("ui.fontScale") private var fontScale = 1.0
  @Environment(\.colorScheme) private var scheme
  private var androidPeers: [PeerTrustRecord] { peers.filter { $0.peer.platform == "android" } }
  private var device: DeviceIdentity? {
    let peers = orderedAndroidPeers
    return peers.first { $0.peer.deviceId == focusedPeer }?.peer
      ?? peers.first { $0.peer == model.authenticatedPeer || $0.peer == lan.authenticatedPeer }?.peer
      ?? peers.first { $0.peer == model.selectedPeer }?.peer ?? peers.first?.peer
  }
  private func ownsBluetooth(_ peer: DeviceIdentity) -> Bool {
    let current = model.authenticatedPeer ?? model.selectedPeer
    return current.map { $0.deviceId == peer.deviceId && $0.fingerprint == peer.fingerprint } ?? true
  }
  private var ownsBluetooth: Bool {
    guard let device else { return true }
    return ownsBluetooth(device)
  }
  private var ownsLan: Bool {
    guard let current = lan.authenticatedPeer ?? lan.selectedPeer, let device else { return true }
    return current.deviceId == device.deviceId && current.fingerprint == device.fingerprint
  }
  private var peerAvailable: Bool {
    (!(model.allowing || model.automatic) || ownsBluetooth) && (!lan.allowing || ownsLan)
  }
  private var peerPauseStatus: String? {
    device.flatMap { connectionPause.status(for: $0) }
  }
  private func pauseStatus(for peer: DeviceIdentity) -> String? {
    if ownsBluetooth(peer), let status = model.connectionPauseStatus { return status }
    return connectionPause.status(for: peer)
  }
  private var automaticArmed: Bool {
    ownsBluetooth && model.automaticArmed
  }
  private var presentation: ConnectionPresentation {
    ConnectionPresentation(bluetooth: ownsBluetooth ? model.state : "Disconnected", lan: ownsLan ? lan.state : "Disconnected",
      bluetoothAllowing: ownsBluetooth && model.allowing, lanAllowing: ownsLan && lan.allowing,
      automatic: ownsBluetooth && model.automaticArmed,
      paused: (ownsBluetooth && model.connectionPauseStatus != nil) || peerPauseStatus != nil)
  }

  var body: some View {
    Group {
      if compact { compactOverview } else if companion {
        if details {
          VStack(alignment: .leading, spacing: 16) {
            Button("Back") { details = false }.buttonStyle(AniCeButtonStyle())
            detailContent
          }
        } else { overview }
      } else {
        Group { if workspaceHeader { workspaceSummary } else { overview } }
          .frame(maxWidth: .infinity, alignment: .leading)
          .sheet(isPresented: $details) {
            AniCeScrollView {
              VStack(alignment: .leading, spacing: 16) {
                detailContent
                HStack {
                  Spacer()
                  Button("Done") { details = false }.buttonStyle(AniCeButtonStyle(prominent: true)).keyboardShortcut(.cancelAction)
                }
              }.padding(24)
            }.frame(minWidth: 400, idealWidth: 460, maxHeight: 700)
              .preferredColorScheme(scheme)
              .foregroundStyle(AniCePalette.primaryText(scheme))
              .background(AniCePalette.surface(scheme))
              .tint(AniCePalette.primaryText(scheme))
          }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func disconnectDevice(_ peer: DeviceIdentity) {
    keyboardTrackpad?.deviceWasDisconnected(peer)
    model.disconnect()
    lan.disconnect()
  }

  private func disconnectSelectedDevice() {
    if let device { keyboardTrackpad?.deviceWasDisconnected(device) }
    model.disconnect()
    lan.disconnect()
  }

  private func perform(_ action: ConnectionPresentation.Action, peer: DeviceIdentity?) {
    switch action {
    case .disconnect:
      if let peer { disconnectDevice(peer) } else { disconnectSelectedDevice() }
    case .cancel:
      // Cancel stops this attempt and pauses Auto connect until the user chooses Connect.
      model.cancelAttempt()
      lan.cancelAttempt()
    case .stop:
      model.disconnect()
      lan.disconnect()
    case .allow, .retry:
      connectionPause.clear()
      model.connectDevice(peer ?? device, alongside: lan)
    }
  }

  private func pauseAutomatic(for duration: TimeInterval?) {
    if let device { model.selectedPeer = device }
    model.pauseAutomatic(for: duration)
    if model.connectionPauseStatus == nil { lan.disconnect() }
  }

  private var connectionSummaryText: String {
    (ownsBluetooth ? model.connectionPauseStatus : nil)
      ?? (ownsLan && lan.verifyingConnection
        ? (ownsBluetooth && model.state == "Secured" ? "Connected · Checking LAN" : "Checking LAN")
        : presentation.connected ? "Connected" : peerPauseStatus ?? presentation.summary)
  }

  private var connectionStatusValue: String {
    connectionAccessibilityValue(connectionSummaryText,
      bluetoothConnected: ownsBluetooth && model.state == "Secured",
      localNetworkConnected: ownsLan && lan.state == "Secured" && !lan.verifyingConnection)
  }

  private func isPeerConnected(_ record: PeerTrustRecord) -> Bool {
    let peer = record.peer
    let bluetoothPeer = model.authenticatedPeer ?? model.selectedPeer
    let ownsBluetooth = bluetoothPeer?.deviceId == peer.deviceId && bluetoothPeer?.fingerprint == peer.fingerprint ||
      (bluetoothPeer == nil && androidPeers.count == 1)
    let ownsLan = lan.authenticatedPeer?.deviceId == peer.deviceId && lan.authenticatedPeer?.fingerprint == peer.fingerprint
    let state = ConnectionPresentation(bluetooth: ownsBluetooth ? model.state : "Disconnected",
      lan: ownsLan ? lan.state : "Disconnected", bluetoothAllowing: ownsBluetooth && model.allowing,
      lanAllowing: ownsLan && lan.allowing, automatic: ownsBluetooth && model.automatic)
    return state.connected
  }

  // In compact overview, show only connected peers when any peer is connected,
  // avoiding menu-bar clutter from disconnected paired devices.
  private var orderedAndroidPeers: [PeerTrustRecord] {
    ConnectionPresentation.primaryPeers(androidPeers, connected: isPeerConnected)
  }

  private var compactOverview: some View {
    VStack(alignment: .leading, spacing: 12) {
      ForEach(orderedAndroidPeers) { record in
        let peer = record.peer
        let bluetoothOwned = ownsBluetooth(peer)
        let lanPeer = lan.authenticatedPeer ?? lan.selectedPeer
        let ownsLan = lanPeer?.deviceId == peer.deviceId && lanPeer?.fingerprint == peer.fingerprint
        let pauseText = pauseStatus(for: peer)
        let state = ConnectionPresentation(bluetooth: bluetoothOwned ? model.state : "Disconnected",
          lan: ownsLan ? lan.state : "Disconnected", bluetoothAllowing: bluetoothOwned && model.allowing,
          lanAllowing: ownsLan && lan.allowing, automatic: bluetoothOwned && model.automaticArmed,
          paused: pauseText != nil)
        let statusText = (bluetoothOwned ? model.connectionPauseStatus : nil)
          ?? (ownsLan && lan.verifyingConnection
            ? (bluetoothOwned && model.state == "Secured" ? "Connected · Checking LAN" : "Checking LAN")
            : state.connected ? "Connected" : pauseText ?? state.summary)
        let occupied = model.allowing || lan.allowing || model.automatic
        HStack(spacing: 8) {
          Button { onOpenDevice(peer.deviceId) } label: {
            HStack(spacing: 8) {
              VStack(alignment: .leading, spacing: 3) {
                Text(peer.displayName).font(.subheadline.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                ConnectionStatusLine(text: statusText,
                  bluetoothConnected: bluetoothOwned && model.state == "Secured",
                  localNetworkConnected: ownsLan && lan.state == "Secured" && !lan.verifyingConnection,
                  color: state.connected ? AniCePalette.success(scheme) : AniCePalette.secondaryText(scheme),
                  power: state.connected ? phonePower.shortSummary(for: peer) : nil)
                  .font(.caption).fixedSize(horizontal: false, vertical: true)
              }.frame(maxWidth: .infinity, alignment: .leading)
              Spacer(minLength: 4)
              Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(AniCePalette.secondaryText(scheme))
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .contentShape(RoundedRectangle(cornerRadius: 6))
          }
          .buttonStyle(AniCeHoverButtonStyle())
          .accessibilityLabel("Device details for " + peer.displayName)
          .accessibilityValue(connectionAccessibilityValue(statusText,
            bluetoothConnected: bluetoothOwned && model.state == "Secured",
            localNetworkConnected: ownsLan && lan.state == "Secured" && !lan.verifyingConnection) +
            (state.connected && phonePower.shortSummary(for: peer) != nil ? ". " + phonePower.shortSummary(for: peer)! : ""))

          if !state.connected {
            Button(state.action.rawValue) { perform(state.action, peer: peer) }
              .buttonStyle(AniCeButtonStyle()).controlSize(.small)
              .disabled(occupied && !bluetoothOwned && !ownsLan)
          }
        }
      }
      if lan.allowing && lan.authenticatedPeer == nil {
        Text("Local network · " + lan.state).font(.caption)
        Button("Stop allowing local network", action: lan.disconnect).buttonStyle(AniCeButtonStyle())
      }
      if model.allowing && model.selectedPeer == nil && model.authenticatedPeer == nil && androidPeers.count > 1 {
        Text(presentation.summary + " · Any trusted phone").font(.caption)
        Button("Cancel") { perform(.cancel, peer: nil) }.buttonStyle(AniCeButtonStyle())
      }
    }
  }

  private var automaticControl: some View {
    Toggle("Auto connect", isOn: Binding(
      get: { automaticArmed },
      set: { enabled in
        if enabled { connectionPause.clear() }
        model.selectedPeer = device
        model.setAutomatic(enabled)
      }))
      .toggleStyle(AniCePreferenceToggleStyle())
      .disabled(androidPeers.isEmpty || !automaticEnabled || !peerAvailable)
  }

  private var pauseMenu: some View {
    Button {
      if model.connectionPauseStatus != nil {
        model.resumeAutomaticPause()
        return
      }
      pauseMenuHandler.onPause = { pauseAutomatic(for: $0) }
      pauseMenuHandler.onCustom = {
        DispatchQueue.main.async { showCustomPause = true }
      }
      pauseMenuHandler.show()
    } label: {
      HStack(spacing: 5) {
        Image(systemName: model.connectionPauseStatus == nil ? "pause.circle" : "play.circle")
        Text(model.connectionPauseStatus == nil ? "Pause" : "Resume")
        if model.connectionPauseStatus == nil {
          Image(systemName: "chevron.down")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(AniCePalette.secondaryText(scheme))
        }
      }
    }
    .buttonStyle(AniCeButtonStyle())
    .disabled(!peerAvailable || (!model.automatic && model.connectionPauseStatus == nil))
    .help(!peerAvailable ? "Another phone is using this connection." :
      model.connectionPauseStatus != nil ? "Resume Auto connect." :
      model.automatic ? "Pause Auto connect." : "Turn on Auto connect to pause it.")
    .popover(isPresented: $showCustomPause, arrowEdge: .bottom) {
      customPausePopover
    }
  }

  private var customPausePopover: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Custom pause").font(.headline)
      Text("Auto connect resumes after this time.")
        .font(.callout).foregroundStyle(AniCePalette.secondaryText(scheme))
      Stepper("\(customPauseHours) hour\(customPauseHours == 1 ? "" : "s")",
        value: $customPauseHours, in: 0...720)
      Stepper("\(customPauseMinutes) minute\(customPauseMinutes == 1 ? "" : "s")",
        value: $customPauseMinutes, in: 0...59)
      HStack {
        Spacer()
        Button("Cancel") { showCustomPause = false }
          .buttonStyle(AniCeButtonStyle())
        Button("Pause") {
          let duration = TimeInterval(customPauseHours * 3600 + customPauseMinutes * 60)
          pauseAutomatic(for: duration)
          showCustomPause = false
        }
        .buttonStyle(AniCeButtonStyle(prominent: true))
        .disabled(customPauseHours == 0 && customPauseMinutes == 0)
      }
    }
    .padding(16)
    .frame(width: 280)
    .foregroundStyle(AniCePalette.primaryText(scheme))
    .background(AniCePalette.surface(scheme))
  }

  private var workspaceSummary: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 16) {
        workspaceName
        Spacer(minLength: 8)
        workspaceActions
      }
      VStack(alignment: .leading, spacing: 12) {
        workspaceName
        HStack(spacing: 12) { workspaceActions }
      }
    }.padding(.bottom, showWorkspaceDivider ? 16 : 0)
      .overlay(alignment: .bottom) {
        if showWorkspaceDivider { Divider() }
      }
  }

  private var workspaceName: some View {
    Button {
      if let device { onOpenDevice(device.deviceId) }
      else { onManageDevices() }
    } label: {
      VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 8) {
          Image(systemName: "iphone").foregroundStyle(AniCePalette.secondaryText(scheme)).accessibilityHidden(true)
          Text(device?.displayName ?? "Your phone").font(.system(size: 15, weight: .medium))
          Image(systemName: "chevron.forward").font(.caption).foregroundStyle(AniCePalette.secondaryText(scheme)).accessibilityHidden(true)
        }
        .fixedSize(horizontal: false, vertical: true)
        ConnectionStatusLine(text: connectionSummaryText,
          bluetoothConnected: ownsBluetooth && model.state == "Secured",
          localNetworkConnected: ownsLan && lan.state == "Secured" && !lan.verifyingConnection,
          color: AniCePalette.secondaryText(scheme),
          power: presentation.connected ? phonePower.shortSummary(for: device) : nil).font(.callout)
          .fixedSize(horizontal: presentation.connected, vertical: !presentation.connected)
      }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }.buttonStyle(AniCeHoverButtonStyle()).accessibilityLabel("Open Devices for " + (device?.displayName ?? "your phone"))
      .accessibilityValue(connectionStatusValue + (presentation.connected && phonePower.shortSummary(for: device) != nil ? ". " + phonePower.shortSummary(for: device)! : ""))
  }

  @ViewBuilder private var workspaceActions: some View {
    pauseMenu
    if !presentation.connected {
      Button(presentation.action.rawValue) { perform(presentation.action, peer: device) }
        .buttonStyle(AniCeButtonStyle()).controlSize(.small).disabled(!peerAvailable)
    }
    Menu {
      if lan.allowing {
        Button(lan.state == "Secured" ? "Disconnect LAN" : "Stop allowing LAN", action: lan.disconnect).disabled(!ownsLan)
      } else {
        Button("Allow LAN") { connectionPause.clear(); lan.allow(selected: device, bluetoothAllowing: model.allowing) }.disabled(!peerAvailable)
      }
      Button("Connection details") { diagnostics = false; details = true }
      Button("Devices", action: onManageDevices)
    } label: { Image(systemName: "ellipsis").frame(width: 24, height: 24) }
      .menuStyle(.borderlessButton).aniCeControlFeedback()
      .fixedSize().accessibilityLabel("Connection options")
  }

  private var overview: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 16) {
        Image(systemName: "iphone").font(.system(size: 24)).foregroundStyle(AniCePalette.secondaryText(scheme)).accessibilityHidden(true)
        overviewName
        if let peer = device, let onRenamePeer {
          Button { onRenamePeer(peer) } label: {
            Image(systemName: "pencil").frame(width: 24, height: 24)
          }
          .buttonStyle(AniCeHoverButtonStyle())
          .accessibilityLabel("Edit name on this Mac")
          .help("Edit this phone’s private nickname")
        }
        pauseMenu
        if !presentation.connected {
          Button(presentation.action.rawValue) { perform(presentation.action, peer: device) }
            .buttonStyle(AniCeButtonStyle()).disabled(!peerAvailable)
        }
      }.padding(.vertical, 14).padding(.bottom, 4)
      VStack(alignment: .leading, spacing: 2) {
        Toggle("Auto connect", isOn: Binding(get: { automaticArmed }, set: { enabled in
          if enabled { connectionPause.clear() }
          model.selectedPeer = device; model.setAutomatic(enabled)
        }))
          .toggleStyle(AniCePreferenceToggleStyle(description: "Reconnect when this device is available."))
          .disabled(androidPeers.isEmpty || !automaticEnabled || !peerAvailable)
          .padding(.vertical, 8)
        Divider()
        transportRow("Bluetooth", symbol: "antenna.radiowaves.left.and.right", state: ownsBluetooth ? model.state : "In use by another phone",
          active: ownsBluetooth && (model.allowing || model.state == "Secured"), enabled: peerAvailable,
          connect: { model.selectedPeer = device; connectionPause.clear(); model.allowExplicit() },
          cancel: model.cancelAttempt, disconnect: model.disconnect)
        Divider()
        transportRow("Local network", symbol: "wifi",
          state: ownsLan ? lan.state : "In use by another phone",
          active: ownsLan && (lan.allowing || lan.state == "Secured"), enabled: peerAvailable,
          verifying: ownsLan && lan.verifyingConnection,
          connect: { connectionPause.clear(); lan.allow(selected: device, bluetoothAllowing: model.allowing) },
          cancel: { lan.cancelAttempt() }, disconnect: lan.disconnect)
        Divider()
        DisclosureGroup(isExpanded: $securityExpanded) {
          if let device {
            Text("Security fingerprint").font(.callout).foregroundStyle(AniCePalette.secondaryText(scheme))
            Text(device.fingerprint).font(.caption.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          }
          diagnosticContent
        } label: { Text("Security and diagnostics") }.padding(.vertical, 14)
        if ownsBluetooth && model.state == "Failed" { Text(model.status).font(.caption).foregroundStyle(AniCePalette.error(scheme)).padding(.vertical, 8) }
        if ownsLan && lan.state == "Failed" { Text(lan.status).font(.caption).foregroundStyle(AniCePalette.error(scheme)).padding(.vertical, 8) }
      }
      .overlay {
        RoundedRectangle(cornerRadius: 9).stroke(AniCePalette.separator(scheme), lineWidth: 1.25)
          .mask {
            VStack(spacing: 0) {
              Rectangle().frame(height: 10)
              Spacer(minLength: 0)
              Rectangle().frame(height: 10)
            }
          }
          .padding(.horizontal, -8).allowsHitTesting(false)
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
      .foregroundStyle(AniCePalette.primaryText(scheme))
  }

  @ViewBuilder private var overviewName: some View {
    let button = Button { diagnostics = false; details = true } label: {
      VStack(alignment: .leading, spacing: 6) {
        Text(device?.displayName ?? "Any trusted phone").font(.system(size: 14, weight: .medium))
          .fixedSize(horizontal: false, vertical: true)
        ConnectionStatusLine(text: connectionSummaryText,
          bluetoothConnected: ownsBluetooth && model.state == "Secured",
          localNetworkConnected: ownsLan && lan.state == "Secured" && !lan.verifyingConnection,
          color: AniCePalette.secondaryText(scheme),
          power: presentation.connected ? phonePower.shortSummary(for: device) : nil).font(.callout)
      }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }.buttonStyle(AniCeHoverButtonStyle()).accessibilityLabel("Device details for " + (device?.displayName ?? "your phone"))
      .accessibilityValue(connectionStatusValue + (presentation.connected && phonePower.shortSummary(for: device) != nil ? ". " + phonePower.shortSummary(for: device)! : ""))
    if let peer = device, let onRenamePeer {
      button.contextMenu { Button("Edit name on this Mac…") { onRenamePeer(peer) } }
        .highPriorityGesture(LongPressGesture().onEnded { _ in onRenamePeer(peer) })
        .accessibilityAction(named: "Edit name on this Mac") { onRenamePeer(peer) }
    } else { button }
  }

  private func transportRow(_ name: String, symbol: String, state: String, active: Bool, enabled: Bool,
    verifying: Bool = false,
    connect: @escaping () -> Void, cancel: @escaping () -> Void, disconnect: @escaping () -> Void) -> some View {
    let inProgress = active || state == "Connecting"
    let label = state == "Secured" ? "Disconnect" : (inProgress ? "Cancel" : "Connect")
    let status = verifying ? "Checking connection…" : connectionStateLabel(state)
    let action = Button(label, action: state == "Secured" ? disconnect : (inProgress ? cancel : connect))
      .buttonStyle(AniCeButtonStyle()).disabled(!inProgress && !enabled)
    return ViewThatFits(in: .horizontal) {
      HStack(spacing: 12) {
        Label(name, systemImage: symbol).fixedSize(horizontal: true, vertical: false)
        Spacer(minLength: 8)
        Text(status).font(.callout).foregroundStyle(AniCePalette.secondaryText(scheme)).fixedSize(horizontal: true, vertical: false)
        action.fixedSize()
      }
      VStack(alignment: .leading, spacing: 8) {
        Label(name, systemImage: symbol)
        HStack {
          Text(status).font(.callout).foregroundStyle(AniCePalette.secondaryText(scheme))
          Spacer(minLength: 8)
          action
        }
      }
    }.padding(.vertical, 10)
  }

  private func connectionStateLabel(_ state: String) -> String {
    state == "Secured" ? "Connected" : state
  }

  private var detailContent: some View {
    VStack(alignment: .leading, spacing: 22) {
      HStack(alignment: .top) {
        Text(device?.displayName ?? "Connection details").font(.system(size: 20, weight: .medium))
        Spacer()
        Button { details = false } label: { Image(systemName: "xmark") }.buttonStyle(AniCeHoverButtonStyle()).accessibilityLabel("Close connection details")
      }
      HStack(spacing: 12) {
        ConnectionStatusLine(text: connectionSummaryText,
          bluetoothConnected: ownsBluetooth && model.state == "Secured",
          localNetworkConnected: ownsLan && lan.state == "Secured" && !lan.verifyingConnection,
          color: AniCePalette.secondaryText(scheme),
          power: presentation.connected ? phonePower.shortSummary(for: device) : nil)
        if device != nil { Text("Trusted device") }
      }.font(.callout).foregroundStyle(AniCePalette.secondaryText(scheme))
      VStack(spacing: 14) {
        HStack { Text("Bluetooth"); Spacer(); Text(ownsBluetooth ? connectionStateLabel(model.state) : "In use by another phone").foregroundStyle(AniCePalette.secondaryText(scheme)) }
        HStack { Text("Local network"); Spacer(); Text(ownsLan ? (lan.verifyingConnection ? "Checking connection…" : connectionStateLabel(lan.state)) : "In use by another phone").foregroundStyle(AniCePalette.secondaryText(scheme)) }
      }.font(.callout)
      HStack(spacing: 12) {
        automaticControl
        Spacer()
        pauseMenu
      }
      if let device {
        VStack(alignment: .leading, spacing: 10) {
          Text("Device name: \(device.knownDeviceName)").font(.callout).foregroundStyle(AniCePalette.secondaryText(scheme))
          Text("Security fingerprint").font(.callout).foregroundStyle(AniCePalette.secondaryText(scheme))
          Text(device.fingerprint).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true).padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(AniCePalette.background(scheme), in: RoundedRectangle(cornerRadius: 8))
        }
      }
      Divider()
      DisclosureGroup("Diagnostics") { diagnosticContent }
    }
  }

  private var diagnosticContent: some View {
    VStack(alignment: .leading, spacing: 12) {
      if companion {
        if androidPeers.count > 1 {
          Button("Choose allowed phone…", action: onChoosePhone).buttonStyle(AniCeButtonStyle())
        }
        Button("Manage devices", action: onManageDevices).buttonStyle(AniCeButtonStyle())
      } else if androidPeers.count > 1 || model.selectedPeer != nil {
        Picker("Allow", selection: Binding(
          get: { model.selectedPeer?.deviceId ?? "" },
          set: { id in model.selectedPeer = androidPeers.first { $0.peer.deviceId == id }?.peer }
        )) {
          Text("Any trusted phone").tag("")
          ForEach(androidPeers) { record in
            Text(record.peer.displayName + " · " + record.peer.fingerprint.prefix(8)).tag(record.peer.deviceId)
          }
        }.disabled(model.allowing || lan.allowing)
      }
      Divider()
      Text("Bluetooth · " + (ownsBluetooth ? connectionStateLabel(model.state) : "Connected to another phone")).font(.subheadline.weight(.medium))
      Text(ownsBluetooth ? model.status : "Open the connected phone to manage its Bluetooth session.").font(.callout).foregroundStyle(AniCePalette.secondaryText(scheme))
      if model.allowing {
        Button(model.state == "Secured" ? "Disconnect Bluetooth" : "Stop allowing Bluetooth", action: model.disconnect).disabled(!ownsBluetooth)
      } else { Button("Allow Bluetooth connections") { model.selectedPeer = device; connectionPause.clear(); model.allowExplicit() }.disabled(!peerAvailable) }
      Divider()
      Text("Local network · " + (ownsLan ? connectionStateLabel(lan.state) : "Connected to another phone")).font(.subheadline.weight(.medium))
      Text(ownsLan ? lan.status : "Open the connected phone to manage its local-network session.").font(.callout).foregroundStyle(AniCePalette.secondaryText(scheme))
      if lan.allowing {
        Button(lan.state == "Secured" ? "Disconnect local network" : "Stop allowing local network", action: lan.disconnect).disabled(!ownsLan)
      } else {
        Button("Allow local-network connections") { connectionPause.clear(); lan.allow(selected: device, bluetoothAllowing: model.allowing) }
        .disabled(!peerAvailable)
      }
      VStack(alignment: .leading, spacing: 0) {
        Button { diagnostics.toggle() } label: {
          HStack {
            Image(systemName: diagnostics ? "chevron.down" : "chevron.right")
            Text("Connection checks and discovery")
            Spacer()
          }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(AniCeHoverButtonStyle())
        .accessibilityValue(diagnostics ? "Expanded" : "Collapsed")
        if diagnostics {
          VStack(alignment: .leading, spacing: 12) {
            Text("A check appears as received on the other device. The sender confirms when its reply arrives.")
              .font(.caption).foregroundStyle(AniCePalette.secondaryText(scheme))
            Text("Bluetooth checks received: \(ownsBluetooth ? model.receivedChecks : 0)")
            if ownsBluetooth && model.status.localizedCaseInsensitiveContains("check") {
              Text(model.status).font(.caption).foregroundStyle(AniCePalette.secondaryText(scheme))
            }
            if ownsBluetooth && model.state == "Secured" { Button("Send Bluetooth check", action: model.checkConnection) }
            else { Text("Connect over Bluetooth to send a check.").font(.caption).foregroundStyle(AniCePalette.secondaryText(scheme)) }
            Text("Local-network checks received: \(ownsLan ? lan.receivedChecks : 0)")
            if ownsLan && lan.status.localizedCaseInsensitiveContains("check") {
              Text(lan.status).font(.caption).foregroundStyle(AniCePalette.secondaryText(scheme))
            }
            if ownsLan && lan.state == "Secured" { Button("Send local-network check", action: lan.checkConnection) }
            else { Text("Connect over the local network to send a check.").font(.caption).foregroundStyle(AniCePalette.secondaryText(scheme)) }
            if let discovery {
              Text("Nearby discovery compatibility check").font(.subheadline.weight(.medium))
              if !canDiscover { Text("Stop Bluetooth admission or pairing before checking discovery.").font(.caption) }
              MacDiscoveryView(model: discovery).disabled(!canDiscover)
            } else { Button("Check nearby discovery…", action: onOpenDiagnostics) }
          }.padding(.top, 8)
        }
      }
      if peerAvailable && (model.allowing || lan.allowing || model.automatic) {
        Button("Disconnect all") {
          if let device { keyboardTrackpad?.deviceWasDisconnected(device) }
          else { keyboardTrackpad?.disconnect() }
          model.disconnect()
          lan.disconnect()
        }
      }
    }
    .buttonStyle(AniCeButtonStyle())
  }
}
