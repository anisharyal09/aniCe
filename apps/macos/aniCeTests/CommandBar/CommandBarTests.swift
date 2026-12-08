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
  var toggledTrayCount = 0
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
    togglePasteTray: { [weak self] in self?.toggledTrayCount += 1 }
  )

  init() throws {
    storage = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("anice-cmd-tests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

    let idStore = PairingMemoryIdentity()
    identity = IdentityService(storage: idStore, deviceName: "Test Mac", tagPrefix: "test.")
    let radio = CommandBarRadioFake()
    discovery = MacDiscoveryModel(adapter: radio)
    let pairingModel = MacPairingModel(identity: identity, discovery: discovery)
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
  }
}
