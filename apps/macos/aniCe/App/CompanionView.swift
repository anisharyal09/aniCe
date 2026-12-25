// SPDX-License-Identifier: GPL-3.0-or-later
// Presents shared device and transport actions in the native menu-bar companion.
import AppKit
import SwiftUI
import os

struct CompanionView: View {
  static let maximumHeight: CGFloat = 520

  let identity: IdentityViewModel
  let discovery: MacDiscoveryModel
  let pairing: MacPairingModel
  let session: MacSessionModel
  let lan: MacLanSessionModel
  let audioSharing: MacAudioSharingModel
  var phoneAudio: MacPhoneAudioModel? = nil
  var screenMirroring: MacScreenMirroringModel? = nil
  var advanced: MacAdvancedModel? = nil
  let connectionPause: MacConnectionPauseModel
  let playback: MacPlaybackModel
  let transfer: MacTransferModel
  let clipboard: MacClipboardModel
  var guestLan: GuestLanModel? = nil
  var guestTransfer: MacTransferModel? = nil
  var guestClipboard: MacClipboardModel? = nil
  let keyboardTrackpad: MacKeyboardTrackpadModel
  @Bindable var floatingKeyboard: FloatingKeyboardController
  @Bindable var phonePower: MacPhonePowerModel
  let navigation: ConnectionNavigation
  let openMainWindow: () -> Void
  @AppStorage("ui.companionPinnedFeatures") private var companionPinnedFeatures = AppFeature.defaultPinnedToCompanion
  @AppStorage("ui.fontScale") private var fontScale = 1.0
  @Environment(\.colorScheme) private var colorScheme

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(spacing: 12) {
        AniCeWordmark(size: 15, weight: .semibold)
        Spacer()
        Menu {
          Button("Command bar") { CommandBarController.shared.toggle() }
          Divider()
          Button("Manage devices") { navigation.open(.devices, present: openMain) }
          Button("Settings") { navigation.open(.settings, present: openMain) }
          Button("Quit aniCe") { NSApp.terminate(nil) }
        } label: { Image(systemName: "ellipsis").frame(width: 24, height: 24) }
          .menuStyle(.borderlessButton).aniCeControlFeedback()
          .menuIndicator(.hidden).fixedSize().accessibilityLabel("More options")
      }
      .fixedSize(horizontal: false, vertical: true)
      AniCeScrollView {
        VStack(alignment: .leading, spacing: 16) {
          deviceContent
          if let guestLan, let guestTransfer, let guestClipboard, guestLan.phase != .idle {
            Divider()
            MacGuestSessionRow(guestLan: guestLan, guestTransfer: guestTransfer, guestClipboard: guestClipboard, compact: true)
          }
          if pairing.hasTrustedAndroid, clipboard.recent != nil {
            Divider()
            ClipboardActivityView(model: clipboard, compact: true, open: { navigation.openFeature(.clipboard); openMainWindow() })
          }
          if hasLiveActivity {
            Divider()
            liveActivitySection
          }
          Group {
            Divider()
            VStack(alignment: .leading, spacing: 8) {
              sendActions
              if pairing.hasTrustedAndroid,
                 !["Ready to share text", "Clipboard received", "Clipboard delivered"].contains(clipboard.status) {
                Text(clipboard.status).font(.caption).foregroundStyle(AniCePalette.secondaryText(colorScheme))
              }
            }
          }
        }
      }
      footer.fixedSize(horizontal: false, vertical: true)
    }
    .padding(16)
    .frame(width: 350)
    // Bound the actual scroll viewport between the header and footer.
    .frame(maxHeight: Self.maximumHeight)
    .fixedSize(horizontal: false, vertical: true)
    .background(CompanionMaterialBackground())
    .environment(\.aniCeGlassButtons, true)
    .tint(AniCePalette.primaryText(colorScheme))
    .aniCeAppearance()
    .task {
      if !IdentityView.isTesting {
        await identity.load()
        if identity.local != nil { await pairing.refresh() }
      }
    }
  }

  private func openMain() {
    openMainWindow()
  }

  @ViewBuilder private var sendActions: some View {
    VStack(alignment: .leading, spacing: 8) {
      companionActionsGrid
      pinnedQuickActions
    }
  }

  private var companionActionsGrid: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 8) {
        if clipboard.selected.map(clipboard.supports) == true {
          ClipboardSendButton(model: clipboard, compact: true)
            .frame(maxWidth: .infinity)
        }
        Button { PasteTrayController.shared.toggle() } label: {
          Label { Text("Paste tray") } icon: {
            Image(systemName: "rectangle.stack").foregroundStyle(AniCePalette.secondaryText(colorScheme))
          }
        }
        .buttonStyle(AniCeButtonStyle(compact: true))
        .frame(maxWidth: .infinity)
        .accessibilityLabel("Open clipboard tray")
        .help("Open clipboard tray (\(GlobalShortcutPreferences.shared.binding(.tray).label))")
      }

      HStack(spacing: 8) {
        if let sendFilesAction {
          Button(action: sendFilesAction) {
            Label { Text("Send files") } icon: {
              Image(systemName: "paperplane").foregroundStyle(AniCePalette.secondaryText(colorScheme))
            }
          }
          .buttonStyle(AniCeButtonStyle(compact: true))
          .frame(maxWidth: .infinity)
        }
        Button { floatingKeyboard.toggleVisibility() } label: {
          Label {
            Text(floatingKeyboard.isVisible ? "Hide Floating Key" : "Floating Key")
          } icon: {
            Image(systemName: "keyboard").foregroundStyle(AniCePalette.secondaryText(colorScheme))
          }
        }
        .buttonStyle(AniCeButtonStyle(compact: true))
        .frame(maxWidth: .infinity)
        .accessibilityLabel(floatingKeyboard.isVisible ? "Hide Floating Key" : "Show Floating Key")
        .help("Show Floating Key (\(GlobalShortcutPreferences.shared.binding(.floatingKey).label)) or toggle active typing (\(GlobalShortcutPreferences.shared.binding(.floatingKeyInput).label)); right-click for trackpad controls.")
      }
    }
  }

  @ViewBuilder private var pinnedQuickActions: some View {
    let pinned = AppFeature.pinnedToCompanion(in: companionPinnedFeatures)
    if !pinned.isEmpty {
      VStack(alignment: .leading, spacing: 4) {
        Text("Quick actions").font(.system(size: 11 * fontScale, weight: .medium))
          .foregroundStyle(AniCePalette.secondaryText(colorScheme))
          ShortcutFlowLayout(spacing: 6) {
            ForEach(pinned) { feature in
              Button {
                executeQuickAction(feature)
              } label: {
                HStack(spacing: 4) {
                  Image(systemName: feature.symbol).font(.system(size: 10 * fontScale))
                  Text(feature.title).font(.system(size: 11 * fontScale))
                }
                .foregroundStyle(AniCePalette.secondaryText(colorScheme))
                .padding(.horizontal, 7).padding(.vertical, 4)
                .overlay { RoundedRectangle(cornerRadius: 6).stroke(AniCePalette.separator(colorScheme), lineWidth: 0.75) }
              }
              .buttonStyle(AniCeHoverButtonStyle())
            }
          }
      }
    }
  }

  private func executeQuickAction(_ feature: AppFeature) {
    switch feature {
    case .files:
      if let sendFilesAction {
        sendFilesAction()
      } else {
        navigation.openFeature(.files)
        openMain()
      }
    case .keyboardTrackpad, .clipboard, .messages, .findDevice, .playback, .audioSharing, .screenMirroring:
      navigation.openFeature(feature)
      openMain()
    }
  }

  // Gated on idle state, peer compatibility and readiness matching TransferView.idleContent.
  // Hides the row while a transfer is active/visible, avoiding redundant duplicate actions.
  private var sendFilesAction: (() -> Void)? {
    let primaryReady = transfer.state == .idle && transfer.peerConnected && transfer.peerCompatible && !transfer.preparing
    let guestReady = guestTransfer.map { $0.state == .idle && $0.peerConnected && $0.peerCompatible && !$0.preparing && guestLan?.draining != true } ?? false
    guard primaryReady || guestReady else { return nil }
    return {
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
      } else if let guestTransfer {
        promptAndSendTransferFiles(model: guestTransfer)
      }
    }
  }

  private var deviceContent: some View {
    VStack(alignment: .leading, spacing: 16) {
      if pairing.active {
        Text(pairing.status).fixedSize(horizontal: false, vertical: true)
        Button("Review pairing") { navigation.open(.devices, route: .pairing, present: openMain) }
        Button(pairing.nearbyEnabled ? "Pause nearby pairing" : "Stop pairing") {
          if pairing.nearbyEnabled { pairing.pauseNearby() } else { pairing.cancel() }
        }
      } else if session.allowing || lan.allowing || pairing.hasTrustedAndroid {
        MacSessionView(peers: pairing.peers, model: session, lan: lan, connectionPause: connectionPause, phonePower: phonePower,
          details: .constant(false), diagnostics: .constant(false), compact: true, keyboardTrackpad: keyboardTrackpad,
          onManageDevices: { navigation.open(.devices, present: openMain) },
          onOpenDevice: { peer in navigation.open(.devices, peer: peer, present: openMain) })
      } else {
        VStack(alignment: .leading, spacing: 8) {
          Text("Add your Android phone")
            .font(.headline)
          Text("Open aniCe to pair your phone.")
            .font(.caption)
            .foregroundStyle(AniCePalette.secondaryText(colorScheme))
          Button("Add device") { navigation.open(.devices, route: .pairing, present: openMain) }
            .buttonStyle(AniCeButtonStyle())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
  }

  // Shows active audio sharing, built-in mirroring, scrcpy, transfer, or playback rows in the menu-bar popover.
  private var hasLiveActivity: Bool {
    audioSharing.active || phoneAudio?.active == true || screenMirroring?.active == true || (advanced?.runningSerials.isEmpty == false) || transfer.preparing || transfer.state != .idle || (playback.showOnMac && playback.compactVisible)
  }

  @ViewBuilder
  private var liveActivitySection: some View {
    if hasLiveActivity {
      VStack(alignment: .leading, spacing: 16) {
        if audioSharing.active {
          liveActivityRow(title: "Audio Sharing · Mac → Phone", symbol: AppFeature.audioSharing.symbol, status: audioSharing.status, open: { navigation.openFeature(.audioSharing); openMain() }) {
            audioSharing.stop()
          }
        } else if let phoneAudio, phoneAudio.active {
          liveActivityRow(title: "Audio Sharing · Phone → Mac", symbol: AppFeature.audioSharing.symbol, status: phoneAudio.status, open: { navigation.openFeature(.audioSharing); openMain() }) {
            phoneAudio.stop()
          }
        }
        if let screenMirroring, screenMirroring.active {
          let status = screenMirroring.peer.map { "\($0.displayName) · \(screenMirroring.status)" } ?? screenMirroring.status
          liveActivityRow(title: "Screen Mirroring", symbol: AppFeature.screenMirroring.symbol, status: status, open: { navigation.openFeature(.screenMirroring); openMain() }) {
            screenMirroring.stop()
          }
        }
        if let advanced, !advanced.runningSerials.isEmpty {
          let runningNames = advanced.devices
            .filter { advanced.runningSerials.contains($0.serial) }
            .map(\.displayName)
          let count = advanced.runningSerials.count
          let status = runningNames.isEmpty
            ? "Mirroring \(count) \(count == 1 ? "device" : "devices")"
            : "\(runningNames.joined(separator: ", ")) · Active"
          liveActivityRow(title: "Screen Mirroring · scrcpy", symbol: AppFeature.screenMirroring.symbol, status: status, open: { navigation.openFeature(.screenMirroring); openMain() }) {
            for serial in advanced.runningSerials {
              advanced.stopMirroring(serial: serial)
            }
          }
        }
        if playback.showOnMac && playback.compactVisible {
          MediaView(model: playback, compact: true, visible: playback.companionVisible)
        }
        if transfer.preparing || transfer.state != .idle {
          if playback.showOnMac && playback.compactVisible { Divider() }
          TransferView(model: transfer, compact: true)
        }
      }
    }
  }

  private func liveActivityRow(title: String, symbol: String, status: String, open: @escaping () -> Void, stop: @escaping () -> Void) -> some View {
    HStack(spacing: 8) {
      Button(action: open) {
        VStack(alignment: .leading, spacing: 4) {
          Label(title, systemImage: symbol)
          Text(status).font(.caption).foregroundStyle(AniCePalette.secondaryText(colorScheme))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
      }
      .buttonStyle(AniCeHoverButtonStyle())
      Button("Stop", action: stop).buttonStyle(AniCeButtonStyle(compact: true))
    }
  }

  private var footer: some View {
    VStack(spacing: 12) {
      Divider()
      HStack(spacing: 12) {
      Button(action: openMain) {
        HStack(spacing: 5) {
          Text("Open")
          AniCeWordmark(size: 13, weight: .medium)
          Spacer()
          Image(systemName: "arrow.up.right").accessibilityHidden(true)
        }.contentShape(Rectangle())
      }.buttonStyle(AniCeHoverButtonStyle()).foregroundStyle(AniCePalette.accent(colorScheme))
      Link(destination: AniCeSupport.url) {
        Image(systemName: "heart").frame(width: 28, height: 28)
      }.buttonStyle(AniCeHoverButtonStyle())
        .foregroundStyle(AniCePalette.secondaryText(colorScheme))
        .help("Support aniCe").accessibilityLabel("Support aniCe")
      }
    }
  }
}

/// Behind-window vibrancy allows the companion to sample the desktop rather than an opaque hosting surface.
private struct CompanionMaterialBackground: NSViewRepresentable {
  @AppStorage("ui.nativeGlass") private var enabled = true
  @AppStorage("ui.nativeGlassStyle") private var style = NativeGlassStyle.standard.rawValue
  @Environment(\.accessibilityReduceTransparency) private var reduced
  @Environment(\.colorScheme) private var scheme
  func makeNSView(context: Context) -> CompanionMaterialView {
    CompanionMaterialView()
  }
  func updateNSView(_ view: CompanionMaterialView, context: Context) {
    let preset = NativeGlassStyle.stored(style)
    view.blendingMode = .behindWindow
    view.material = .menu
    view.state = enabled && !reduced ? .active : .inactive
    view.wantsLayer = true
    view.layer?.backgroundColor = enabled && !reduced ? nil : NSColor(AniCePalette.surface(scheme)).cgColor
    // A semantic backing distinguishes density without tinting macOS's sampled material.
    view.backing.frame = view.bounds
    view.backing.layer?.backgroundColor = enabled && !reduced
      ? NSColor(AniCePalette.surface(scheme)).withAlphaComponent(preset.navigationBackingOpacity(scheme)).cgColor : nil
  }
}

private final class CompanionMaterialView: NSVisualEffectView {
  let backing = NSView()
  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    backing.wantsLayer = true
    backing.autoresizingMask = [.width, .height]
    addSubview(backing)
  }
  required init?(coder: NSCoder) { fatalError("Use init(frame:)") }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

// Owns status-item presentation only; closing either surface leaves shared sessions running.
@MainActor final class CompanionHost: NSObject, NSPopoverDelegate {
  static weak var currentHost: CompanionHost?
  var isPickingFile = false

  private let item = NSStatusBar.system.statusItem(withLength: 24)
  private let popover = NSPopover()
  private let playback: MacPlaybackModel
  private let floatingKeyboard: FloatingKeyboardController
  private let clipboard: MacClipboardModel
  private let navigation: ConnectionNavigation
  private let onOpen: () -> Void
  private let onManage: () -> Void
  private var handoffCompletion: (() -> Void)?
  private var suppressRefocusAfterClose = false

  init(content: CompanionView, floatingKeyboard: FloatingKeyboardController, onOpen: @escaping () -> Void,
    onManage: @escaping () -> Void) {
    self.playback = content.playback
    self.clipboard = content.clipboard
    self.navigation = content.navigation
    self.floatingKeyboard = floatingKeyboard
    self.onOpen = onOpen
    self.onManage = onManage
    super.init()
    Self.currentHost = self
    let controller = CompanionHostingController(rootView: content)
    controller.onCancel = { [weak self] in self?.close() }
    controller.sizingOptions = [.preferredContentSize]
    popover.contentViewController = controller
    popover.behavior = .transient
    popover.animates = false
    popover.delegate = self
    item.autosaveName = MacAppStorage.isPreview ? "aniCe.preview.companion" : "aniCe.companion"
    item.isVisible = true
    if let button = item.button {
      let image = NSImage(named: "StatusBarMark")
        ?? NSImage(systemSymbolName: "laptopcomputer.and.iphone", accessibilityDescription: MacAppStorage.applicationName)
      image?.size = NSSize(width: 21.5, height: 21.5)
      image?.isTemplate = true
      button.image = image
      button.toolTip = MacAppStorage.applicationName
      button.setAccessibilityLabel(MacAppStorage.applicationName)
      button.target = self
      button.action = #selector(clicked(_:))
      button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }
    Logger(subsystem: Bundle.main.bundleIdentifier ?? "aniCe", category: "Startup")
      .info("event=companion_installed visible=\(self.item.isVisible)")
  }

  @objc private func clicked(_ sender: NSStatusBarButton) {
    let event = NSApp.currentEvent
    if Self.showsContextMenu(eventType: event?.type,
      modifiers: event?.modifierFlags ?? []) {
      popover.performClose(nil)
      let menu = Self.makeMenu(target: self, floatingKeyboardVisible: floatingKeyboard.isVisible)
      let history = NSMenuItem(title: "Clipboard history", action: nil, keyEquivalent: "")
      let submenu = NSMenu()
      if clipboard.history.collectionPaused {
        let resume = NSMenuItem(title: "Resume history", action: #selector(resumeHistory), keyEquivalent: "")
        resume.target = self; submenu.addItem(resume)
      }
      for (index, duration) in ClipboardPauseDuration.allCases.enumerated() {
        let entry = NSMenuItem(title: duration.rawValue, action: #selector(pauseHistory(_:)), keyEquivalent: "")
        entry.tag = index; entry.target = self; submenu.addItem(entry)
      }
      let custom = NSMenuItem(title: "Custom…", action: #selector(openHistorySettings), keyEquivalent: "")
      custom.target = self; submenu.addItem(custom)
      history.submenu = submenu
      menu.insertItem(history, at: max(0, menu.items.count - 2))
      item.popUpMenu(menu)
    } else if popover.isShown {
      popover.performClose(nil)
    } else {
      popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
      popover.contentViewController?.view.window?.makeKey()
    }
  }

  static func showsContextMenu(eventType: NSEvent.EventType?, modifiers: NSEvent.ModifierFlags) -> Bool {
    eventType == .rightMouseUp || eventType == .rightMouseDown || modifiers.contains(.control)
  }

  /// Constructs the status bar menu for window routes, Floating Key and Quit.
  static func makeMenu(target: AnyObject, floatingKeyboardVisible: Bool = false) -> NSMenu {
    let menu = NSMenu()
    for (title, action) in [("Open aniCe", #selector(openMain)),
                             ("Manage devices", #selector(manageDevices))] {
      let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
      entry.target = target
      menu.addItem(entry)
    }

    let keyboard = NSMenuItem(title: (floatingKeyboardVisible ? "Hide Floating Key" : "Show Floating Key") + "  " + GlobalShortcutPreferences.shared.binding(.floatingKey).label,
      action: #selector(toggleFloatingKeyboard), keyEquivalent: "")
    keyboard.target = target
    menu.addItem(keyboard)

    let commandBar = NSMenuItem(title: "Command bar  " + GlobalShortcutPreferences.shared.binding(.commandBar).label,
      action: #selector(toggleCommandBar), keyEquivalent: "")
    commandBar.target = target
    menu.addItem(commandBar)

    menu.addItem(.separator())
    let quit = NSMenuItem(title: "Quit aniCe", action: #selector(quitApp), keyEquivalent: "")
    quit.target = target
    menu.addItem(quit)
    return menu
  }

  @objc private func openMain() {
    popover.performClose(nil)
    NSApp.activate(ignoringOtherApps: true)
    onOpen()
  }

  @objc private func manageDevices() {
    popover.performClose(nil)
    NSApp.activate(ignoringOtherApps: true)
    onManage()
  }
  @objc private func toggleFloatingKeyboard() { floatingKeyboard.toggleVisibility() }
  @objc private func toggleCommandBar() {
    popover.performClose(nil)
    CommandBarController.shared.toggle()
  }
  @objc private func resumeHistory() { clipboard.history.resumeCollection() }
  @objc private func pauseHistory(_ sender: NSMenuItem) {
    let choices = ClipboardPauseDuration.allCases
    guard choices.indices.contains(sender.tag) else { return }
    clipboard.history.pauseCollection(seconds: choices[sender.tag].seconds)
  }
  @objc private func openHistorySettings() {
    popover.performClose(nil)
    navigationToHistory()
  }
  private func navigationToHistory() {
    navigation.openSettings(section: "clipboard")
    onOpen()
    NSApp.activate(ignoringOtherApps: true)
  }
  @objc private func quitApp() { NSApp.terminate(nil) }
  func close() { popover.performClose(nil) }

  var isShown: Bool { popover.isShown }

  @discardableResult
  func closeForInputHandoff(completion: @escaping () -> Void) -> Bool {
    guard !isPickingFile else { return false }
    guard popover.isShown else { completion(); return true }
    handoffCompletion = completion
    suppressRefocusAfterClose = true
    popover.performClose(nil)
    guard !popover.isShown else {
      handoffCompletion = nil
      suppressRefocusAfterClose = false
      return false
    }
    return true
  }

  func popoverDidShow(_ notification: Notification) { playback.presented("companion",true) }

  func popoverDidClose(_ notification: Notification) {
    playback.presented("companion",false)
    if suppressRefocusAfterClose {
      suppressRefocusAfterClose = false
      let completion = handoffCompletion
      handoffCompletion = nil
      completion?()
      return
    }
    if let button = item.button { button.window?.makeFirstResponder(button) }
  }

  func popoverShouldClose(_ popover: NSPopover) -> Bool {
    return !isPickingFile
  }

  func refocus() {
    if popover.isShown {
      popover.contentViewController?.view.window?.makeKey()
    }
  }
}

@MainActor private final class CompanionHostingController: NSHostingController<CompanionView> {
  var onCancel: () -> Void = {}
  override func cancelOperation(_ sender: Any?) { onCancel() }
}
