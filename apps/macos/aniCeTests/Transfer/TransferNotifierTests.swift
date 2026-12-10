// SPDX-License-Identifier: GPL-3.0-or-later
// Verifies native notification formatting, action dispatch, event sink emissions and multi-device ordering.
import XCTest
import CryptoKit
import UserNotifications
@testable import aniCe

@MainActor
final class TransferNotifierTests: XCTestCase {
  private var tempDir: URL!

  override func setUp() async throws {
    try await super.setUp()
    tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDown() async throws {
    if let tempDir, FileManager.default.fileExists(atPath: tempDir.path) {
      try? FileManager.default.removeItem(at: tempDir)
    }
    try await super.tearDown()
  }

  func testNotificationContentFormatting() {
    let batchId = UUID()
    let batch = TransferBatch(
      id: batchId,
      files: [
        TransferFile(id: UUID(), name: "photo1.jpg", size: 10_485_760, sha256: Data(repeating: 1, count: 32), localURL: nil),
        TransferFile(id: UUID(), name: "photo2.jpg", size: 5_242_880, sha256: Data(repeating: 2, count: 32), localURL: nil)
      ],
      totalBytes: 15_728_640,
      peerName: "Pixel 9"
    )

    let offerContent = TransferNotificationContent.offer(batch: batch)
    XCTAssertEqual(offerContent.title, "Incoming files from Pixel 9")
    XCTAssertTrue(offerContent.body.contains("2 files"))
    XCTAssertEqual(offerContent.categoryIdentifier, MacTransferNotifier.Category.offer)
    XCTAssertEqual(offerContent.identifier, "transfer-offer-\(batch.idString)")
    XCTAssertFalse(offerContent.body.contains("photo1.jpg"), "Offer body must not contain unvalidated peer file names")

    let downloadFolder = tempDir.appendingPathComponent("Downloads")
    let completedContent = TransferNotificationContent.completed(fileCount: 2, totalBytes: batch.totalBytes,
      folder: downloadFolder, batchId: batchId)
    XCTAssertEqual(completedContent.title, "Files received")
    XCTAssertTrue(completedContent.body.contains("2 files"))
    XCTAssertTrue(completedContent.body.contains("saved to Downloads."))
    XCTAssertEqual(completedContent.categoryIdentifier, MacTransferNotifier.Category.result)
  }

  func testEventSinkFiresIncomingOfferCompletedAndFailedOnlyWhenReceiving() async throws {
    let model = MacTransferModel()
    let channel = MockSecuredChannel(instance: "test-channel")
    model.available(channel)
    _ = await model.handle(try TransferMessage.capability().encode(), on: channel.descriptor)

    var events: [TransferEvent] = []
    model.onEvent = { events.append($0) }

    let batchId = UUID().uuidString.lowercased()
    let fileId = UUID().uuidString.lowercased()
    let payload = Data([10, 20, 30, 40, 50])
    let hash = Data(SHA256.hash(data: payload))

    let offerMsg = TransferMessage.offer(
      batch: batchId,
      sliceIndex: 0,
      totalSlices: 1,
      totalFiles: 1,
      totalBytes: Int64(payload.count),
      files: [
        SessionCBOR.array([
          .text(fileId),
          .text("test.bin"),
          .integer(Int64(payload.count)),
          .bytes(hash)
        ])
      ]
    )
    _ = await model.handle(try offerMsg.encode(), on: channel.descriptor)

    XCTAssertEqual(events.count, 1)
    if case .incomingOffer(let batch) = events.first {
      XCTAssertEqual(batch.idString, batchId)
      XCTAssertEqual(batch.totalBytes, Int64(payload.count))
    } else {
      XCTFail("Expected incomingOffer event")
    }

    XCTAssertNotNil(model.pendingOffer)
    XCTAssertEqual(model.pendingOffer?.idString, batchId)

    // Accept offer and stream the file
    let dest = tempDir.appendingPathComponent("Received")
    try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
    await model.acceptIncomingOffer(destination: dest)

    XCTAssertNil(model.pendingOffer, "pendingOffer must be nil after acceptance")
    XCTAssertEqual(model.receiveFolder, dest)

    let chunkMsg = TransferMessage.chunk(batch: batchId, file: fileId, offset: 0, data: payload)
    _ = await model.handle(try chunkMsg.encode(), on: channel.descriptor)

    // Wait for async finalization
    for _ in 0..<50 {
      if case .completed = model.state { break }
      try await Task.sleep(nanoseconds: 10_000_000)
    }

    guard case .completed = model.state else {
      XCTFail("Model should reach completed state")
      return
    }

    XCTAssertEqual(events.count, 2)
    if case .completed(let count, let bytes) = events[1] {
      XCTAssertEqual(count, 1)
      XCTAssertEqual(bytes, Int64(payload.count))
    } else {
      XCTFail("Expected completed event for receiver")
    }

    // Published URLs survived cleanup
    XCTAssertEqual(model.publishedURLs.count, 1)
    XCTAssertEqual(model.publishedURLs.first?.lastPathComponent, "test.bin")
    XCTAssertEqual(model.receiveFolder, dest)

    // Dismiss clears published URLs and receive folder
    model.dismiss()
    XCTAssertTrue(model.publishedURLs.isEmpty)
    XCTAssertNil(model.receiveFolder)
  }

  func testStaleActionGuardDoesNotAcceptWhenPendingOfferIsNil() async {
    let model = MacTransferModel()
    var windowOpened = false
    let notifier = MacTransferNotifier(
      model: model,
      openMainWindow: { windowOpened = true }
    )

    XCTAssertNil(model.pendingOffer)
    notifier.handleAction(MacTransferNotifier.Action.accept)
    notifier.handleAction(MacTransferNotifier.Action.decline)

    // Neither accept nor decline changed model state
    XCTAssertEqual(model.state, .idle)

    notifier.handleAction(MacTransferNotifier.Action.choose)
    XCTAssertFalse(windowOpened, "Unbound legacy actions do not select a successor operation")
  }

  func testPauseFailureAndUnverifiedCompletionNeverPostAlerts() {
    let model = MacTransferModel()
    XCTAssertTrue(model.notificationPreferences.enabled)
    XCTAssertFalse(model.notificationPreferences.sound)
    let suite = "aniCe.transfer-notif-optout.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(false, forKey: "transfer.offerNotifications")
    XCTAssertFalse(TransferNotificationPreferences(storage: defaults).enabled)
    let center = SpyNotificationCenter()
    let notifier = MacTransferNotifier(model: model, openMainWindow: {}, center: center)
    let batch = makeBatch(count: 1)
    for _ in 0..<20 {
      notifier.handle(.paused(batch: batch, reason: "Local network connection lost", canResumeOverBle: true))
      notifier.handle(.resumed)
    }
    notifier.handle(.completed(fileCount: 1, totalBytes: 10))
    notifier.handle(.failed(reason: "Connection lost"))
    XCTAssertFalse(center.requestedAuthorization)
    XCTAssertTrue(center.added.isEmpty)
    XCTAssertEqual(model.state, .idle)
  }

  func testBackgroundReceiveWaitsForPermissionAndKeepsItsOriginalFolder() async throws {
    let folder = tempDir.appendingPathComponent("Received")
    let nextFolder = tempDir.appendingPathComponent("Next batch")
    let model = completedReceive(folder: folder)
    let center = SpyNotificationCenter()
    center.holdAuthorization = true
    var revealed: [URL] = []
    let notifier = MacTransferNotifier(model: model, openMainWindow: {}, center: center,
      applicationIsActive: { false }, revealReceivedFolder: { revealed.append($0) })
    notifier.handle(.completed(fileCount: 1, totalBytes: 1024))
    notifier.handle(.completed(fileCount: 1, totalBytes: 1024))
    XCTAssertTrue(center.requestedAuthorization)
    XCTAssertEqual(center.pendingAuthorization.count, 1, "A repeated completion cannot queue another notice")
    XCTAssertTrue(center.added.isEmpty, "Do not publish before notification permission resolves")

    model.receiveFolder = nextFolder
    center.resolveAuthorization(granted: true)
    await waitForDelivery(center)
    let notice = try XCTUnwrap(center.added.first)
    let resultCategory = try XCTUnwrap(MacTransferNotifier.notificationCategories().first {
      $0.identifier == MacTransferNotifier.Category.result
    })
    let showAction = try XCTUnwrap(resultCategory.actions.first {
      $0.identifier == MacTransferNotifier.Action.showInFinder
    })
    XCTAssertFalse(showAction.options.contains(.foreground))
    try exportNotificationReview(notice, category: resultCategory, name: "transfer-received")
    XCTAssertEqual(center.added.count, 1)
    XCTAssertEqual(notice.content.title, "Files received")
    XCTAssertNil(notice.content.userInfo["receivedFolder"])
    XCTAssertNil(notice.content.userInfo["batchId"])
    notifier.handleAction(MacTransferNotifier.Action.showInFinder, identifier: notice.identifier,
      category: notice.content.categoryIdentifier, sourceToken: notice.content.userInfo["anice.transfer.token"] as? String)
    XCTAssertEqual(revealed, [folder], "An old result must not open the next batch's folder")
    notifier.handleAction(MacTransferNotifier.Action.showInFinder, identifier: notice.identifier,
      category: notice.content.categoryIdentifier, sourceToken: "wrong-token")
    XCTAssertEqual(revealed, [folder])
  }

  func testCompletionIsDroppedWhenTheAppReturnsWhilePermissionResolves() async {
    let model = completedReceive(folder: tempDir)
    let center = SpyNotificationCenter()
    center.holdAuthorization = true
    var active = false
    let notifier = MacTransferNotifier(model: model, openMainWindow: {}, center: center,
      applicationIsActive: { active })
    notifier.handle(.completed(fileCount: 1, totalBytes: 1024))
    XCTAssertEqual(center.pendingAuthorization.count, 1)
    active = true
    center.resolveAuthorization(granted: true)
    await Task.yield()
    XCTAssertTrue(center.added.isEmpty)
  }

  func testReceiveNoticeRespectsForegroundOptOutAndDeniedPermission() async {
    let cases = [(false, false, true), (true, true, true), (true, false, false)]
    XCTAssertEqual(cases.count, 3)
    for (enabled, active, granted) in cases {
      let model = completedReceive(folder: tempDir)
      model.notificationPreferences.enabled = enabled
      let center = SpyNotificationCenter()
      center.authorizationGranted = granted
      let notifier = MacTransferNotifier(model: model, openMainWindow: {}, center: center,
        applicationIsActive: { active })
      notifier.handle(.completed(fileCount: 1, totalBytes: 1024))
      await Task.yield()
      XCTAssertTrue(center.added.isEmpty)
      XCTAssertEqual(center.requestedAuthorization, enabled && !active)
    }
  }

  func testNotificationSoundRespectsPlaySoundPreference() async {
    for soundEnabled in [false, true] {
      let model = completedReceive(folder: tempDir)
      model.notificationPreferences.sound = soundEnabled
      let center = SpyNotificationCenter()
      let notifier = MacTransferNotifier(model: model, openMainWindow: {}, center: center,
        applicationIsActive: { false })
      notifier.handle(.completed(fileCount: 1, totalBytes: 1024))
      await waitForDelivery(center)
      let request = center.added.last
      if soundEnabled {
        XCTAssertEqual(request?.content.sound, .default)
      } else {
        XCTAssertNil(request?.content.sound)
      }
    }
  }

  func testTurningNotificationsOffCancelsACompletionWaitingForPermission() async {
    let model = completedReceive(folder: tempDir)
    let center = SpyNotificationCenter()
    center.holdAuthorization = true
    let notifier = MacTransferNotifier(model: model, openMainWindow: {}, center: center,
      applicationIsActive: { false })
    notifier.handle(.completed(fileCount: 1, totalBytes: 1024))
    XCTAssertEqual(center.pendingAuthorization.count, 1)
    model.notificationPreferences.enabled = false
    model.notificationPreferences.enabled = true
    center.resolveAuthorization(granted: true)
    await Task.yield()
    XCTAssertTrue(center.added.isEmpty)
  }

  func testExpiredOfferCannotPostAfterDelayedPermissionApproval() async {
    let model = MacTransferModel()
    model.notificationPreferences.enabled = true
    let batch = makeBatch(count: 1)
    model.state = .incomingOffer(batch: batch)
    let center = SpyNotificationCenter()
    center.holdAuthorization = true
    let notifier = MacTransferNotifier(model: model, openMainWindow: {}, center: center,
      applicationIsActive: { false })
    notifier.handle(.incomingOffer(batch))
    XCTAssertEqual(center.pendingAuthorization.count, 1)
    model.state = .idle
    center.resolveAuthorization(granted: true)
    await Task.yield()
    XCTAssertTrue(center.added.isEmpty)
  }

  private func completedReceive(folder: URL) -> MacTransferModel {
    let model = MacTransferModel()
    model.notificationPreferences.enabled = true
    model.receiving = true
    model.receiveFolder = folder
    model.publishedURLs = [folder.appendingPathComponent("received.bin")]
    model.state = .completed(batchId: UUID(), fileCount: 1, totalBytes: 1024)
    return model
  }

  private func waitForDelivery(_ center: SpyNotificationCenter) async {
    for _ in 0..<50 {
      if !center.added.isEmpty { return }
      try? await Task.sleep(for: .milliseconds(10))
    }
    XCTFail("Receive notification was not delivered after approval")
  }

  func testOfferActionsRecheckTheirBatchAfterDeferredExecutionAndAreOneShot() async throws {
    let model = MacTransferModel()
    let channel = MockSecuredChannel()
    model.activeChannel = channel
    model.notificationPreferences.enabled = true
    let batch = makeBatch(count: 1)
    model.state = .incomingOffer(batch: batch)
    let center = SpyNotificationCenter()
    var scheduled: [@MainActor () async -> Void] = []
    let notifier = MacTransferNotifier(model: model, openMainWindow: {}, center: center,
      applicationIsActive: { false }, scheduleAction: { scheduled.append($0) })
    notifier.handle(.incomingOffer(batch))
    await waitForDelivery(center)
    let request = try XCTUnwrap(center.added.last)
    let token = try XCTUnwrap(request.content.userInfo["anice.transfer.token"] as? String)
    let category = try XCTUnwrap(MacTransferNotifier.notificationCategories().first {
      $0.identifier == MacTransferNotifier.Category.offer
    })
    try exportNotificationReview(request, category: category, name: "transfer-offer")
    for _ in 0..<3 {
      notifier.handleAction(MacTransferNotifier.Action.decline, identifier: request.identifier,
        category: request.content.categoryIdentifier, sourceToken: token)
    }
    XCTAssertEqual(scheduled.count, 1)
    let successor = makeBatch(count: 2)
    model.state = .incomingOffer(batch: successor)
    await scheduled[0]()
    XCTAssertEqual(model.pendingOffer?.id, successor.id)
    XCTAssertFalse(channel.sentData.contains { (try? TransferMessage.decode($0)?.kind) == 4 })
  }

  func testOfferReviewDismissalAndWrongCategoryNeverApproveAFileTransfer() async throws {
    let model = MacTransferModel()
    model.notificationPreferences.enabled = true
    let batch = makeBatch(count: 1)
    model.state = .incomingOffer(batch: batch)
    let center = SpyNotificationCenter()
    var opens = 0
    let notifier = MacTransferNotifier(model: model, openMainWindow: { opens += 1 }, center: center,
      applicationIsActive: { false })
    notifier.handle(.incomingOffer(batch))
    await waitForDelivery(center)
    let request = try XCTUnwrap(center.added.last)
    let token = try XCTUnwrap(request.content.userInfo["anice.transfer.token"] as? String)
    notifier.handleAction(MacTransferNotifier.Action.accept, identifier: request.identifier,
      category: MacTransferNotifier.Category.result, sourceToken: token)
    XCTAssertEqual(model.pendingOffer?.id, batch.id)
    notifier.handleAction(MacTransferNotifier.Action.choose, identifier: request.identifier,
      category: request.content.categoryIdentifier, sourceToken: token)
    notifier.handleAction(MacTransferNotifier.Action.choose, identifier: request.identifier,
      category: request.content.categoryIdentifier, sourceToken: token)
    XCTAssertEqual(opens, 1)
    XCTAssertEqual(model.pendingOffer?.id, batch.id)
    notifier.handle(.incomingOffer(batch))
    for _ in 0..<20 { await Task.yield() }
    let replacement = try XCTUnwrap(center.added.last)
    notifier.handleAction(UNNotificationDismissActionIdentifier, identifier: replacement.identifier,
      category: replacement.content.categoryIdentifier, sourceToken: replacement.content.userInfo["anice.transfer.token"] as? String)
    XCTAssertEqual(model.pendingOffer?.id, batch.id)
  }

  func testLateNativeAddAndStartupCleanupCannotReviveARetiredOffer() async throws {
    let model = MacTransferModel()
    model.notificationPreferences.enabled = true
    let first = makeBatch(count: 1)
    model.state = .incomingOffer(batch: first)
    let center = SpyNotificationCenter()
    center.holdAdd = true
    center.pendingIdentifiers = ["transfer-offer-old", "transfer-paused-legacy", "anice-sms-keep"]
    center.deliveredIdentifiers = ["transfer-received-old", "find-device-keep"]
    var scheduled: [@MainActor () async -> Void] = []
    let notifier = MacTransferNotifier(model: model, openMainWindow: {}, center: center,
      applicationIsActive: { false }, scheduleAction: { scheduled.append($0) })
    notifier.handle(.incomingOffer(first))
    await waitForDelivery(center)
    let request = try XCTUnwrap(center.added.last)
    XCTAssertTrue(center.removedPending.contains("transfer-offer-old"))
    XCTAssertTrue(center.removedPending.contains("transfer-paused-legacy"))
    XCTAssertFalse(center.removedPending.contains("anice-sms-keep"))
    XCTAssertFalse(center.removedDelivered.contains("find-device-keep"))
    model.state = .idle
    center.pendingAdds[0](nil)
    for _ in 0..<20 { await Task.yield() }
    XCTAssertTrue(center.removedDelivered.contains(request.identifier))
    let staleToken = request.content.userInfo["anice.transfer.token"] as? String
    notifier.handleAction(MacTransferNotifier.Action.accept, identifier: request.identifier,
      category: request.content.categoryIdentifier, sourceToken: staleToken)
    XCTAssertTrue(scheduled.isEmpty)
  }

  func testCurrentDeclineExecutesOnceAndNativeReviewLabelMatchesItsAction() async throws {
    let model = MacTransferModel()
    let channel = MockSecuredChannel()
    model.activeChannel = channel
    model.notificationPreferences.enabled = true
    let batch = makeBatch(count: 1)
    model.state = .incomingOffer(batch: batch)
    let center = SpyNotificationCenter()
    var scheduled: [@MainActor () async -> Void] = []
    let notifier = MacTransferNotifier(model: model, openMainWindow: {}, center: center,
      applicationIsActive: { false }, scheduleAction: { scheduled.append($0) })
    notifier.handle(.incomingOffer(batch))
    await waitForDelivery(center)
    let request = try XCTUnwrap(center.added.last)
    notifier.handleAction(MacTransferNotifier.Action.decline, identifier: request.identifier,
      category: request.content.categoryIdentifier, sourceToken: request.content.userInfo["anice.transfer.token"] as? String)
    XCTAssertEqual(scheduled.count, 1)
    await scheduled[0]()
    XCTAssertNil(model.pendingOffer)
    XCTAssertEqual(model.state, .idle)
    let categories = MacTransferNotifier.notificationCategories()
    let offer = try XCTUnwrap(categories.first { $0.identifier == MacTransferNotifier.Category.offer })
    XCTAssertEqual(offer.actions.first { $0.identifier == MacTransferNotifier.Action.choose }?.title, "Review files")
    XCTAssertTrue(offer.options.contains(.customDismissAction))
  }

  func testFailedNativeDeliveryAllowsTheCurrentOfferToBeAnnouncedAgain() async throws {
    let model = MacTransferModel()
    let batch = makeBatch(count: 1)
    model.notificationPreferences.enabled = true
    model.state = .incomingOffer(batch: batch)
    let center = SpyNotificationCenter()
    center.holdAdd = true
    let notifier = MacTransferNotifier(model: model, openMainWindow: {}, center: center, applicationIsActive: { false })
    notifier.handle(.incomingOffer(batch))
    await waitForDelivery(center)
    let request = try XCTUnwrap(center.added.last)
    center.removedDelivered.removeAll()
    center.pendingAdds[0](CocoaError(.featureUnsupported))
    for _ in 0..<50 where !center.removedDelivered.contains(request.identifier) {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertTrue(center.removedDelivered.contains(request.identifier))
    center.holdAdd = false
    notifier.handle(.incomingOffer(batch))
    for _ in 0..<50 where center.added.count < 2 {
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(center.added.count, 2)
    XCTAssertEqual(model.pendingOffer?.id, batch.id)
  }

  func testFlaggedBatchUsesReviewCategoryAndRefusesAcceptAction() async throws {
    let model = MacTransferModel()
    let flagged = TransferBatch(
      id: UUID(),
      files: [
        TransferFile(id: UUID(), name: "notes.txt", size: 12, sha256: Data(repeating: 1, count: 32), localURL: nil),
        TransferFile(id: UUID(), name: "installer.dmg", size: 64, sha256: Data(repeating: 2, count: 32), localURL: nil),
      ],
      totalBytes: 76,
      peerName: "Pixel 9"
    )
    model.notificationPreferences.enabled = true
    model.state = .incomingOffer(batch: flagged)

    let categories = MacTransferNotifier.notificationCategories()
    let reviewCategory = try XCTUnwrap(categories.first { $0.identifier == MacTransferNotifier.Category.offerReview })
    XCTAssertEqual(
      reviewCategory.actions.map(\.identifier),
      [MacTransferNotifier.Action.choose, MacTransferNotifier.Action.decline]
    )

    let center = SpyNotificationCenter()
    var opened = 0
    var scheduled: [@MainActor () async -> Void] = []
    let notifier = MacTransferNotifier(
      model: model,
      openMainWindow: { opened += 1 },
      center: center,
      applicationIsActive: { false },
      scheduleAction: { scheduled.append($0) }
    )
    notifier.handle(.incomingOffer(flagged))
    await waitForDelivery(center)

    let request = try XCTUnwrap(center.added.last)
    XCTAssertEqual(request.content.categoryIdentifier, MacTransferNotifier.Category.offerReview)
    let token = request.content.userInfo["anice.transfer.token"] as? String

    notifier.handleAction(
      MacTransferNotifier.Action.accept,
      identifier: request.identifier,
      category: MacTransferNotifier.Category.offerReview,
      sourceToken: token
    )
    XCTAssertEqual(opened, 1)
    XCTAssertTrue(scheduled.isEmpty)
    XCTAssertEqual(model.pendingOffer?.id, flagged.id)
  }

  private func makeBatch(count: Int) -> TransferBatch {
    TransferBatch(
      id: UUID(),
      files: (0..<count).map { index in
        TransferFile(id: UUID(), name: "file\(index).bin", size: 1024,
          sha256: Data(repeating: UInt8(index), count: 32), localURL: nil)
      },
      totalBytes: Int64(count) * 1024,
      peerName: "Pixel 9"
    )
  }

  func testPrimaryPeerSelectionUsesConnectedPartitionAndPreservesOrder() {
    let idA = UUID().uuidString.lowercased()
    let idB = UUID().uuidString.lowercased()
    let idC = UUID().uuidString.lowercased()
    let keyA = P256.Signing.PrivateKey()
    let keyB = P256.Signing.PrivateKey()
    let keyC = P256.Signing.PrivateKey()
    let peerA = try! DeviceIdentity(deviceId: idA, deviceName: "Phone A", publicKey: keyA.publicKey.x963Representation)
    let peerB = try! DeviceIdentity(deviceId: idB, deviceName: "Phone B", publicKey: keyB.publicKey.x963Representation)
    let peerC = try! DeviceIdentity(deviceId: idC, deviceName: "Phone C", publicKey: keyC.publicKey.x963Representation)

    let recordA = PeerTrustRecord(peer: peerA, localFingerprint: "fp-a", method: .qr, pairedAt: Date(), transcriptHash: Data(), receipt: nil, active: true)
    let recordB = PeerTrustRecord(peer: peerB, localFingerprint: "fp-b", method: .qr, pairedAt: Date(), transcriptHash: Data(), receipt: nil, active: true)
    let recordC = PeerTrustRecord(peer: peerC, localFingerprint: "fp-c", method: .qr, pairedAt: Date(), transcriptHash: Data(), receipt: nil, active: true)

    let peers: [PeerTrustRecord] = [recordA, recordB, recordC]

    // Exercise the presentation path used by Devices and the companion instead of reimplementing
    // its partition locally.
    func displayed(_ connected: Set<String>) -> [String] {
      ConnectionPresentation.primaryPeers(peers) { connected.contains($0.peer.deviceId) }
        .map { $0.peer.deviceId }
    }

    XCTAssertEqual(displayed([idB]), [idB], "Only connected peers should appear while any peer is connected")
    XCTAssertEqual(displayed([idA, idC]), [idA, idC], "Connected peers must retain their stored order")
    XCTAssertEqual(displayed([idA, idB, idC]), [idA, idB, idC])
    XCTAssertEqual(displayed([]), [idA, idB, idC], "With no connection, all paired devices remain available")
  }
}

private final class SpyNotificationCenter: TransferNotificationCenter, @unchecked Sendable {
  var requestedAuthorization = false
  var authorizationGranted = true
  var holdAuthorization = false
  var pendingAuthorization: [@Sendable (Bool, Error?) -> Void] = []
  var added: [UNNotificationRequest] = []
  var removedDelivered: [String] = []
  var removedPending: [String] = []
  var pendingIdentifiers: [String] = []
  var deliveredIdentifiers: [String] = []
  var holdAdd = false
  var pendingAdds: [@Sendable (Error?) -> Void] = []

  func pendingIdentifiers(completionHandler: @escaping @Sendable ([String]) -> Void) { completionHandler(pendingIdentifiers) }
  func deliveredIdentifiers(completionHandler: @escaping @Sendable ([String]) -> Void) { completionHandler(deliveredIdentifiers) }

  func requestAuthorization(options: UNAuthorizationOptions, completionHandler: @escaping @Sendable (Bool, Error?) -> Void) {
    requestedAuthorization = true
    if holdAuthorization { pendingAuthorization.append(completionHandler) }
    else { completionHandler(authorizationGranted, nil) }
  }

  func resolveAuthorization(granted: Bool) {
    let pending = pendingAuthorization
    pendingAuthorization.removeAll()
    for completion in pending { completion(granted, nil) }
  }

  func add(_ request: UNNotificationRequest, withCompletionHandler completionHandler: (@Sendable (Error?) -> Void)?) {
    added.append(request)
    if holdAdd, let completionHandler { pendingAdds.append(completionHandler) }
    else { completionHandler?(nil) }
  }

  func removeDeliveredNotifications(withIdentifiers identifiers: [String]) {
    removedDelivered.append(contentsOf: identifiers)
  }

  func removePendingNotificationRequests(withIdentifiers identifiers: [String]) {
    removedPending.append(contentsOf: identifiers)
  }
}
