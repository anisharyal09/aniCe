// SPDX-License-Identifier: GPL-3.0-or-later
// Assembles shared trust, peer reservations and native Bluetooth/LAN owners for both scenes.
import SwiftUI
import UserNotifications
import os

@main
struct AniCeApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
  // Both scenes use this instance so details and companion actions share identity state.
  @State private var identity: IdentityViewModel
  @State private var discovery: MacDiscoveryModel
  @State private var session: MacSessionModel
  @State private var pairing: MacPairingModel
  @State private var lan: MacLanSessionModel
  @State private var audioSharing: MacAudioSharingModel
  @State private var phoneAudio: MacPhoneAudioModel
  @State private var screenMirroring: MacScreenMirroringModel
  @State private var advanced: MacAdvancedModel
  @State private var connectionPause: MacConnectionPauseModel
  @State private var playback: MacPlaybackModel
  @State private var clipboard: MacClipboardModel
  @State private var findDevice: MacFindDeviceModel
  private let findNotifier: MacFindDeviceNotifier
  @State private var sms: MacSmsModel
  @State private var notificationMirror: MacNotificationMirrorModel
  @State private var keyboardTrackpad: MacKeyboardTrackpadModel
  @State private var phoneInput: MacPhoneInputModel
  @State private var floatingKeyboard: FloatingKeyboardController
  @State private var smsPreferences: SmsPreferences
  private let smsNotifier: MacSmsNotifier
  private let notificationMirrorNotifier: MacNotificationMirrorNotifier
  private let mirroringNotifier: MacScreenMirroringNotifier
  @State private var transfer: MacTransferModel
  @State private var edgeDrop: MacEdgeDropController
  @State private var guestLan: GuestLanModel
  @State private var guestTransfer: MacTransferModel
  @State private var guestClipboard: MacClipboardModel
  @State private var dndSync: MacDndSyncModel
  @State private var deskDeck: MacDeskDeckModel
  @State private var phonePower: MacPhonePowerModel
  @State private var transferNotifier: MacTransferNotifier?
  @State private var navigation: ConnectionNavigation
  @State private var commandRouter: CommandRouter?
  @State private var hotkeyManager: GlobalHotkeyManager?
  @State private var servicesStarted = false
  #if DEBUG && ANICE_PREVIEW
  @State private var physicalListening: AudioSharingPhysicalRunner?
  #endif
  @State private var comparisonPresenter: MacComparisonPresenter?

  init() {
    precondition(MacAppStorage.isPreview == (Bundle.main.bundleIdentifier == MacAppStorage.previewBundleIdentifier),
      "The preview compilation flag and isolated bundle identifier must agree.")
    UserDefaults.standard.register(defaults: [
      "ui.favouriteFeatures": AppFeature.defaultFavourites,
      "ui.companionPinnedFeatures": AppFeature.defaultPinnedToCompanion,
      "ui.sidebarPinnedFeatures": AppFeature.defaultPinnedToSidebar
    ])
    let assemblyStarted = ProcessInfo.processInfo.systemUptime
    let clipboard = MacClipboardModel(native: MacClipboard(), history: ClipboardHistory(storage: ClipboardHistoryFile(url: MacAppStorage.applicationSupport.appendingPathComponent("Clipboard/history.json")), preferences: .standard), preferences: ClipboardPreferences(storage: .standard))
    _clipboard = State(initialValue: clipboard)
    let notifier = MacFindDeviceNotifier()
    findNotifier = notifier
    let findDevice = MacFindDeviceModel(notifier: notifier)
    notifier.dismissed = { [weak findDevice] id in findDevice?.dismiss(identifier: id) }
    _findDevice = State(initialValue: findDevice)
    let playback = MacPlaybackModel()
    _playback = State(initialValue: playback)
    let identity = IdentityAssembly.makeModel()
    let transfer = MacTransferModel(recoveryURL: IdentityView.isTesting ? nil : MacAppStorage.applicationSupport
      .appendingPathComponent("Transfers/checkpoint.json"), identity: identity.service,
      notificationPreferences: TransferNotificationPreferences(storage: .standard),
      autoReceivePreferences: TransferAutoReceivePreferences(storage: .standard),
      receiveDestinationPreferences: TransferReceiveDestinationPreferences(storage: .standard))
    _transfer = State(initialValue: transfer)
    let edgeDrop = MacEdgeDropController(model: transfer, preferences: EdgeDropPreferences(storage: .standard))
    _edgeDrop = State(initialValue: edgeDrop)
    let guestStore = EphemeralPeerStore()
    var guestLanBox: GuestLanModel?
    let guestTransfer = MacTransferModel(
      recoveryURL: nil,
      notificationPreferences: TransferNotificationPreferences(storage: nil),
      autoReceivePreferences: TransferAutoReceivePreferences(storage: nil),
      receiveDestinationPreferences: TransferReceiveDestinationPreferences(storage: nil),
      allowAutoReceive: false,
      acceptingNewOffers: { guestLanBox?.draining != true },
      onAuthenticatedProgress: { guestLanBox?.noteTransferProgress() })
    let guestClipboard = MacClipboardModel(
      native: MacClipboard(),
      history: ClipboardHistory(storage: nil, preferences: nil),
      preferences: ClipboardPreferences(storage: nil),
      allowAutomatic: false,
      allowOpenLink: false,
      acceptingNewSends: { guestLanBox?.draining != true })
    let navigation = ConnectionNavigation()
    _navigation = State(initialValue: navigation)
    let radio = CoreBluetoothPeripheralAdapter()
    let discovery = MacDiscoveryModel(adapter: radio)
    _identity = State(initialValue: identity)
    _discovery = State(initialValue: discovery)
    let pairing = MacPairingModel(identity: identity.service, discovery: discovery)
    let peers = SessionPeerReservation()
    let lan = MacLanSessionModel(identity: identity.service, peers: peers, preferences: .standard, store: { try await pairing.sessionStore() })
    _lan = State(initialValue: lan)
    _guestTransfer = State(initialValue: guestTransfer)
    _guestClipboard = State(initialValue: guestClipboard)
    edgeDrop.guestTransfer = guestTransfer
    let audioSharing = MacAudioSharingModel(preferences: IdentityView.isTesting ? nil : .standard)
    _audioSharing = State(initialValue: audioSharing)
    let phoneAudioDiagnostics = !IdentityView.isTesting && MacPhoneAudioDiagnostics.runtimeEnabled
    let phoneAudio = MacPhoneAudioModel(
      receiver: PhoneAudioReceiver(output: MacPhoneAudioOutput(diagnosticsEnabled: phoneAudioDiagnostics)),
      preferences: IdentityView.isTesting ? nil : .standard,
      localFingerprint: { try identity.service.publicIdentity().fingerprint })
    phoneAudio.diagnosticsEnabled = phoneAudioDiagnostics
    phoneAudio.diagnosticSink = { report in
      guard let data = try? JSONSerialization.data(withJSONObject: report.fields, options: [.sortedKeys]),
        let value = String(data: data, encoding: .utf8) else { return }
      NSLog("%@", MacPhoneAudioDiagnostics.prefix + value)
    }
    _phoneAudio = State(initialValue: phoneAudio)
    phoneAudio.onActiveChanged = { [weak audioSharing] active in
      audioSharing?.setReverseActive(active)
    }
    let keyboardTrackpad = MacKeyboardTrackpadModel(preferences: .standard)
    _keyboardTrackpad = State(initialValue: keyboardTrackpad)
    let screenMirroring = MacScreenMirroringModel(windowFactory: {
      ScreenMirroringWindowController(keyboardTrackpad: keyboardTrackpad)
    })
    _screenMirroring = State(initialValue: screenMirroring)
    let advanced = MacAdvancedModel()
    _advanced = State(initialValue: advanced)
    let mirroringNotifier = MacScreenMirroringNotifier(preferences: ScreenMirroringNotificationPreferences())
    self.mirroringNotifier = mirroringNotifier
    screenMirroring.audioConflict = { [weak audioSharing, weak phoneAudio] in
      audioSharing?.busy == true || phoneAudio?.busy == true
    }
    screenMirroring.onAudioEnabledChanged = { [weak audioSharing] in audioSharing?.mirroringAudioActive = $0 }
    phoneAudio.forwardActive = { [weak audioSharing, weak screenMirroring] in
      audioSharing?.busy == true || screenMirroring?.audioEnabled == true
    }
    screenMirroring.onActiveChanged = { [weak transfer] active in
      transfer?.setLowLatencyMediaActive(active, for: .screenMirroring)
    }
    #if DEBUG && ANICE_PREVIEW
    _physicalListening = State(initialValue: AudioSharingPhysicalRunner(
      listening: audioSharing, transfer: transfer,
      connectionState: { [weak lan] in lan?.state ?? "Unavailable" },
      connect: { [weak pairing, weak lan] in
        guard let lan, let phones = pairing?.peers.filter({ $0.active && $0.peer.platform == "android" }),
          phones.count == 1 else { return false }
        lan.connectAlongside(phones[0].peer)
        return true
      }))
    #endif
    audioSharing.pacingChanged = { [weak transfer] active in
      transfer?.setLowLatencyMediaActive(active, for: .audioSharing)
    }
    audioSharing.transferReady = { [weak transfer] in transfer?.lowLatencyBacklogReady ?? true }
    audioSharing.transferHealth = { [weak transfer] healthy, sequence, underruns in
      transfer?.reportListeningHealth(healthy, sequence: sequence, underruns: underruns)
    }
    audioSharing.onLanRequired = { [weak lan] in lan?.requestAutomaticConnection() ?? false }
    phoneAudio.onLanRequired = { [weak lan] in lan?.requestAutomaticConnection() ?? false }
    screenMirroring.onLanRequired = { [weak lan] in lan?.requestAutomaticConnection() ?? false }
    clipboard.onLanRequired = { [weak lan] in _ = lan?.requestAutomaticConnection() }
    transfer.onLanRequired = { [weak lan] in lan?.requestAutomaticConnection() ?? false }
    transfer.onDemandLanConnection = { [weak lan] in lan?.requestTransferConnection() ?? false }
    let smsPreferences = SmsPreferences(storage: .standard)
    _smsPreferences = State(initialValue: smsPreferences)
    let smsNotifier = MacSmsNotifier(preferences: smsPreferences)
    self.smsNotifier = smsNotifier
    let sms = MacSmsModel(notifier: smsNotifier)
    _sms = State(initialValue: sms)
    let notificationMirrorNotifier = MacNotificationMirrorNotifier()
    self.notificationMirrorNotifier = notificationMirrorNotifier
    let notificationMirror = MacNotificationMirrorModel(notifier: notificationMirrorNotifier)
    _notificationMirror = State(initialValue: notificationMirror)
    let phoneInput = MacPhoneInputModel()
    _phoneInput = State(initialValue: phoneInput)
    let dndSync = MacDndSyncModel()
    _dndSync = State(initialValue: dndSync)
    let deskDeck = MacDeskDeckModel()
    _deskDeck = State(initialValue: deskDeck)
    let phonePower = MacPhonePowerModel()
    _phonePower = State(initialValue: phonePower)
    let connectionPause = MacConnectionPauseModel()
    _connectionPause = State(initialValue: connectionPause)
    let floatingKeyboard = FloatingKeyboardController(model: keyboardTrackpad, preferences: .standard)
    _floatingKeyboard = State(initialValue: floatingKeyboard)
    sms.onLanRequired = { [weak lan] in _ = lan?.requestAutomaticConnection() }
    smsNotifier.onReply = { [weak sms] request in Task { @MainActor in await sms?.reply(request) } }
    let session = MacSessionModel(
      identity: identity.service, adapter: radio, store: { try await pairing.sessionStore() },
      preferences: .standard, peers: peers)
    session.automaticPauseEnded = { [weak lan] in lan?.resumeAfterTimedPause() }
    lan.isConnectionPaused = { [weak session] in session?.connectionPauseStatus != nil }
    session.prepareLinkedPause = { [weak lan] in lan?.preparePause() ?? {} }
    session.pauseNotice = { [weak connectionPause] until in await connectionPause?.announcePause(until: until) }
    session.pauseResumed = { [weak connectionPause] in
      connectionPause?.clear()
      Task { await connectionPause?.announceResume() }
    }
    session.connectionClockChanged = { [weak connectionPause] in connectionPause?.reconcileTime() }
    lan.onNetworkReturn = { [weak session] in session?.reconcileConnectionPause() }
    let features = FeatureDispatch()
    if !IdentityView.isTesting {
      PeerNames.shared.configure(identity: identity.service, trust: { try await pairing.sessionStore() })
    }
    identity.onRename = { PeerNames.shared.refresh() }
    features.register(screenMirroring)
    features.register(advanced)
    features.register(PeerNames.shared)
    features.applicationActivity = { [weak lan] descriptor, bytes in
      if descriptor.transport == "ble", (try? MacConnectionPauseMessage.decode(bytes)) == nil {
        lan?.onApplicationActivity(descriptor, bytes)
      }
    }
    features.register(lan.rendezvous)
    features.register(MacCompanionSetup(
      advertising: { await radio.setCompanionSetupAdvertising($0) },
      stopAdvertising: { radio.stopCompanionSetupAdvertising() }))
    features.register(playback)
    features.register(phoneAudio)
    features.register(audioSharing)
    features.register(transfer)
    features.register(findDevice)
    features.register(clipboard)
    features.register(sms)
    features.register(notificationMirror)
    features.register(phoneInput)
    features.register(dndSync)
    features.register(connectionPause)
    features.register(deskDeck)
    features.register(phonePower)
    session.channelStateChanged = { [weak session] in
      if let session, let token = session.channelToken, let peer = session.authenticatedPeer {
        features.available(ChannelDescriptor(instance: token, transport: "ble", peer: peer)) { [weak session] bytes in
          guard let session else { throw SessionFailure.cancelled }; try await session.sendData(bytes)
        }
      } else { features.retired("ble") }
    }
    lan.channelStateChanged = { [weak lan] in
      if let lan, let token = lan.channelToken, let peer = lan.authenticatedPeer {
        features.available(ChannelDescriptor(instance: token, transport: "lan", peer: peer, maximumDataBytes: SessionProfile.lanTransfer512.maximumPlaintext)) { [weak lan] bytes in
          guard let lan else { throw SessionFailure.cancelled }; try await lan.sendData(bytes)
        }
      } else { features.retired("lan") }
    }
    session.channelCapacityChanged = { features.capacityAvailable("ble") }
    lan.channelCapacityChanged = { features.capacityAvailable("lan") }
    lan.channelMaintenanceChanged = { [weak lan] snapshot in
      features.maintenance("lan", instance: lan?.channelToken, snapshot: snapshot)
    }
    session.applicationDataDrained = { [weak session] in await features.drain("ble", instance: session?.channelToken) }
    lan.applicationDataDrained = { [weak lan] in await features.drain("lan", instance: lan?.channelToken) }
    session.applicationDataReceived = { [weak session] bytes in await features.handle(bytes, transport: "ble", instance: session?.channelToken) != .unrecognized }
    lan.applicationDataReceived = { [weak lan] bytes in await features.handle(bytes, transport: "lan", instance: lan?.channelToken) != .unrecognized }
    let guestLan = GuestLanModel(
      identity: identity.service,
      ephemeralStore: guestStore,
      isConflictingPeer: { [weak pairing, weak session, weak lan] peer in
        await MainActor.run {
          let trusted = pairing?.peers.filter(\.active).map(\.peer) ?? []
          let primary = session?.authenticatedPeer ?? lan?.authenticatedPeer
          return EphemeralPeerStore.isConflictingPeer(peer, trustedPeers: trusted, primaryPeer: primary)
        }
      },
      isTransferBusy: { [weak guestTransfer] in guestTransfer?.isBusy == true })
    guestLanBox = guestLan
    _guestLan = State(initialValue: guestLan)
    let guestDispatch = FeatureDispatch()
    guestDispatch.register(guestTransfer)
    guestDispatch.register(guestClipboard)
    guestLan.channelStateChanged = { [weak guestLan, weak guestTransfer, weak guestClipboard] in
      if let guestLan, let token = guestLan.channelToken, let peer = guestLan.authenticatedPeer {
        guestDispatch.available(ChannelDescriptor(instance: token, transport: "lan", peer: peer, maximumDataBytes: SessionProfile.lanTransfer512.maximumPlaintext)) { [weak guestLan] bytes in
          guard let guestLan else { throw SessionFailure.cancelled }; try await guestLan.sendData(bytes)
        }
      } else {
        guestDispatch.retired("lan")
        if guestLan?.phase == .idle {
          guestTransfer?.invalidate()
          guestClipboard?.invalidate()
          guestClipboard?.select(nil)
        }
      }
    }
    guestLan.channelCapacityChanged = { guestDispatch.capacityAvailable("lan") }
    guestLan.channelMaintenanceChanged = { [weak guestLan] snapshot in
      guestDispatch.maintenance("lan", instance: guestLan?.channelToken, snapshot: snapshot)
    }
    guestLan.applicationDataDrained = { [weak guestLan] in await guestDispatch.drain("lan", instance: guestLan?.channelToken) }
    guestLan.applicationDataReceived = { [weak guestLan] bytes in await guestDispatch.handle(bytes, transport: "lan", instance: guestLan?.channelToken) != .unrecognized }
    Self.configureSessionLifecycle(session: session, pairing: pairing, discovery: discovery)
    pairing.nearbyAvailabilityChanged = { [weak pairing, weak session] in
      guard session?.allowing == false else { return }
      pairing?.ensureNearbyAvailable()
    }
    pairing.onNewPeerPaired = { peer in
      transfer.autoReceivePreferences.enableForNewPeer(peer)
    }
    pairing.onPaired = { [weak session, weak navigation, weak lan] peer in
      guard let session, let navigation else { return }
      lan?.setAutomatic(navigation.automaticLanAfterPairing)
      navigation.show(.home)
      navigation.details = false
      session.selectedPeer = peer
      session.setAutomatic(navigation.automaticAfterPairing)
      if !navigation.automaticAfterPairing { session.allow() }
    }
    pairing.trustRemoved = {
      audioSharing.stop(reason: 7, message: "Trust changed.", notify: false)
      phoneAudio.invalidate()
      screenMirroring.invalidate()
      advanced.invalidate()
      PeerNames.shared.invalidate()
      connectionPause.clear()
      transfer.invalidate()
      session.retireTrust(); lan.cancel(); clipboard.invalidate(); sms.invalidate()
      Task { @MainActor in
        await pairing.refresh()
        deskDeck.pruneApprovals(keeping: pairing.peers.map(\.peer))
        clipboard.prune(pairing.peers.map(\.peer), confirmedTrust: true)
        smsPreferences.prune(pairing.peers.map(\.peer))
        transfer.autoReceivePreferences.prune(pairing.peers.map(\.peer))
        keyboardTrackpad.trustWasRemoved(retaining: pairing.peers.map(\.peer))
      }
    }
    identity.onIdentityReset = {
      audioSharing.stop(reason: 7, message: "Local identity changed.", notify: false)
      phoneAudio.invalidate()
      screenMirroring.invalidate()
      advanced.invalidate()
      PeerNames.shared.invalidate()
      connectionPause.clear()
      dndSync.removeSelections()
      transfer.invalidate()
      clipboard.invalidate(); clipboard.preferences.clear()
      sms.invalidate(); smsPreferences.clear()
      transfer.autoReceivePreferences.clear()
      lan.cancel()
      session.retireTrust()
      deskDeck.clearApprovals()
      pairing.cancel()
      keyboardTrackpad.identityWasReset()
      guestLan.handleIdentityInvalidated()
      guestTransfer.invalidate()
      guestClipboard.invalidate()
    }
    _pairing = State(initialValue: pairing)
    _session = State(initialValue: session)
    let appDelegate = delegate
    screenMirroring.onOpenControlSetup = { [weak keyboardTrackpad, weak navigation, weak appDelegate] peer in
      keyboardTrackpad?.selectMirroredPeer(peer)
      navigation?.openFeature(.keyboardTrackpad)
      appDelegate?.openMainFromCompanion()
    }
    screenMirroring.onMirroringStarted = { [weak mirroringNotifier] peerName, streamID in
      mirroringNotifier?.notifyBuiltInStarted(peerName: peerName, streamID: streamID)
    }
    screenMirroring.onMirroringEnded = { [weak mirroringNotifier] in
      mirroringNotifier?.clearBuiltIn()
    }
    advanced.onScrcpyStarted = { [weak mirroringNotifier] deviceName, serial, triggeredRemotely in
      mirroringNotifier?.notifyScrcpyStarted(deviceName: deviceName, serial: serial, triggeredRemotely: triggeredRemotely)
    }
    advanced.onScrcpyEnded = { [weak mirroringNotifier] serial in
      mirroringNotifier?.clearScrcpy(serial: serial)
    }
    mirroringNotifier.onStopBuiltIn = { [weak screenMirroring] in
      screenMirroring?.stop()
    }
    mirroringNotifier.onStopScrcpy = { [weak advanced] serial in
      guard let advanced else { return }
      if let serial {
        advanced.stopMirroring(serial: serial)
      } else {
        for running in advanced.runningSerials {
          advanced.stopMirroring(serial: running)
        }
      }
    }
    mirroringNotifier.onOpenBuiltIn = { [weak navigation, weak appDelegate] in
      navigation?.openFeature(.screenMirroring)
      appDelegate?.openMainFromCompanion()
    }
    mirroringNotifier.onOpenScrcpy = { [weak navigation, weak appDelegate] in
      navigation?.openAdvancedTool(.scrcpy)
      appDelegate?.openMainFromCompanion()
    }
    let transferNotifier = MacTransferNotifier(model: transfer, openMainWindow: { [weak navigation, weak appDelegate] in
      navigation?.openFeature(.files)
      appDelegate?.openMainFromCompanion()
    })
    _transferNotifier = State(initialValue: transferNotifier)
    transfer.onEvent = { [weak transferNotifier, weak edgeDrop, weak transfer] event in
      transferNotifier?.handle(event)
      edgeDrop?.handle(event, from: transfer)
    }
    guestTransfer.onEvent = { [weak edgeDrop, weak guestTransfer] event in
      edgeDrop?.handle(event, from: guestTransfer)
    }
    smsNotifier.onOpenConversation = { [weak navigation, weak sms, weak pairing, weak appDelegate] target in
      guard let sms, let pairing,
        sms.openNotificationConversation(target, trustedPeers: pairing.peers.map(\.peer)) else { return }
      navigation?.openFeature(.messages)
      appDelegate?.openMainFromCompanion()
    }
    appDelegate.configureNotifications(findDevice: notifier, transfer: transferNotifier, sms: smsNotifier,
      notificationMirror: notificationMirrorNotifier, mirroring: mirroringNotifier)
    appDelegate.onDidFinishLaunching = { [self] in
      guard !IdentityView.isTesting else { return }
      MacUpdateModel.shared.confirmStartup()
      startDeferredServices()
      Task { @MainActor in
        await identity.load()
        if identity.local != nil { await pairing.refresh() }
      }
    }
    Logger(subsystem: Bundle.main.bundleIdentifier ?? "aniCe", category: "Startup")
      .info("event=app_assembly_complete duration_ms=\(Int((ProcessInfo.processInfo.systemUptime - assemblyStarted) * 1000))")
  }

  @MainActor private func startDeferredServices() {
    guard !servicesStarted else { return }
    servicesStarted = true
    // Hosted tests must not restore the user's saved radio or clipboard owners.
    guard !IdentityView.isTesting else { return }
    clipboard.installLifecycle()
    audioSharing.installLifecycle()
    phoneAudio.installLifecycle()
    screenMirroring.installLifecycle()
    advanced.installLifecycle()
    session.restoreAutomatic()
    comparisonPresenter = MacComparisonPresenter(model: pairing) {
      // Keep comparison in the normal window rather than introducing a second cancellable sheet.
      navigation.show(.devices)
      delegate.openMainFromCompanion()
    }
    MacUpdateModel.shared.startAutomaticChecks()
    PasteTrayController.shared.setup(model: clipboard)
    let router = CommandRouter(
      discovery: discovery,
      pairing: pairing,
      session: session,
      lan: lan,
      connectionPause: connectionPause,
      phonePower: phonePower,
      findDevice: findDevice,
      clipboard: clipboard,
      transfer: transfer,
      playback: playback,
      keyboardTrackpad: keyboardTrackpad,
      floatingKeyboard: floatingKeyboard,
      navigation: navigation,
      screenMirroring: screenMirroring,
      advanced: advanced,
      audioSharing: audioSharing,
      phoneAudio: phoneAudio,
      sms: sms,
      guestLan: guestLan,
      guestTransfer: guestTransfer,
      guestClipboard: guestClipboard,
      openMainWindow: { [weak delegate] in delegate?.openMainFromCompanion() },
      togglePasteTray: { PasteTrayController.shared.toggle() }
    )
    commandRouter = router
    CommandBarController.shared.setup(router: router) {
      GlobalShortcutPreferences.shared.binding(.commandBar).label
    }
    edgeDrop.start()
    let hotkey = GlobalHotkeyManager()
    hotkey.onPasteTray = { PasteTrayController.shared.toggle() }
    hotkey.onToggleKeyboard = { [weak floatingKeyboard] in floatingKeyboard?.toggleVisibility() }
    hotkey.onToggleKeyboardInput = { [weak floatingKeyboard] in floatingKeyboard?.toggleCaptureFromShortcut() }
    hotkey.onCommandBar = { CommandBarController.shared.toggle() }
    hotkeyManager = hotkey
    delegate.onPrepareTerminate = {
      MacUpdateModel.shared.prepareForTermination()
    }
    delegate.onTerminate = {
      guestLan.handleTermination()
      guestTransfer.invalidate()
      guestClipboard.invalidate()
      audioSharing.shutdown()
      phoneAudio.shutdown()
      screenMirroring.shutdown()
      advanced.shutdown()
      pairing.cancel()
      comparisonPresenter?.hide()
      MacUpdateModel.shared.prepareForTermination()
      findNotifier.clearAll(); clipboard.invalidate(); smsNotifier.clearAll(); notificationMirrorNotifier.clearAll(); mirroringNotifier.clearAll()
      transferNotifier?.clearAll()
      floatingKeyboard.shutdown(); keyboardTrackpad.shutdown(); phoneInput.shutdown(); phonePower.shutdown(); edgeDrop.shutdown(); deskDeck.shutdown(); dndSync.shutdown()
      PasteTrayController.shared.hide()
      CommandBarController.shared.hide()
    }
    NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak guestLan] _ in
      Task { @MainActor in guestLan?.handleSleep() }
    }
    delegate.installCompanion(
      CompanionView(identity: identity, discovery: discovery, pairing: pairing,
        session: session, lan: lan, audioSharing: audioSharing, phoneAudio: phoneAudio,
        screenMirroring: screenMirroring, advanced: advanced,
        connectionPause: connectionPause, playback: playback, transfer: transfer, clipboard: clipboard,
        guestLan: guestLan, guestTransfer: guestTransfer, guestClipboard: guestClipboard,
        keyboardTrackpad: keyboardTrackpad, floatingKeyboard: floatingKeyboard, phonePower: phonePower, navigation: navigation,
        openMainWindow: { delegate.openMainFromCompanion() }),
      navigation: navigation, floatingKeyboard: floatingKeyboard)
    floatingKeyboard.restoreIfNeeded()
  }

  /// One shared radio owner; completed cleanup must not take the radio from a newer exclusive mode.
  @MainActor static func configureSessionLifecycle(
    session: MacSessionModel, pairing: MacPairingModel, discovery: MacDiscoveryModel
  ) {
    session.beforeAllow = {
      pairing.cancel()
      discovery.stop()
    }
    pairing.beforePairing = { session.suspendAutomatic() }
    pairing.afterPairing = { [weak session, weak pairing, weak discovery] in
      guard pairing?.active == false, discovery?.session.active == false else { return }
      session?.resumeAutomatic()
    }
    pairing.trustRemoved = { session.retireTrust() }
    discovery.beforeStart = { session.suspendAutomatic() }
    discovery.afterStop = { [weak session, weak pairing, weak discovery] in
      // Defer until a shared-radio mode change finishes installing its new owner.
      Task { @MainActor in
        guard pairing?.active == false, discovery?.session.active == false else { return }
        session?.resumeAutomatic()
      }
    }
  }

  var body: some Scene {
    let guideNavigation = navigation
    let appDelegate = delegate
    Window(MacAppStorage.applicationName, id: "main") {
      MainWindowView(
        delegate: delegate, identity: identity, discovery: discovery, pairing: pairing,
        session: session, lan: lan, audioSharing: audioSharing, phoneAudio: phoneAudio, screenMirroring: screenMirroring, advanced: advanced, connectionPause: connectionPause, playback: playback, transfer: transfer, edgeDrop: edgeDrop,
        clipboard: clipboard, guestLan: guestLan, guestTransfer: guestTransfer, guestClipboard: guestClipboard, findDevice: findDevice, findNotifier: findNotifier, sms: sms,
        keyboardTrackpad: keyboardTrackpad, phoneInput: phoneInput, smsPreferences: smsPreferences,
        onInitialRender: {
          startDeferredServices()
          #if DEBUG && ANICE_PREVIEW
          physicalListening?.start()
          #endif
        }, dndSync: dndSync, deskDeck: deskDeck, phonePower: phonePower, navigation: navigation)
    }
    .defaultSize(width: MainWindowSizing.defaultSize.width, height: MainWindowSizing.defaultSize.height)
    .windowResizability(.contentMinSize)
    .commands {
      AniCeNavigationCommands(navigation: guideNavigation, delegate: appDelegate)
      AniCeHelpCommands(navigation: guideNavigation, delegate: appDelegate)
    }
  }
}

private struct AniCeNavigationCommands: Commands {
  let navigation: ConnectionNavigation
  let delegate: AppDelegate

  nonisolated init(navigation: ConnectionNavigation, delegate: AppDelegate) {
    self.navigation = navigation
    self.delegate = delegate
  }

  var body: some Commands {
    let nav = navigation
    let updates = MacUpdateModel.shared
    CommandGroup(after: .appInfo) {
      Button("Check for Updates…") {
        nav.openSettings(section: "updates")
        delegate.openMainFromCompanion()
        Task { await updates.check(force: true) }
      }
      .disabled(updates.checking || updates.installing)
    }
    CommandMenu("Navigate") {
      Button("Back") {
        nav.goBack()
        delegate.openMainFromCompanion()
      }
      .keyboardShortcut("[", modifiers: .command)
      .disabled(!nav.canGoBack)
      Button("Forward") {
        nav.goForward()
        delegate.openMainFromCompanion()
      }
      .keyboardShortcut("]", modifiers: .command)
      .disabled(!nav.canGoForward)
      Divider()
      Button("Command Bar…") {
        Task { @MainActor in CommandBarController.shared.toggle() }
      }
      .keyboardShortcut("k", modifiers: .command)
      Divider()
      Button("Overview") { Task { @MainActor in nav.select(.home) } }
        .keyboardShortcut("1", modifiers: .command)
      Button("Devices") { Task { @MainActor in nav.select(.devices) } }
        .keyboardShortcut("2", modifiers: .command)
      Button("Features") { Task { @MainActor in nav.select(.features) } }
        .keyboardShortcut("3", modifiers: .command)
      Button("Settings") { Task { @MainActor in nav.select(.settings) } }
        .keyboardShortcut("4", modifiers: .command)
      Button("About") { Task { @MainActor in nav.select(.about) } }
        .keyboardShortcut("5", modifiers: .command)
      Divider()
      Button("Next Section") { Task { @MainActor in nav.selectAdjacent(offset: 1) } }
        .keyboardShortcut(.tab, modifiers: .control)
      Button("Previous Section") { Task { @MainActor in nav.selectAdjacent(offset: -1) } }
        .keyboardShortcut(.tab, modifiers: [.control, .shift])
    }
  }
}

private struct AniCeHelpCommands: Commands {
  let navigation: ConnectionNavigation
  let delegate: AppDelegate

  nonisolated init(navigation: ConnectionNavigation, delegate: AppDelegate) {
    self.navigation = navigation
    self.delegate = delegate
  }

  var body: some Commands {
    let nav = navigation
    let appDelegate = delegate
    CommandGroup(replacing: .help) {
      Button("aniCe Guide") {
        Task { @MainActor in
          nav.openGuide(nil)
          appDelegate.openMainFromCompanion()
        }
      }
      .keyboardShortcut("?", modifiers: .command)
      Divider()
      Button("Support aniCe") {
        NSWorkspace.shared.open(AniCeSupport.url)
      }
    }
  }
}
