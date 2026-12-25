// SPDX-License-Identifier: GPL-3.0-or-later
// Exercises CommandParser, CommandRouter safety gates, status truth, panel invariants, and shortcuts.
import AppKit
import CryptoKit
import XCTest
@testable import aniCe

@MainActor private final class CommandBarRadioFake: SessionPeripheralAdapter {
  var pairingWrite: ((Data) -> Bool)?
  var pairingDisconnect: (() -> Void)?
  var sessionWrite: ((Data) -> Bool)?
  var sessionDisconnect: (() -> Void)?
  var sessionAdmitted: (() -> Bool)?
  func begin(event: @escaping (PeripheralEvent) -> Void, read: @escaping (Bool, Int) -> DiscoveryRead) {}
  func publish() {}
  func advertise() {}
  func stop() {}
  func sendPairing(_ message: Data) throws {}
  func drainPairing() async {}
  func retirePairingConnection() {}
  func sessionCapacity(_ bytes: Int) -> Bool { true }
  func sendSession(_ message: Data) async throws {}
  func resumeSessionAdvertising() {}
  func tickSessionTransport() throws {}
}

@MainActor private final class CommandBarFindNotifierFake: FindDeviceNotifying {
  func post(identifier: String, peerName: String) async -> FindResult { .submitted }
  func clear(identifier: String) {}
}

@MainActor private final class CommandBarClipboardNativeFake: NativeClipboard {
  var automaticAccessAllowed = true
  var sample: ClipboardSample? = ClipboardSample(text: "hello", token: "t1")
  func read() -> ClipboardSample? { sample }
  func token() -> String? { sample?.token }
  func write(_ text: String, sensitive: Bool) -> Bool { true }
  func observe(_ enabled: Bool, changed: @escaping @MainActor () -> Void) {}
}

@MainActor private final class CommandBarHarness {
  let suiteName = "aniCe.CommandBarTests.\(UUID().uuidString)"
  let storage: UserDefaults
  let tempDir: URL
  let trustFile: URL
  let identity: IdentityService
  let discovery: MacDiscoveryModel
  let pairing: MacPairingModel
  let session: MacSessionModel
  let lan: MacLanSessionModel
  let connectionPause: MacConnectionPauseModel
  let phonePower: MacPhonePowerModel
  let findDevice: MacFindDeviceModel
  let clipboardNative: CommandBarClipboardNativeFake
  let clipboard: MacClipboardModel
  let transfer: MacTransferModel
  let playback: MacPlaybackModel
  let keyboardTrackpad: MacKeyboardTrackpadModel
  let floatingKeyboard: FloatingKeyboardController
  let navigation: ConnectionNavigation
  var openedMainCount = 0
  var isMainWindowOpen = true
  var isMainWindowFullScreen = false
  var minimizedCount = 0
  var toggledTrayCount = 0
  var openedSupportCount = 0
  lazy var router: CommandRouter = CommandRouter(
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
    openMainWindow: { [weak self] in self?.openedMainCount += 1 },
    minimizeMainWindow: { [weak self] in
      guard let self, self.isMainWindowOpen else { return .notOpen }
      if self.isMainWindowFullScreen { return .fullScreen }
      self.isMainWindowOpen = false
      self.minimizedCount += 1
      return .minimized
    },
    togglePasteTray: { [weak self] in self?.toggledTrayCount += 1 },
    openSupport: { [weak self] in self?.openedSupportCount += 1 }
  )

  init() throws {
    storage = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("anice-cmd-tests-\(UUID().uuidString)", isDirectory: true)
    trustFile = tempDir.appendingPathComponent("trust.json")
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

    let idStore = PairingMemoryIdentity()
    identity = IdentityService(storage: idStore, deviceName: "Test Mac", tagPrefix: "test.")
    let radio = CommandBarRadioFake()
    discovery = MacDiscoveryModel(adapter: radio)
    let pairingModel = MacPairingModel(
      identity: identity,
      discovery: discovery,
      makeStore: { [trustFile] in try PeerTrustStore(url: trustFile) }
    )
    pairing = pairingModel
    let peers = SessionPeerReservation()
    session = MacSessionModel(identity: identity, adapter: radio, store: { try await pairingModel.sessionStore() }, preferences: storage, peers: peers)
    lan = MacLanSessionModel(identity: identity, peers: peers, preferences: storage, store: { try await pairingModel.sessionStore() })
    connectionPause = MacConnectionPauseModel()
    phonePower = MacPhonePowerModel()
    findDevice = MacFindDeviceModel(notifier: CommandBarFindNotifierFake())
    clipboardNative = CommandBarClipboardNativeFake()
    clipboard = MacClipboardModel(
      native: clipboardNative,
      history: ClipboardHistory(storage: ClipboardHistoryFile(url: tempDir.appendingPathComponent("clip-history.json")), preferences: storage),
      preferences: ClipboardPreferences(storage: storage)
    )
    transfer = MacTransferModel(
      recoveryURL: nil,
      identity: identity,
      notificationPreferences: TransferNotificationPreferences(storage: storage),
      autoReceivePreferences: TransferAutoReceivePreferences(storage: storage),
      receiveDestinationPreferences: TransferReceiveDestinationPreferences(storage: storage)
    )
    playback = MacPlaybackModel()
    keyboardTrackpad = MacKeyboardTrackpadModel(preferences: storage)
    floatingKeyboard = FloatingKeyboardController(model: keyboardTrackpad, preferences: storage)
    navigation = ConnectionNavigation()
  }

  func trustAndroidPeer(name: String) async throws -> DeviceIdentity {
    let key = P256.Signing.PrivateKey()
    let peerID = UUID().uuidString.lowercased()
    let basePeer = try DeviceIdentity(
      deviceId: peerID,
      deviceName: name,
      publicKey: key.publicKey.x963Representation
    )
    var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(basePeer)) as? [String: Any])
    json["platform"] = "android"
    let androidBytes = try JSONSerialization.data(withJSONObject: json)
    let peer = try JSONDecoder().decode(DeviceIdentity.self, from: androidBytes)
    _ = try await identity.loadOrCreate()
    let localFP = try await identity.publicIdentity().fingerprint
    let hash = Data(repeating: 0xab, count: 32)
    let receipt = try key.signature(for: PairingCodec.receipt(hash, 1)).derRepresentation
    let record = PeerTrustRecord(
      peer: peer,
      localFingerprint: localFP,
      method: .qr,
      pairedAt: Date(),
      transcriptHash: hash,
      receipt: nil,
      active: false
    )
    let store = try await pairing.sessionStore()
    try store.prepare(record)
    try store.activate(peerID: peerID, hash: hash, receipt: receipt)
    await pairing.refresh()
    return peer
  }

  deinit {
    UserDefaults.standard.removePersistentDomain(forName: suiteName)
    try? FileManager.default.removeItem(at: tempDir)
  }
}

final class CommandBarTests: XCTestCase {
  func testCommandParserQuotesEscapesAndDurations() {
    XCTAssertNil(CommandParser.parse("   \n\t "))

    let quoted = CommandParser.parse(#"  FIND "Pixel 9"  "#)
    XCTAssertEqual(quoted?.verb, "find")
    XCTAssertEqual(quoted?.args, ["Pixel 9"])
    XCTAssertEqual(quoted?.rawArgs, #""Pixel 9""#)

    let escaped = CommandParser.parse(#"open\ files extra"#)
    XCTAssertEqual(escaped?.verb, "open files")
    XCTAssertEqual(escaped?.args, ["extra"])

    XCTAssertEqual(CommandParser.parseDuration(nil), .indefinite)
    XCTAssertEqual(CommandParser.parseDuration("until"), .indefinite)
    XCTAssertEqual(CommandParser.parseDuration("30m"), .timed(1800))
    XCTAssertEqual(CommandParser.parseDuration("2h"), .timed(7200))
    XCTAssertEqual(CommandParser.parseDuration("0m"), .invalid)
    XCTAssertEqual(CommandParser.parseDuration("-5m"), .invalid)
    XCTAssertEqual(CommandParser.parseDuration("25h"), .invalid)
    XCTAssertEqual(CommandParser.parseDuration("soon"), .invalid)

    XCTAssertEqual(CommandParser.parseClipboardPauseDuration(nil), .untilTurnedOn)
    XCTAssertEqual(CommandParser.parseClipboardPauseDuration("11m"), .minutes11)
    XCTAssertEqual(CommandParser.parseClipboardPauseDuration("21m"), .minutes21)
    XCTAssertEqual(CommandParser.parseClipboardPauseDuration("45m"), .minutes45)
    XCTAssertEqual(CommandParser.parseClipboardPauseDuration("3h"), .hours3)
    XCTAssertEqual(CommandParser.parseClipboardPauseDuration("9h"), .hours9)
    XCTAssertNil(CommandParser.parseClipboardPauseDuration("15m"))
  }

  @MainActor func testSafetyGatingRequiresExplicitSelectionForMutatingFuzzyMatch() async throws {
    let harness = try CommandBarHarness()
    // "rin" fuzzy-matches "ring" (find), which is mutating/remote; without explicitSelection it must not fire.
    let outcome = await harness.router.execute(query: "rin", selected: nil, explicitSelection: false)
    guard case .completed(let result) = outcome else {
      return XCTFail("Expected guidance result, not confirmation")
    }
    XCTAssertTrue(result.title.contains("Select"))
    XCTAssertEqual(result.disposition, .showResult)

    // Empty prompt on Return must also not execute anything mutating.
    let emptyOutcome = await harness.router.execute(query: "", selected: nil, explicitSelection: false)
    guard case .completed(let emptyResult) = emptyOutcome else {
      return XCTFail("Expected prompt guidance")
    }
    XCTAssertEqual(emptyResult.disposition, .showResult)
  }

  @MainActor func testStatusTruthAndNavigationCommands() async throws {
    let harness = try CommandBarHarness()

    let statusOutcome = await harness.router.execute(query: "status", selected: nil, explicitSelection: false)
    guard case .completed(let statusResult) = statusOutcome else {
      return XCTFail("Expected completed status")
    }
    XCTAssertEqual(statusResult.disposition, .showResult)
    XCTAssertTrue(statusResult.title.contains("No paired Android device"))
    // Must not fabricate Now Playing or Battery when absent.
    XCTAssertFalse(statusResult.rows.contains { $0.label == "Now Playing" || $0.label == "Battery" })

    let navOutcome = await harness.router.execute(query: "open messages", selected: nil, explicitSelection: false)
    guard case .completed(let navResult) = navOutcome else {
      return XCTFail("Expected navigation completion")
    }
    XCTAssertEqual(navResult.disposition, .dismiss)
    XCTAssertEqual(harness.navigation.destination, .features)
    XCTAssertEqual(harness.navigation.featurePanel, .messages)
    XCTAssertEqual(harness.openedMainCount, 1)

    let audioOutcome = await harness.router.execute(query: "open audio", selected: nil, explicitSelection: false)
    guard case .completed(let audioResult) = audioOutcome else {
      return XCTFail("Expected audio navigation completion")
    }
    XCTAssertEqual(audioResult.disposition, .dismiss)
    XCTAssertEqual(harness.navigation.featurePanel, .audioSharing)

    let trayOutcome = await harness.router.execute(query: "tray", selected: nil, explicitSelection: false)
    guard case .completed(let trayResult) = trayOutcome else {
      return XCTFail("Expected tray completion")
    }
    XCTAssertEqual(trayResult.disposition, .dismiss)
    XCTAssertEqual(harness.toggledTrayCount, 1)
  }

  @MainActor func testDisconnectRequiresDestructiveConfirmation() async throws {
    let harness = try CommandBarHarness()
    harness.session.allow()
    let outcome = await harness.router.execute(query: "disconnect", selected: nil, explicitSelection: false)
    guard case .needsConfirmation(let confirmation) = outcome else {
      return XCTFail("Expected disconnect to require inline confirmation")
    }
    XCTAssertTrue(confirmation.isDestructive)
    let result = await confirmation.execute()
    XCTAssertEqual(result.disposition, .showResult)
    XCTAssertTrue(result.title.contains("Disconnected"))
  }

  @MainActor func testCommandBarPanelNonActivatingInvariantsAndShortcutDefaults() throws {
    let panel = CommandBarPanel(
      contentRect: NSRect(x: 0, y: 0, width: 620, height: 200),
      styleMask: [.nonactivatingPanel, .borderless],
      backing: .buffered,
      defer: false
    )
    XCTAssertTrue(panel.canBecomeKey)
    XCTAssertFalse(panel.canBecomeMain)

    let binding = GlobalShortcutAction.commandBar.defaultBinding
    XCTAssertTrue(binding.valid)
    XCTAssertEqual(binding.keyCode, 0)
    XCTAssertEqual(binding.modifierFlags, [.control, .command])
    XCTAssertEqual(binding.label, "⌃⌘A")

    let name = "aniCe.CommandBarShortcutTests.\(UUID().uuidString)"
    let storage = try XCTUnwrap(UserDefaults(suiteName: name))
    defer { storage.removePersistentDomain(forName: name) }
    let preferences = GlobalShortcutPreferences(storage: storage) { _, _ in true }
    XCTAssertEqual(preferences.binding(.commandBar), binding)
    // Collisions with existing global actions must be rejected.
    XCTAssertFalse(preferences.set(preferences.binding(.tray), for: .commandBar))
    XCTAssertFalse(preferences.set(preferences.binding(.floatingKey), for: .commandBar))
    XCTAssertFalse(preferences.set(preferences.binding(.floatingKeyInput), for: .commandBar))
  }

  @MainActor func testAliasArgPreservationAutoConnectGuardAndFirstOpenFiltering() async throws {
    let harness = try CommandBarHarness()

    // 1-word alias "cp" for 2-word verb "clip pause" must preserve "45m".
    let cpOutcome = await harness.router.execute(query: "cp 45m", selected: nil, explicitSelection: false)
    guard case .completed(let cpResult) = cpOutcome else {
      return XCTFail("Expected cp 45m completion")
    }
    XCTAssertEqual(cpResult.tone, .success)
    XCTAssertEqual(cpResult.detail, ClipboardPauseDuration.minutes45.rawValue)
    XCTAssertTrue(harness.clipboard.isPaused)
    harness.clipboard.resume()

    // Explicit selection of two-word "clip.pause" with "clip pause 21m" must strip "pause" and apply 21m.
    let clipPauseSpec = try XCTUnwrap(harness.router.allSpecs().first { $0.id == "clip.pause" })
    let explicitOutcome = await harness.router.execute(query: "clip pause 21m", selected: clipPauseSpec, explicitSelection: true)
    guard case .completed(let explicitResult) = explicitOutcome else {
      return XCTFail("Expected explicit clip pause completion")
    }
    XCTAssertEqual(explicitResult.tone, .success)
    XCTAssertEqual(explicitResult.detail, ClipboardPauseDuration.minutes21.rawValue)

    // "pause 30m" when Auto connect is off must warn instead of reporting paused.
    let pauseOutcome = await harness.router.execute(query: "pause 30m", selected: nil, explicitSelection: false)
    guard case .completed(let pauseResult) = pauseOutcome else {
      return XCTFail("Expected pause warning")
    }
    XCTAssertEqual(pauseResult.tone, .warning)
    XCTAssertEqual(pauseResult.title, "Auto connect is off")

    // "devices" must route to open.devices (dismiss), not peers.
    let devicesOutcome = await harness.router.execute(query: "devices", selected: nil, explicitSelection: false)
    guard case .completed(let devicesResult) = devicesOutcome else {
      return XCTFail("Expected open devices completion")
    }
    XCTAssertEqual(devicesResult.disposition, .dismiss)
    XCTAssertEqual(harness.navigation.destination, .devices)

    // First-open empty-prompt suggestions must omit peer-only mutating actions and prioritize "pair".
    let emptySuggestions = harness.router.suggestions(for: "")
    XCTAssertFalse(emptySuggestions.contains { ["find", "clip.send", "lan.on", "connect", "pause"].contains($0.id) })
    XCTAssertEqual(emptySuggestions.first?.id, "pair")

    let supportOutcome = await harness.router.execute(query: "support", selected: nil, explicitSelection: false)
    guard case .completed(let supportResult) = supportOutcome else {
      return XCTFail("Expected support completion")
    }
    XCTAssertEqual(supportResult.disposition, .dismiss)
    XCTAssertEqual(harness.openedSupportCount, 1)

    // "minimize" dismisses when a main window is open and reports status when none is visible.
    let minimizeOpen = await harness.router.execute(query: "minimize", selected: nil, explicitSelection: false)
    guard case .completed(let minOpenResult) = minimizeOpen else {
      return XCTFail("Expected minimize completion")
    }
    XCTAssertEqual(minOpenResult.disposition, .dismiss)
    XCTAssertEqual(harness.minimizedCount, 1)

    let minimizeClosed = await harness.router.execute(query: "min", selected: nil, explicitSelection: false)
    guard case .completed(let minClosedResult) = minimizeClosed else {
      return XCTFail("Expected closed window status")
    }
    XCTAssertEqual(minClosedResult.disposition, .showResult)
    XCTAssertEqual(minClosedResult.title, "aniCe window is not open")

    harness.isMainWindowOpen = true
    harness.isMainWindowFullScreen = true
    let minimizeFullScreen = await harness.router.execute(query: "minimize", selected: nil, explicitSelection: false)
    guard case .completed(let minFullScreenResult) = minimizeFullScreen else {
      return XCTFail("Expected fullscreen minimize status")
    }
    XCTAssertEqual(minFullScreenResult.disposition, .showResult)
    XCTAssertEqual(minFullScreenResult.title, "Exit fullscreen to minimize aniCe")
  }

  @MainActor func testQuotedArgsUnsupportedArgRejectionPeerBoundConfirmationAndSelectionState() async throws {
    let harness = try CommandBarHarness()
    let peerA = try await harness.trustAndroidPeer(name: "Pixel 9")
    let peerB = try await harness.trustAndroidPeer(name: "Office Phone")
    harness.clipboard.select(peerA)

    // Quoted peer names strip quotes before peer matching.
    let findOutcome = await harness.router.execute(query: "find \"Pixel 9\"", selected: nil, explicitSelection: false)
    guard case .completed(let findResult) = findOutcome else {
      return XCTFail("Expected find completion")
    }
    XCTAssertEqual(findResult.title, "Cannot ring Pixel 9")

    // Zero-argument commands reject trailing arguments rather than silently ignoring them.
    let clipArgOutcome = await harness.router.execute(query: "clip send to Office", selected: nil, explicitSelection: false)
    guard case .completed(let clipArgResult) = clipArgOutcome else {
      return XCTFail("Expected unsupported-argument warning")
    }
    XCTAssertEqual(clipArgResult.tone, .warning)
    XCTAssertEqual(clipArgResult.title, "\"clip send\" does not accept arguments")

    // Sensitive clipboard confirmation binds to the named peer and aborts if selection changes.
    harness.clipboardNative.sample = ClipboardSample(text: "secret", sensitive: true, token: "s1")
    let channelA = CommandBarSessionChannelFake(peer: peerA)
    harness.clipboard.available(channelA)
    _ = await harness.clipboard.handle(
      try ClipboardMessage(kind: 1, fields: [.text(UUID().uuidString.lowercased()), .integer(65536), .integer(3072)]).encode(),
      on: channelA.descriptor
    )
    _ = await harness.clipboard.handle(
      try ClipboardMessage(kind: 2, fields: [.integer(1), .bool(true)]).encode(),
      on: channelA.descriptor
    )
    for _ in 0..<10 { await Task.yield() }
    let sensitiveOutcome = await harness.router.execute(query: "clip send", selected: nil, explicitSelection: false)
    guard case .needsConfirmation(let clipConfirm) = sensitiveOutcome else {
      return XCTFail("Expected sensitive clipboard confirmation")
    }
    harness.clipboard.select(peerB)
    let clipAbortResult = await clipConfirm.execute()
    XCTAssertEqual(clipAbortResult.tone, .warning)
    XCTAssertEqual(clipAbortResult.title, "Selected phone changed — clipboard not sent")

    // Disconnect confirmation binds to the named connection and aborts if replaced before confirmation.
    harness.session.allow()
    harness.session.selectedPeer = peerA
    let disconnectOutcome = await harness.router.execute(query: "disconnect", selected: nil, explicitSelection: false)
    guard case .needsConfirmation(let disconnectConfirm) = disconnectOutcome else {
      return XCTFail("Expected disconnect confirmation")
    }
    harness.session.selectedPeer = peerB
    let disconnectAbortResult = await disconnectConfirm.execute()
    XCTAssertEqual(disconnectAbortResult.tone, .warning)
    XCTAssertEqual(disconnectAbortResult.title, "Active connection changed — disconnect cancelled")

    // Arrow keys reveal collapsed suggestions before selecting a row, and selection stays bound by command ID across reorders.
    let statusSpec = try XCTUnwrap(harness.router.allSpecs().first { $0.id == "status" })
    let peersSpec = try XCTUnwrap(harness.router.allSpecs().first { $0.id == "peers" })
    let findSpec = try XCTUnwrap(harness.router.allSpecs().first { $0.id == "find" })

    var selection = CommandBarSelectionState()
    let revealedOnly = selection.move(by: 1, visible: [statusSpec, peersSpec], suggestionsVisible: false)
    XCTAssertFalse(revealedOnly)
    XCTAssertTrue(selection.revealedTemporarily)
    XCTAssertNil(selection.resolvedSelection(in: [statusSpec, peersSpec], suggestionsVisible: false))

    XCTAssertTrue(selection.move(by: 1, visible: [statusSpec, peersSpec], suggestionsVisible: true))
    XCTAssertEqual(selection.selectedID, "status")
    let reordered = [findSpec, statusSpec, peersSpec]
    XCTAssertEqual(selection.resolvedSelection(in: reordered, suggestionsVisible: true)?.id, "status")

    // Escape only closes a feature panel when the Features destination is currently visible.
    harness.navigation.openFeature(.messages)
    XCTAssertTrue(harness.navigation.isFeaturePanelVisible)
    harness.navigation.select(.settings)
    XCTAssertFalse(harness.navigation.isFeaturePanelVisible)
    harness.navigation.closeFeature()
    XCTAssertEqual(harness.navigation.destination, .settings)

    // Tab completion preserves arguments instead of truncating to bare verb, including two-word aliases.
    let pauseSpec = try XCTUnwrap(harness.router.allSpecs().first { $0.id == "pause" })
    let lanOnSpec = try XCTUnwrap(harness.router.allSpecs().first { $0.id == "lan.on" })
    harness.lan.allow(selected: peerA, bluetoothAllowing: false)
    let lanOffSpec = try XCTUnwrap(harness.router.allSpecs().first { $0.id == "lan.off" })
    harness.lan.disconnect()
    XCTAssertEqual(CommandBarSelectionState.completedQuery(currentQuery: "pause 30m", spec: pauseSpec), "pause 30m")
    XCTAssertEqual(CommandBarSelectionState.completedQuery(currentQuery: #"f "Office Phone""#, spec: findSpec), #"find "Office Phone""#)
    XCTAssertEqual(CommandBarSelectionState.completedQuery(currentQuery: #"lan connect "Office Phone""#, spec: lanOnSpec), #"lan on "Office Phone""#)
    XCTAssertEqual(CommandBarSelectionState.completedQuery(currentQuery: "lan disconnect", spec: lanOffSpec), "lan off")

    // Saved custom shortcut on Paste Tray (⌃⌘A) wins over Command Bar's new default on upgrade.
    let upgradeSuite = "aniCe.UpgradeShortcut.\(UUID().uuidString)"
    let upgradeStorage = try XCTUnwrap(UserDefaults(suiteName: upgradeSuite))
    defer { upgradeStorage.removePersistentDomain(forName: upgradeSuite) }
    let ctrlCmdA = GlobalShortcut(keyCode: 0, modifierFlags: [.control, .command])
    upgradeStorage.set(
      ["keyCode": Int(ctrlCmdA.keyCode), "modifiers": Int(ctrlCmdA.modifierFlags.rawValue)],
      forKey: "ui.globalShortcut.\(GlobalShortcutAction.tray.rawValue)"
    )
    let upgradedPrefs = GlobalShortcutPreferences(storage: upgradeStorage) { _, _ in true }
    XCTAssertEqual(upgradedPrefs.binding(.tray), ctrlCmdA)
    XCTAssertTrue(upgradedPrefs.isDefaultYielded(.commandBar))

    // Disconnect confirmation aborts if the session attempt token changes, even for the same peer.
    harness.session.selectedPeer = peerA
    harness.session.allow()
    let samePeerDisconnect = await harness.router.execute(query: "disconnect", selected: nil, explicitSelection: false)
    guard case .needsConfirmation(let samePeerConfirm) = samePeerDisconnect else {
      return XCTFail("Expected disconnect confirmation")
    }
    harness.session.disconnect()
    harness.session.allow()
    let samePeerAbort = await samePeerConfirm.execute()
    XCTAssertEqual(samePeerAbort.tone, .warning)
    XCTAssertEqual(samePeerAbort.title, "Active connection changed — disconnect cancelled")
  }

  @MainActor
  func testSelectAdjacentCyclesPrimaryDestinationsAndClearsFeaturePanel() {
    let nav = ConnectionNavigation()
    XCTAssertEqual(nav.destination, .home)

    nav.selectAdjacent(offset: -1)
    XCTAssertEqual(nav.destination, .about)

    nav.selectAdjacent(offset: 1)
    XCTAssertEqual(nav.destination, .home)

    nav.openFeature(.messages)
    XCTAssertTrue(nav.isFeaturePanelVisible)
    nav.selectAdjacent(offset: 1)
    XCTAssertEqual(nav.destination, .settings)
    XCTAssertFalse(nav.isFeaturePanelVisible)

    nav.openGuide(nil)
    XCTAssertEqual(nav.destination, .guide)
    nav.selectAdjacent(offset: 1)
    XCTAssertEqual(nav.destination, .devices)
  }

  @MainActor
  func testIsAniCeMainWindowMatchesMainIdentifiersAndExcludesPanels() {
    let mainById = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
    mainById.identifier = NSUserInterfaceItemIdentifier("main")
    XCTAssertTrue(mainById.isAniCeMainWindow)

    let mainBySwiftUIId = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
    mainBySwiftUIId.identifier = NSUserInterfaceItemIdentifier("main-AppWindow-1")
    XCTAssertTrue(mainBySwiftUIId.isAniCeMainWindow)

    let mainByTitle = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
    mainByTitle.title = "aniCe"
    XCTAssertTrue(mainByTitle.isAniCeMainWindow)

    let panel = NSPanel(contentRect: .zero, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
    panel.identifier = NSUserInterfaceItemIdentifier("main")
    panel.title = "aniCe"
    XCTAssertFalse(panel.isAniCeMainWindow)
  }

  @MainActor func testPeerTransportSummaryHandlesCheckingLanWithAndWithoutBluetooth() {
    XCTAssertEqual(
      CommandRouter.peerTransportSummary(bluetoothConnected: true, lanConnected: false, lanVerifying: true, fallback: "Disconnected"),
      "BLE · Checking LAN"
    )
    XCTAssertEqual(
      CommandRouter.peerTransportSummary(bluetoothConnected: false, lanConnected: false, lanVerifying: true, fallback: "Checking LAN"),
      "Checking LAN"
    )
    XCTAssertEqual(
      CommandRouter.peerTransportSummary(bluetoothConnected: true, lanConnected: true, lanVerifying: false, fallback: "Disconnected"),
      "BLE + LAN"
    )
  }

  @MainActor func testMirroringAdvancedAndFeatureNavigationCommands() async throws {
    let harness = try CommandBarHarness()
    let mirroring = MacScreenMirroringModel(windowFactory: { nil })
    let advanced = MacAdvancedModel(storage: harness.storage)
    let router = CommandRouter(
      discovery: harness.discovery,
      pairing: harness.pairing,
      session: harness.session,
      lan: harness.lan,
      connectionPause: harness.connectionPause,
      phonePower: harness.phonePower,
      findDevice: harness.findDevice,
      clipboard: harness.clipboard,
      transfer: harness.transfer,
      playback: harness.playback,
      keyboardTrackpad: harness.keyboardTrackpad,
      floatingKeyboard: harness.floatingKeyboard,
      navigation: harness.navigation,
      screenMirroring: mirroring,
      advanced: advanced,
      openMainWindow: { harness.openedMainCount += 1 },
      togglePasteTray: { harness.toggledTrayCount += 1 },
      openSupport: { harness.openedSupportCount += 1 }
    )

    for (verb, feature) in [
      ("open mirroring", AppFeature.screenMirroring),
      ("open control", AppFeature.keyboardTrackpad),
      ("open playback", AppFeature.playback),
      ("open find", AppFeature.findDevice),
    ] {
      let outcome = await router.execute(query: verb, selected: nil, explicitSelection: false)
      guard case .completed(let result) = outcome else {
        return XCTFail("Expected completion for \(verb)")
      }
      XCTAssertEqual(result.disposition, .dismiss)
      XCTAssertEqual(harness.navigation.destination, .features)
      XCTAssertEqual(harness.navigation.featurePanel, feature)
    }

    let advOutcome = await router.execute(query: "open advanced", selected: nil, explicitSelection: false)
    guard case .completed(let advResult) = advOutcome else {
      return XCTFail("Expected completion for open advanced")
    }
    XCTAssertEqual(advResult.disposition, .dismiss)
    XCTAssertEqual(harness.navigation.destination, .advanced)
    XCTAssertEqual(harness.navigation.advancedTool, .scrcpy)

    let mirrorOutcome = await router.execute(query: "mirror", selected: nil, explicitSelection: false)
    guard case .completed(let mirrorResult) = mirrorOutcome else {
      return XCTFail("Expected completion for mirror")
    }
    XCTAssertEqual(mirrorResult.tone, .warning)
    XCTAssertEqual(mirrorResult.title, "Cannot request Screen Mirroring")

    let audioSharing = MacAudioSharingModel()
    let smsNotifier = MacSmsNotifier(preferences: SmsPreferences(storage: harness.storage))
    let smsModel = MacSmsModel(notifier: smsNotifier)
    let peer = try await harness.trustAndroidPeer(name: "Pixel 9")
    let smsChannel = CommandBarSessionChannelFake(peer: peer)
    smsModel.available(smsChannel)
    let fullRouter = CommandRouter(
      discovery: harness.discovery,
      pairing: harness.pairing,
      session: harness.session,
      lan: harness.lan,
      connectionPause: harness.connectionPause,
      phonePower: harness.phonePower,
      findDevice: harness.findDevice,
      clipboard: harness.clipboard,
      transfer: harness.transfer,
      playback: harness.playback,
      keyboardTrackpad: harness.keyboardTrackpad,
      floatingKeyboard: harness.floatingKeyboard,
      navigation: harness.navigation,
      screenMirroring: mirroring,
      advanced: advanced,
      audioSharing: audioSharing,
      sms: smsModel,
      openMainWindow: { harness.openedMainCount += 1 },
      togglePasteTray: { harness.toggledTrayCount += 1 },
      openSupport: { harness.openedSupportCount += 1 }
    )

    let audioSpecs = fullRouter.suggestions(for: "audio start")
    XCTAssertEqual(audioSpecs.first?.id, "audio.start")

    let msgMissingArgs = await fullRouter.execute(query: "msg +15551234", selected: nil, explicitSelection: false)
    guard case .completed(let msgUsageResult) = msgMissingArgs else {
      return XCTFail("Expected usage warning for msg without body")
    }
    XCTAssertEqual(msgUsageResult.tone, .warning)
    XCTAssertEqual(msgUsageResult.title, "Usage: msg <number> <message>")

    // Command Bar scrcpy must not start an unrelated ready ADB device when the paired peer doesn't match.
    let scrcpySuite = "CommandBarTests.scrcpy.\(UUID().uuidString)"
    let scrcpyDefaults = UserDefaults(suiteName: scrcpySuite)!
    scrcpyDefaults.set(true, forKey: "ui.advancedToolsEnabled")
    defer { scrcpyDefaults.removePersistentDomain(forName: scrcpySuite) }
    let tempRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("anice-cmd-scrcpy-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    let adbScript = """
    #!/bin/sh
    if [ "$1" = "devices" ]; then
      echo "List of devices attached"
      echo "SER_OTHER device usb:1-1 product:a34x model:SM_A346E device:a34x transport_id:1"
    fi
    exit 0
    """
    try adbScript.write(to: tempRoot.appendingPathComponent("adb"), atomically: true, encoding: .utf8)
    try "#!/bin/sh\nexit 0\n".write(to: tempRoot.appendingPathComponent("scrcpy"), atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tempRoot.appendingPathComponent("adb").path)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tempRoot.appendingPathComponent("scrcpy").path)
    try Data([0x50, 0x4B]).write(to: tempRoot.appendingPathComponent("scrcpy-server"))
    let meta = AdbToolchainMetadata(tag: "v5.1", assetName: "scrcpy-macos-aarch64-v5.1.tar.gz", sha256: "abc", installedAt: Date())
    try JSONEncoder().encode(meta).write(to: tempRoot.appendingPathComponent("install-meta.json"))
    let mismatchedAdvanced = MacAdvancedModel(
      toolchainManager: AdbToolchainManager(managedDirectory: tempRoot),
      storage: scrcpyDefaults
    )
    await mismatchedAdvanced.ensureToolchainChecked(force: true)
    await mismatchedAdvanced.refreshDevices()
    let mismatchedRouter = CommandRouter(
      discovery: harness.discovery,
      pairing: harness.pairing,
      session: harness.session,
      lan: harness.lan,
      connectionPause: harness.connectionPause,
      phonePower: harness.phonePower,
      findDevice: harness.findDevice,
      clipboard: harness.clipboard,
      transfer: harness.transfer,
      playback: harness.playback,
      keyboardTrackpad: harness.keyboardTrackpad,
      floatingKeyboard: harness.floatingKeyboard,
      navigation: harness.navigation,
      screenMirroring: mirroring,
      advanced: mismatchedAdvanced,
      openMainWindow: { harness.openedMainCount += 1 },
      togglePasteTray: { harness.toggledTrayCount += 1 },
      openSupport: { harness.openedSupportCount += 1 }
    )
    let scrcpySpec = mismatchedRouter.suggestions(for: "scrcpy").first { $0.id == "scrcpy.start" }
    XCTAssertEqual(scrcpySpec?.availability, .unavailable("No matching ADB device — open Advanced to choose"))

    let msgOutcome = await fullRouter.execute(query: "msg +15551234567 Hello from Command Bar", selected: nil, explicitSelection: false)
    guard case .needsConfirmation(let smsConfirm) = msgOutcome else {
      return XCTFail("Expected confirmation for msg")
    }
    XCTAssertEqual(smsConfirm.prompt, "Send SMS to +15551234567?")
    XCTAssertEqual(smsConfirm.detail, "Hello from Command Bar")
    let sentResult = await smsConfirm.execute()
    XCTAssertEqual(sentResult.tone, .success)
  }

  @MainActor func testGuestSessionAppearsInStatusPeersAndCanEnd() async throws {
    let harness = try CommandBarHarness()
    let guestLan = GuestLanModel(identity: harness.identity, advertiseBonjour: false)
    let guestTransfer = MacTransferModel(
      recoveryURL: nil,
      notificationPreferences: TransferNotificationPreferences(storage: nil),
      autoReceivePreferences: TransferAutoReceivePreferences(storage: nil),
      receiveDestinationPreferences: TransferReceiveDestinationPreferences(storage: nil),
      allowAutoReceive: false
    )
    let guestClipboard = MacClipboardModel(
      native: MacClipboard(),
      history: ClipboardHistory(storage: nil, preferences: nil),
      preferences: ClipboardPreferences(storage: nil),
      allowAutomatic: false,
      allowOpenLink: false
    )
    let guestKey = P256.Signing.PrivateKey().publicKey.x963Representation
    let guestFp = SHA256.hash(data: guestKey).map { String(format: "%02x", $0) }.joined()
    let guestObj: [String: Any] = [
      "identitySchemaVersion": 1,
      "deviceId": UUID().uuidString.lowercased(),
      "deviceName": "Guest Pixel",
      "platform": "android",
      "algorithm": "ECDSA_P256_SHA256",
      "publicKey": guestKey.base64EncodedString(),
      "fingerprint": guestFp,
    ]
    let guestPeer = try DeviceIdentity.decode(JSONSerialization.data(withJSONObject: guestObj))
    guestLan.authenticatedPeer = guestPeer
    guestLan.phase = .connected
    guestLan.state = "Secured"
    guestLan.ttlMinutes = 30
    guestLan.remainingSeconds = 1200

    let router = CommandRouter(
      discovery: harness.discovery,
      pairing: harness.pairing,
      session: harness.session,
      lan: harness.lan,
      connectionPause: harness.connectionPause,
      phonePower: harness.phonePower,
      findDevice: harness.findDevice,
      clipboard: harness.clipboard,
      transfer: harness.transfer,
      playback: harness.playback,
      keyboardTrackpad: harness.keyboardTrackpad,
      floatingKeyboard: harness.floatingKeyboard,
      navigation: harness.navigation,
      guestLan: guestLan,
      guestTransfer: guestTransfer,
      guestClipboard: guestClipboard,
      openMainWindow: { harness.openedMainCount += 1 },
      togglePasteTray: { harness.toggledTrayCount += 1 },
      openSupport: { harness.openedSupportCount += 1 }
    )

    let statusOutcome = await router.execute(query: "status", selected: nil, explicitSelection: false)
    guard case .completed(let statusResult) = statusOutcome else {
      return XCTFail("Expected completed status result")
    }
    XCTAssertEqual(statusResult.title, "Guest Pixel · Temporary")
    XCTAssertTrue(statusResult.rows.contains { $0.label == "LAN" && $0.value == "Secured" })
    XCTAssertTrue(statusResult.rows.contains { $0.label == "Session" && $0.value == "Temporary · 20m left" })

    let peersOutcome = await router.execute(query: "peers", selected: nil, explicitSelection: false)
    guard case .completed(let peersResult) = peersOutcome else {
      return XCTFail("Expected completed peers result")
    }
    XCTAssertEqual(peersResult.title, "1 temporary device")
    XCTAssertTrue(peersResult.rows.contains { $0.label == "Guest Pixel (Temporary)" })

    let endOutcome = await router.execute(query: "end temp", selected: nil, explicitSelection: false)
    guard case .needsConfirmation(let confirm) = endOutcome else {
      return XCTFail("Expected confirmation for end temp")
    }
    let endResult = await confirm.execute()
    XCTAssertEqual(endResult.title, "Ended temporary session with Guest Pixel")
    XCTAssertEqual(guestLan.phase, GuestLanModel.Phase.idle)
  }
}

@MainActor private final class CommandBarSessionChannelFake: SecuredChannel {
  let descriptor: ChannelDescriptor
  init(peer: DeviceIdentity) {
    self.descriptor = ChannelDescriptor(instance: "cb-test-\(peer.fingerprint)", transport: "lan", peer: peer)
  }
  func sendData(_ payload: Data) async throws {}
}
