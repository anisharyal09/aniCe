// SPDX-License-Identifier: GPL-3.0-or-later
// Hosts workspace navigation and presentation leases for application-owned native features.
import AppKit
import SwiftUI
import Observation
import UserNotifications

struct MainWindowView: View {
  let delegate: AppDelegate
  @Bindable var identity: IdentityViewModel
  let discovery: MacDiscoveryModel
  let pairing: MacPairingModel
  let session: MacSessionModel
  let lan: MacLanSessionModel
  let audioSharing: MacAudioSharingModel
  let phoneAudio: MacPhoneAudioModel
  let screenMirroring: MacScreenMirroringModel
  let advanced: MacAdvancedModel
  let connectionPause: MacConnectionPauseModel
  let playback: MacPlaybackModel
  let transfer: MacTransferModel
  let edgeDrop: MacEdgeDropController
  let clipboard: MacClipboardModel
  var guestLan: GuestLanModel? = nil
  var guestTransfer: MacTransferModel? = nil
  var guestClipboard: MacClipboardModel? = nil
  let findDevice: MacFindDeviceModel
  let findNotifier: MacFindDeviceNotifier?
  let sms: MacSmsModel
  let keyboardTrackpad: MacKeyboardTrackpadModel
  let phoneInput: MacPhoneInputModel
  let smsPreferences: SmsPreferences
  let onInitialRender: () -> Void
  @Bindable var dndSync: MacDndSyncModel
  @Bindable var deskDeck: MacDeskDeckModel
  @Bindable var phonePower: MacPhonePowerModel
  @Bindable var navigation: ConnectionNavigation
  @Environment(\.accessibilityReduceMotion) var reduceMotion
  @Environment(\.openWindow) private var openWindow
  @State private var systemAppearance = SystemAppearance()
  @State var settingsCategory = MacSettingsCategory.all
  @State var hoveredAboutLink: String?
  @State var focusedSettingsSection: String?
  @State var settingsFocusToken = UUID()
  @State var settingsScroller = SettingsScrollCoordinator()
  @State var showingLocalIdentity = false
  @State var editingLocalName = false
  @State var nicknamePeer: DeviceIdentity?
  @State var showingGuestSetup = false
  @State var updates = MacUpdateModel.shared
  @State var showingWhatsNew = false
  @State var notificationPermissionStatus: UNAuthorizationStatus?
  var colorScheme: ColorScheme {
    WindowAppearance.stored(appearance).colorScheme(system: systemAppearance.colorScheme)
  }

  private var mediaSurfaceVisible: Bool {
    (navigation.destination == .home && playback.showOnMac) ||
      (navigation.destination == .features && navigation.featurePanel == .playback)
  }

  @AppStorage("window.appearance") var appearance = WindowAppearance.system.rawValue
  @AppStorage("ui.fontScale") var fontScale: Double = 1.0
  @AppStorage("ui.nativeGlass") var nativeGlass = true
  @AppStorage("ui.nativeGlassStyle") private var nativeGlassStyle = NativeGlassStyle.standard.rawValue
  @AppStorage("ui.sidebarPinnedFeatures") private var sidebarPinnedFeatures = AppFeature.defaultPinnedToSidebar
  @AppStorage("ui.advancedToolsEnabled") var advancedToolsEnabled = false
  private var pinnedFeatures: [AppFeature] { AppFeature.favourites(in: sidebarPinnedFeatures) }
  @Environment(\.accessibilityReduceTransparency) var reduceTransparency

  var body: some View {
    playbackLifecycle
  }

  // Lifecycle modifiers stay grouped in small view expressions so older SwiftUI compilers can type-check them.
  private var playbackLifecycle: some View {
    connectionLifecycle
      .onChange(of: navigation.destination) { _, destination in
        if destination != .settings { showingWhatsNew = false }
        presentPlayback()
      }
      .onChange(of: navigation.featurePanel) { _, _ in presentPlayback() }
      .onChange(of: playback.showOnMac) { _, _ in presentPlayback() }
      .onChange(of: advancedToolsEnabled) { _, enabled in
        if !enabled && navigation.destination == .advanced {
          navigation.select(.features)
        }
        advanced.notifyEnabledPreferenceChanged()
      }
      .onDisappear {
        playback.presented("main", false)
        updates.windowClosed()
        showingWhatsNew = false
      }
      .onAppear {
        updateKeyboardTrackpadTargets()
        sms.isMessagesActive = { NSApp.isActive && navigation.destination == .features && navigation.featurePanel == .messages }
        presentPlayback()
        let action = openWindow
        delegate.reopenMainWindow = {
          action(id: "main")
          playback.presented("main", mediaSurfaceVisible)
        }
      }
  }

  private var connectionLifecycle: some View {
    startupLifecycle
      .onChange(of: session.authenticatedPeer) { _, _ in updateKeyboardTrackpadTargets() }
      .onChange(of: lan.authenticatedPeer) { _, _ in updateKeyboardTrackpadTargets() }
      .onChange(of: navigation.focusedPeer) { _, _ in updateKeyboardTrackpadTargets() }
      // Pairing signs the identity snapshot captured by its invitation; renaming requires a fresh invitation.
      .onChange(of: identity.local?.identity.deviceName) { old, new in
        if old != nil, old != new, pairing.active {
          pairing.cancel(message: "Device name updated. Start a fresh invitation to share it.")
          pairing.nearbyAvailabilityChanged()
        }
      }
  }

  private var startupLifecycle: some View {
    windowContent
      .task {
        // Confirm before anything else can delay the update helper's startup watchdog.
        updates.confirmStartup()
        await Task.yield()
        onInitialRender()
        if !IdentityView.isTesting && identity.local == nil {
          await identity.load()
          if identity.local != nil { await pairing.refresh() }
        }
      }
      .onChange(of: identity.local?.identity.fingerprint) { _, _ in Task { await pairing.refresh() } }
      .onChange(of: pairing.peers.map(\.peer)) { _, _ in updateKeyboardTrackpadTargets() }
      .onChange(of: pairing.peers.isEmpty) { _, empty in
        if !empty && !pairing.active && discovery.nearbyAvailable { discovery.stop() }
      }
  }

  private func presentPlayback() {
    if !IdentityView.isTesting { playback.presented("main", mediaSurfaceVisible) }
  }

  private var windowContent: some View {
    NavigationSplitView {
      sidebarContent
    } detail: {
      detailContent
    }
    .disabled(showingWhatsNew)
    .accessibilityHidden(showingWhatsNew)
    .overlay {
      if showingWhatsNew, let notes = BundledWhatsNew.installed {
        WhatsNewOverlay(notes: notes, onDismiss: { showingWhatsNew = false }) {
          navigation.openGuide(notes.guideTopic)
        }
      }
    }
    .sheet(isPresented: $showingLocalIdentity) {
      IdentityView(model: identity).preferredColorScheme(colorScheme)
    }
    .sheet(isPresented: $editingLocalName) {
      MacDeviceNamePanel(model: identity).preferredColorScheme(colorScheme)
    }
    .sheet(isPresented: Binding(get: { nicknamePeer != nil }, set: { if !$0 { nicknamePeer = nil } })) {
      if let peer = nicknamePeer {
        MacNicknamePanel(model: pairing, peer: peer).preferredColorScheme(colorScheme)
      }
    }
    .onChange(of: updates.reviewing) { _, reviewing in
      if reviewing { showingWhatsNew = false }
    }
    .onChange(of: updates.checking) { _, checking in
      if checking { showingWhatsNew = false }
    }
    .onChange(of: navigation.settingsSectionRequest) { _, _ in
      showingWhatsNew = false
    }
    .onKeyPress(.escape) {
      guard !showingLocalIdentity, !editingLocalName, nicknamePeer == nil, !updates.reviewing else { return .ignored }
      if showingWhatsNew {
        showingWhatsNew = false
        return .handled
      }
      guard navigation.isFeaturePanelVisible else { return .ignored }
      navigation.closeFeature()
      return .handled
    }
    .disclosureGroupStyle(ClickableDisclosureStyle())
    .preferredColorScheme(colorScheme)
    .frame(minWidth: 620, minHeight: 420)
    .tint(AniCePalette.primaryText(colorScheme))
    .font(.system(size: 13 * fontScale))
  }

  private var sidebarContent: some View {
    let sidebarMinimumWidth = MainWindowSizing.sidebarMinimumWidth(fontScale: fontScale)
    return VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        Image("BrandMark")
          .resizable().scaledToFit()
          .frame(width: MainWindowSizing.sidebarIconSize, height: MainWindowSizing.sidebarIconSize)
          .accessibilityHidden(true)
        AniCeWordmark(size: 21 * fontScale, weight: .semibold)
      }
      .foregroundStyle(AniCePalette.primaryText(colorScheme))
      .padding(.horizontal, MainWindowSizing.sidebarInset).padding(.top, 28).padding(.bottom, 24)
      AniCeScrollView {
        VStack(alignment: .leading, spacing: 0) {
          Text("Workspace").font(.system(size: 11 * fontScale)).foregroundStyle(AniCePalette.secondaryText(colorScheme))
            .padding(.horizontal, MainWindowSizing.sidebarInset).padding(.bottom, 12)
          ForEach([AppDestination.home, .devices, .features]) { sidebarItem($0) }
          if advancedToolsEnabled {
            sidebarItem(.advanced)
          }
          if !pinnedFeatures.isEmpty {
            Text("Pinned").font(.system(size: 11 * fontScale))
              .foregroundStyle(AniCePalette.secondaryText(colorScheme))
              .padding(.horizontal, MainWindowSizing.sidebarInset).padding(.top, 12).padding(.bottom, 12)
            ForEach(pinnedFeatures) { feature in
              sidebarButton(title: feature.title, symbol: feature.symbol,
                selected: navigation.destination == .features && navigation.featurePanel == feature) {
                navigation.openFeature(feature)
              }
              .contextMenu {
                Button("Unpin from Sidebar") { sidebarPinnedFeatures = feature.toggled(in: sidebarPinnedFeatures) }
              }
            }
          }
        }
      }
      Spacer(minLength: 24)
      sidebarItem(.settings)
      sidebarItem(.about)
    }
    .padding(.horizontal, MainWindowSizing.sidebarInset).padding(.bottom, 24)
    .navigationSplitViewColumnWidth(min: sidebarMinimumWidth,
      ideal: sidebarMinimumWidth + MainWindowSizing.sidebarBreathingRoom,
      max: MainWindowSizing.sidebarMaximumWidth)
    .aniCeSurface(secondary: true)
    .overlay(alignment: .trailing) { AniCePalette.separator(colorScheme).frame(width: 0.5) }
    .overlay(alignment: .top) { AniCePalette.separator(colorScheme).frame(height: 0.5) }
    .toolbar {
      ToolbarItemGroup(placement: .navigation) {
        Button { navigation.goBack() } label: { Image(systemName: "arrow.left") }
          .disabled(!navigation.canGoBack).help("Back")
          .accessibilityLabel("Back")
        Button { navigation.goForward() } label: { Image(systemName: "arrow.right") }
          .disabled(!navigation.canGoForward).help("Forward")
          .accessibilityLabel("Forward")
      }
    }
  }

  private var detailContent: some View {
    VStack(spacing: 0) {
      MacUpdateNotice(model: updates)
      if pairing.trustedPeersLoaded && pairing.peers.isEmpty && !pairing.trustRecoveryNeeded &&
          (!pairing.active || pairing.nearbyEnabled) && !session.allowing {
        HStack(spacing: 12) {
          VStack(alignment: .leading, spacing: 4) {
            Text("Nearby setup").font(.subheadline.weight(.medium))
            Text(pairing.nearbySetupDetail)
              .font(.caption).foregroundStyle(AniCePalette.secondaryText(colorScheme))
          }
          Spacer()
          if pairing.nearbyNeedsSettings {
            Button("Open Settings", action: pairing.openNearbySettings)
              .buttonStyle(AniCeButtonStyle())
          } else if discovery.session.recovery == .permissionSettings ||
              discovery.session.recovery == .bluetoothSettings {
            Button("Open Settings", action: discovery.openSettings)
              .buttonStyle(AniCeButtonStyle())
          }
          if pairing.nearbyEnabled {
            Button("Pause") { pairing.pauseNearby() }
              .buttonStyle(AniCeButtonStyle())
          } else {
            Button("Find nearby") { pairing.resumeNearby() }
              .buttonStyle(AniCeButtonStyle())
          }
          Button("Manual pair") { pairing.pauseNearby(); navigation.show(.devices, route: .pairing) }
            .buttonStyle(AniCeButtonStyle())
        }.padding(16).background(AniCePalette.surface(colorScheme))
      }
      pendingRequestRows
      destinationContent
    }
    .navigationTitle("aniCe")
    .modifier(GuideToolbarModifier(commandBarButton: commandBarToolbarButton, button: guideToolbarButton))
    .toolbarBackground(nativeGlass && !reduceTransparency
      ? (NativeGlassStyle.stored(nativeGlassStyle) == .vibrant
        ? AnyShapeStyle(.thinMaterial) : AnyShapeStyle(.regularMaterial))
      : AnyShapeStyle(AniCePalette.background(colorScheme)), for: .windowToolbar)
    .toolbarBackground(.visible, for: .windowToolbar)
    .background(AniCePalette.background(colorScheme))
    .overlay(alignment: .top) { AniCePalette.separator(colorScheme).frame(height: 0.5) }
    .background(TitlebarWordmarkFormatter(colorScheme: colorScheme))
    .overlay {
      if pairing.nearbyEnabled, pairing.comparisonCode != nil,
        ["comparison", "waiting"].contains(pairing.phase),
        navigation.deviceRoute != .pairing, !showingLocalIdentity {
        ZStack {
          AniCePalette.background(colorScheme).opacity(0.75).ignoresSafeArea()
          MacComparisonCard(model: pairing).frame(maxWidth: 420).padding(24)
        }
      }
    }
  }

  @ViewBuilder private var pendingRequestRows: some View {
    if let message = updates.recoveryMessage, !updates.recoveryBannerDismissed {
      PendingRequestRow(title: "Previous in-app update didn’t finish", detail: message,
        onDismiss: updates.dismissRecoveryBanner) {
          navigation.openSettings(section: "updates")
        }
    }
    if pairing.active && !["nearby", "comparison", "waiting", "cooldown"].contains(pairing.phase) &&
        !(navigation.destination == .devices && navigation.deviceRoute == .pairing) {
      PendingRequestRow(title: pairing.phase == "approval" ? "Review pairing" : "Pairing in progress",
        detail: pairing.status) { navigation.show(.devices, route: .pairing) }
    }
    if let offer = transfer.pendingOffer,
      navigation.destination != .home && !(navigation.destination == .features && navigation.featurePanel == .files) {
      let count = offer.files.count
      PendingRequestRow(title: "Incoming files", detail: "\(count) \(count == 1 ? "file" : "files") from \(offer.peerName)") {
        navigation.openFeature(.files)
      }
    }
    if let offer = guestTransfer?.pendingOffer,
      navigation.destination != .home && navigation.destination != .devices {
      let count = offer.files.count
      PendingRequestRow(title: "Incoming temporary files", detail: "\(count) \(count == 1 ? "file" : "files") from \(offer.peerName)") {
        navigation.show(.devices)
      }
    }
  }

  @ViewBuilder private var destinationContent: some View {
    switch navigation.destination {
    case .home: homeContent
    case .devices: devicesContent
    case .features: featureDestination()
    case .advanced:
      AdvancedView(
        model: advanced,
        onOpenBuiltInMirroring: { navigation.openFeature(.screenMirroring) },
        selectedTool: navigation.advancedTool,
        onSelectTool: { navigation.openAdvancedTool($0) }
      )
    case .about: aboutContent
    case .settings: settingsContent
    case .guide: GuideView(initialTopic: navigation.guideTopic).id(navigation.guideTopic)
    }
  }

  private var guideToolbarButton: some View {
    Button {
      navigation.openGuide(currentGuideTopic)
    } label: {
      Image(systemName: "questionmark.circle")
        .font(.system(size: 13.5))
        .foregroundStyle(AniCePalette.secondaryText(colorScheme).opacity(navigation.destination == .guide ? 0.35 : 0.75))
    }
    .buttonStyle(AniCeHoverButtonStyle(feedbackPadding: 4))
    .accessibilityLabel("Open Guide")
    .help(navigation.destination == .guide ? "Showing Guide" : "Open Guide")
    .disabled(navigation.destination == .guide)
  }

  private var commandBarToolbarButton: some View {
    Button {
      CommandBarController.shared.toggle()
    } label: {
      Image(systemName: "terminal")
        .font(.system(size: 13.5 * fontScale, weight: .regular))
        .foregroundStyle(AniCePalette.secondaryText(colorScheme))
        .frame(width: 24, height: 24)
        .contentShape(Rectangle())
    }
    .buttonStyle(AniCeHoverButtonStyle(feedbackPadding: 4))
    .accessibilityLabel("Open Command Bar")
    .help("Command Bar (\(GlobalShortcutPreferences.shared.binding(.commandBar).label))")
  }

  private struct GuideToolbarModifier<CommandBar: View, Item: View>: ViewModifier {
    let commandBarButton: CommandBar
    let button: Item

    func body(content: Content) -> some View {
      if #available(macOS 26.0, *) {
        content.toolbar {
          ToolbarItemGroup(placement: .primaryAction) {
            commandBarButton
            button
          }
          .sharedBackgroundVisibility(.hidden)
        }
      } else {
        content.toolbar {
          ToolbarItemGroup(placement: .primaryAction) {
            commandBarButton
            button
          }
        }
      }
    }
  }

  private var currentGuideTopic: GuideTopic? {
    if navigation.destination == .features,
       let feature = navigation.featurePanel {
      switch feature {
      case .keyboardTrackpad: return .controlAndroidAndFloatingKey
      case .messages: return .messagesAndSms
      case .files: return .filesAndEdgeDrop
      case .clipboard: return .clipboardAndQuickSend
      case .findDevice: return .findDeviceAndPing
      case .playback: return .nowPlayingAndAudio
      case .audioSharing: return .audioSharing
      case .screenMirroring: return .screenMirroring
      }
    }
    switch navigation.destination {
    case .home, .features, .about, .guide: return nil
    case .advanced: return .advancedScrcpy
    case .devices: return .pairingAndConnection
    case .settings:
      if navigation.settingsRoute == .about { return nil }
      if navigation.settingsRoute == .identity { return .pairingAndConnection }
      if settingsCategory == .permissions { return .permissions }
      if settingsCategory == .shortcuts { return .companionAndShortcuts }
      guard let section = navigation.settingsSection,
        settingsCategory == .all || MacSettingsCategory.category(for: section) == settingsCategory else { return nil }
      switch section {
      case "permissions": return .permissions
      case "shortcuts": return .companionAndShortcuts
      case "clipboard": return .clipboardAndQuickSend
      case "file-transfer": return .filesAndEdgeDrop
      case "messages": return .messagesAndSms
      case "dnd-sync": return .dndSync
      case "now-playing": return .nowPlayingAndAudio
      case "desk-deck": return .macDeskDeck
      case "connection": return .pairingAndConnection
      case "advanced": return .advancedScrcpy
      default: return nil
      }
    }
  }

  private func featureDestination() -> some View {
    FeaturesView(playback: playback, transfer: transfer, clipboard: clipboard, findDevice: findDevice,
      sms: sms, keyboardTrackpad: keyboardTrackpad, smsPreferences: smsPreferences,
      findNotifier: findNotifier, peers: pairing.peers, edgeDrop: edgeDrop,
      audioSharing: audioSharing,
      phoneAudio: phoneAudio,
      screenMirroring: screenMirroring,
      lan: lan,
      selectedPhone: session.authenticatedPeer ?? lan.selectedPeer ?? session.selectedPeer,
      connectionPause: connectionPause,
      navigation: navigation,
      advanced: advanced,
      onOpenAdvancedScrcpy: {
        advancedToolsEnabled = true
        navigation.openAdvancedTool(.scrcpy)
      })
  }

  private func updateKeyboardTrackpadTargets() {
    let connected = Set([session.authenticatedPeer, lan.authenticatedPeer].compactMap { $0?.deviceId })
    keyboardTrackpad.updateTargets(pairing.peers.map(\.peer), connectedPeerIDs: connected, peerContextID: navigation.focusedPeer,
      connectedBLEPeerID: session.authenticatedPeer?.deviceId)
  }

  private func sidebarItem(_ destination: AppDestination) -> some View {
    let isPinnedFeatureOpen = destination == .features &&
      navigation.featurePanel.map(pinnedFeatures.contains) == true
    let selected = navigation.destination == destination && !isPinnedFeatureOpen
    return sidebarButton(title: destination.rawValue, symbol: destination.symbol, selected: selected) {
      navigation.select(destination)
    }
  }

  private func sidebarButton(title: String, symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack(spacing: 12) {
        Image(systemName: symbol).frame(width: 18).accessibilityHidden(true)
        Text(title).font(.system(size: 13 * fontScale, weight: selected ? .medium : .regular))
        Spacer(minLength: 0)
      }
      .foregroundStyle(selected ? AniCePalette.primaryText(colorScheme) : AniCePalette.secondaryText(colorScheme))
      .padding(.horizontal, MainWindowSizing.sidebarInset).padding(.vertical, 8)
      .frame(minHeight: 34)
      .background(selected ? AniCePalette.subtleAccent(colorScheme) : Color.clear, in: RoundedRectangle(cornerRadius: 7))
      .overlay {
        if selected {
          RoundedRectangle(cornerRadius: 7).stroke(AniCePalette.separator(colorScheme), lineWidth: 0.5)
        }
      }
      .contentShape(RoundedRectangle(cornerRadius: 7))
    }
    .buttonStyle(AniCeHoverButtonStyle())
    .accessibilityAddTraits(selected ? [.isSelected] : [])
    .padding(.bottom, 4)
  }

}

@MainActor enum MainWindowSizing {
  static let defaultSize = CGSize(width: 960, height: 640)
  static let sidebarIconSize: CGFloat = 27
  static let sidebarInset: CGFloat = 14
  static let sidebarBreathingRoom: CGFloat = 12
  static let sidebarMaximumWidth: CGFloat = 250

  static func sidebarMinimumWidth(fontScale: Double) -> CGFloat {
    let wordmark = ("aniCe" as NSString).size(withAttributes: [
      .font: NSFont.systemFont(ofSize: 21 * fontScale, weight: .semibold)
    ]).width
    let labelFont = NSFont.systemFont(ofSize: 13 * fontScale, weight: .medium)
    let labelWidth = AppDestination.primary.map {
      ($0.rawValue as NSString).size(withAttributes: [.font: labelFont]).width
    }.max() ?? 0
    let contentWidth = max(sidebarIconSize + 8 + wordmark, 18 + 12 + labelWidth)
    // Branding and rows each have an inner inset inside the sidebar's outer inset.
    return ceil((contentWidth + 4 * sidebarInset) / 4) * 4
  }
}

struct ClickableDisclosureStyle: DisclosureGroupStyle {
  func makeBody(configuration: Configuration) -> some View {
    ClickableDisclosureBody(configuration: configuration)
  }
}

private struct ClickableDisclosureBody: View {
  let configuration: DisclosureGroupStyleConfiguration
  @Environment(\.colorScheme) private var scheme
  @Environment(\.isEnabled) private var enabled
  @FocusState private var isFocused: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Button { configuration.isExpanded.toggle() } label: {
        HStack {
          HStack {
            Image(systemName: configuration.isExpanded ? "chevron.down" : "chevron.forward")
              .font(.caption).accessibilityHidden(true)
            configuration.label
          }.aniCeControlFeedback()
          Spacer(minLength: 0)
        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .focusable(enabled, interactions: .edit)
      .focused($isFocused)
      .focusEffectDisabled()
      .onKeyPress(keys: [.space, .return], phases: [.down, .repeat]) { press in
        guard enabled else { return .ignored }
        if press.phase == .down { configuration.isExpanded.toggle() }
        return .handled
      }
      .overlay {
        if enabled && isFocused && KeyboardFocusVisibility.shared.isActive {
          RoundedRectangle(cornerRadius: 6)
            .strokeBorder(AniCePalette.accent(scheme).opacity(0.75), lineWidth: 1.5)
            .allowsHitTesting(false)
        }
      }
      .accessibilityValue(configuration.isExpanded ? "Expanded" : "Collapsed")
      if configuration.isExpanded { configuration.content }
    }
  }
}


// Keeps pending decisions visible while the person visits another section.
struct PendingRequestRow: View {
  let title: String
  let detail: String
  var onDismiss: (() -> Void)? = nil
  let review: () -> Void
  @Environment(\.colorScheme) private var scheme
  var body: some View {
    HStack(spacing: 12) {
      Button(action: review) {
        HStack(spacing: 12) {
          Image(systemName: "info.circle").accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.callout.weight(.medium))
            Text(detail).font(.caption).foregroundStyle(AniCePalette.secondaryText(scheme))
              .fixedSize(horizontal: false, vertical: true)
          }
          Spacer(minLength: 8)
          Text("Review").font(.callout).foregroundStyle(AniCePalette.accent(scheme))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .overlay { RoundedRectangle(cornerRadius: 6).stroke(AniCePalette.separator(scheme)) }
        }
        .padding(.vertical, 12).contentShape(Rectangle())
      }
      .buttonStyle(AniCeHoverButtonStyle())
      .accessibilityLabel(title + ". " + detail + ". Review")
      if let onDismiss {
        Button(action: onDismiss) { Image(systemName: "xmark").frame(width: 24, height: 24) }
          .buttonStyle(AniCeHoverButtonStyle())
          .accessibilityLabel("Dismiss \(title)")
          .help("Dismiss for this session")
      }
    }
    .padding(.horizontal, 24)
    .foregroundStyle(AniCePalette.primaryText(scheme))
    .background(AniCePalette.secondarySurface(scheme))
    .overlay(alignment: .bottom) { Divider() }
  }
}
