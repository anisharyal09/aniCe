// SPDX-License-Identifier: GPL-3.0-or-later
// Verifies transfer engine lifecycle, cumulative flow control and adversarial chunk handling.
import XCTest
import CryptoKit
import os
import AppKit
import SwiftUI
import UniformTypeIdentifiers
@testable import aniCe

@MainActor
final class MockSecuredChannel: SecuredChannel {
  let descriptor: ChannelDescriptor
  var sentData: [Data] = []
  var onSendData: ((Data) async throws -> Void)?

  init(instance: String = "test-token", transport: String = "lan", deviceName: String = "Pixel 9", maximumDataBytes: Int = 4000, peer: DeviceIdentity? = nil) {
    let key = P256.Signing.PrivateKey()
    let peer = peer ?? (try! DeviceIdentity(deviceId: UUID().uuidString.lowercased(), deviceName: deviceName, publicKey: key.publicKey.x963Representation))
    self.descriptor = ChannelDescriptor(instance: instance, transport: transport, peer: peer, maximumDataBytes: maximumDataBytes)
  }

  func sendData(_ bytes: Data) async throws {
    sentData.append(bytes)
    if let onSendData {
      try await onSendData(bytes)
    }
  }
}

@MainActor
final class TransferModelTests: XCTestCase {
  private var tempDir: URL!
  func testListeningCreditRecoversOnlyWithAdvancingHealthyAudioAndShrinksOnUnderrun() {
    var pacing = ListeningTransferPacing()
    for second in 0...8 {
      pacing.report(healthy: true, sequence: Int64(second + 1), underruns: 0, now: Double(second))
    }
    XCTAssertEqual(pacing.creditBytes, 393216)
    pacing.report(healthy: true, sequence: 10, underruns: 1, now: 9)
    XCTAssertEqual(pacing.creditBytes, 131072)
    for second in 10...45 {
      pacing.report(healthy: true, sequence: Int64(second + 1), underruns: 1, now: Double(second))
    }
    XCTAssertEqual(pacing.creditBytes, 1048576)
    pacing.report(healthy: true, sequence: 46, underruns: 1, now: 46)
    XCTAssertEqual(pacing.creditBytes, 131072, "Duplicate status cannot preserve an expanded window")
  }

  func testListeningPacingBoundsFutureLanRecordsButDoesNotPretendExistingBytesDrained() {
    let model = MacTransferModel()
    model.activeChannel = MockSecuredChannel()
    model.peerMaxChunkBytes = 524288
    model.peerMaxWindow = 8
    model.sendingFile = TransferFile(id: UUID(), name: "fixture.bin", size: 1048576,
      sha256: Data(repeating: 0, count: 32), localURL: nil)
    model.sentBytes = 1048576
    model.acknowledgedBytes = 0
    model.setLowLatencyMediaActive(true, for: .audioSharing)
    XCTAssertEqual(model.senderChunkBytes, 65536)
    XCTAssertEqual(model.sendCreditBytes, 131072)
    XCTAssertFalse(model.lowLatencyBacklogReady)
    model.acknowledgedBytes = 1048576 - 131072
    XCTAssertTrue(model.lowLatencyBacklogReady)
    model.activeChannel = MockSecuredChannel(transport: "ble")
    XCTAssertEqual(model.senderChunkBytes, 524288)
    model.setLowLatencyMediaActive(false, for: .audioSharing)
    model.activeChannel = MockSecuredChannel()
    XCTAssertEqual(model.senderChunkBytes, 524288)
    XCTAssertEqual(model.sendCreditBytes, 4194304)
    model.invalidate()
  }

  func testEndingOneMediaOwnerKeepsTheOtherOwnersLanPacing() {
    let model = MacTransferModel()
    model.activeChannel = MockSecuredChannel()
    model.peerMaxChunkBytes = 524288
    model.peerMaxWindow = 8
    model.setLowLatencyMediaActive(true, for: .audioSharing)
    model.setLowLatencyMediaActive(true, for: .screenMirroring)
    XCTAssertEqual(model.senderChunkBytes, 65536)
    XCTAssertEqual(model.sendCreditBytes, 131072)
    model.setLowLatencyMediaActive(false, for: .screenMirroring)
    XCTAssertEqual(model.sendCreditBytes, 131072)
    model.setLowLatencyMediaActive(true, for: .screenMirroring)
    model.setLowLatencyMediaActive(false, for: .audioSharing)
    XCTAssertEqual(model.sendCreditBytes, 131072)
    model.setLowLatencyMediaActive(false, for: .screenMirroring)
    XCTAssertEqual(model.sendCreditBytes, 4194304)
  }

  func testMirroringPacingPreservesAudioAndNegotiatedTransferLimits() {
    let model = MacTransferModel()
    model.activeChannel = MockSecuredChannel()
    model.peerMaxChunkBytes = 524288
    model.peerMaxWindow = 8
    model.setLowLatencyMediaActive(true, for: .screenMirroring)
    XCTAssertEqual(model.senderChunkBytes, 65536)
    XCTAssertEqual(model.sendCreditBytes, 131072)
    XCTAssertEqual(model.mediaChunkSpacingNanoseconds, 20_000_000)

    model.peerMaxWindow = 1
    XCTAssertEqual(model.sendCreditBytes, 65536)
    model.peerMaxWindow = 8

    model.setLowLatencyMediaActive(true, for: .audioSharing)
    XCTAssertEqual(model.senderChunkBytes, 65536)
    XCTAssertEqual(model.sendCreditBytes, 131072)
    model.setLowLatencyMediaActive(false, for: .audioSharing)
    XCTAssertEqual(model.sendCreditBytes, 131072)

    model.activeChannel = MockSecuredChannel(transport: "ble")
    model.peerMaxChunkBytes = 3072
    model.peerMaxWindow = 4
    XCTAssertEqual(model.senderChunkBytes, 3072)
    XCTAssertEqual(model.sendCreditBytes, 12288)
    XCTAssertEqual(model.mediaChunkSpacingNanoseconds, 0)
  }

  func testTerminalTransferCountersCannotBlockNewListeningWithoutAnOwnedSender() {
    let model = MacTransferModel()
    model.activeChannel = MockSecuredChannel()
    model.sentBytes = 1048576
    model.acknowledgedBytes = 0
    model.sendingFile = TransferFile(id: UUID(), name: "fixture.bin", size: 1048576,
      sha256: Data(repeating: 0, count: 32), localURL: nil)
    XCTAssertFalse(model.lowLatencyBacklogReady)
    model.dismiss()
    model.activeChannel = MockSecuredChannel()
    XCTAssertNil(model.sendingFile)
    XCTAssertEqual(model.sentBytes, 1048576, "Do not falsify retained counter diagnostics")
    XCTAssertEqual(model.acknowledgedBytes, 0)
    XCTAssertTrue(model.lowLatencyBacklogReady, "Terminal counters do not own a live sender")
    model.sendingFile = TransferFile(id: UUID(), name: "next.bin", size: 1048576,
      sha256: Data(repeating: 0, count: 32), localURL: nil)
    XCTAssertFalse(model.lowLatencyBacklogReady, "A live sender still enforces the drain limit")
    model.dismiss()
  }

  func testSendConfirmationCentersAfterNativeLayout() throws {
    let screen = try XCTUnwrap(NSScreen.main)
    let alert = NSAlert()
    alert.messageText = "Send 1 file to Fixture phone?"
    alert.informativeText = "Review image.png"
    alert.addButton(withTitle: "Send files")
    alert.addButton(withTitle: "Cancel")
    presentTransferAlert(alert, on: screen)
    defer { alert.window.orderOut(nil) }
    XCTAssertEqual(alert.window.frame.midX, screen.visibleFrame.midX, accuracy: 1)
    XCTAssertEqual(alert.window.frame.midY, screen.visibleFrame.midY, accuracy: 1)
    XCTAssertGreaterThan(alert.window.frame.width, 100)
  }

  func testTransferControlsRenderAcrossStatesWidthsAndAppearances() async throws {
    let file = TransferFile(id: UUID(), name: "Review image.png", size: 1_048_576,
      sha256: Data(repeating: 0, count: 32), localURL: nil)
    let batch = TransferBatch(id: UUID(), files: [file], totalBytes: file.size, peerName: "Fixture phone")
    let states: [TransferState] = [
      .idle, .waitingForPeerApproval(batch: batch), .incomingOffer(batch: batch),
      .transferring(batch: batch, fileIndex: 1, fileName: file.name, fileBytes: 524_288,
        fileSize: file.size, totalBytes: 524_288, speedBps: 65_536),
      .paused(batch: batch, fileIndex: 1, fileName: file.name, fileBytes: 524_288,
        fileSize: file.size, totalBytes: 524_288, reason: "Connection lost", canResumeOverBle: true),
      .completed(batchId: batch.id, fileCount: 1, totalBytes: file.size),
      .rejected(batchId: batch.id, reason: 0), .failed(reason: "Connection unavailable"), .cancelled,
    ]
    let suite = "aniCe.transfer-presentation.\(UUID().uuidString)"
    let preferences = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { preferences.removePersistentDomain(forName: suite) }
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let folder = root.appendingPathComponent("build/ui-finalization/macos-renders")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for scheme: ColorScheme in [.light, .dark] {
      for width in [350.0, 720.0] {
        for scale in [0.8, 1.2] {
          preferences.set(scale, forKey: "ui.fontScale")
          let model = MacTransferModel(
            notificationPreferences: TransferNotificationPreferences(storage: nil),
            autoReceivePreferences: TransferAutoReceivePreferences(storage: nil),
            receiveDestinationPreferences: TransferReceiveDestinationPreferences(storage: nil))
          defer { model.dismiss() }
          model.peerConnected = true; model.peerCompatible = true
          for (index, state) in states.enumerated() {
            model.state = state
            model.receiving = index % 2 == 0
            let view = TransferView(model: model, overview: true, open: {})
              .defaultAppStorage(preferences).environment(\.colorScheme, scheme)
              .font(.system(size: 13 * scale)).padding(12).frame(width: width)
              .fixedSize(horizontal: false, vertical: true)
              .foregroundStyle(AniCePalette.primaryText(scheme))
              .background(AniCePalette.surface(scheme)).tint(AniCePalette.accent(scheme))
            let host = NSHostingView(rootView: view)
            host.frame.size = host.fittingSize
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.bounds.width, width, accuracy: 1)
            XCTAssertGreaterThan(host.bounds.height, 40)
            XCTAssertLessThan(host.bounds.height, 700)
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let bytes = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            XCTAssertGreaterThan(bytes.count, 1000)
            try bytes.write(to: folder.appendingPathComponent("transfer-\(scheme)-\(Int(width))-\(Int(scale * 100))-\(index).png"))
          }
        }
      }
    }
  }

  private func androidPeer(deviceId: String = UUID().uuidString.lowercased(), name: String = "Pixel 9") throws -> DeviceIdentity {
    let key = P256.Signing.PrivateKey()
    let macPeer = try DeviceIdentity(deviceId: deviceId, deviceName: name,
      publicKey: key.publicKey.x963Representation)
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(macPeer)) as? [String: Any])
    object["platform"] = "android"
    return try DeviceIdentity.decode(JSONSerialization.data(withJSONObject: object))
  }

  func testLanAcknowledgementsFitTheChunksActuallyReceived() {
    XCTAssertEqual(transferAckThreshold(maximumChunk: 262016, maximumWindow: 8, chunkBytes: 4096), 4096)
    XCTAssertEqual(transferAckThreshold(maximumChunk: 4096, maximumWindow: 8, chunkBytes: 4096), 8192)
    XCTAssertEqual(transferAckThreshold(maximumChunk: 262016, maximumWindow: 8, chunkBytes: 65536), 65536)
    XCTAssertEqual(transferAckThreshold(maximumChunk: 262016, maximumWindow: 8, chunkBytes: 131072), 131072)
    XCTAssertEqual(transferAckThreshold(maximumChunk: 131072, maximumWindow: 8, chunkBytes: 65536), 65536)
    XCTAssertEqual(transferAckThreshold(maximumChunk: 262016, maximumWindow: 8, chunkBytes: 262015), 262015)
    XCTAssertEqual(transferAckThreshold(maximumChunk: 65536, maximumWindow: 8, chunkBytes: 65536), 131072)
    XCTAssertEqual(transferAckThreshold(maximumChunk: 262016, maximumWindow: 8, chunkBytes: 262016), 524032)
    XCTAssertEqual(transferAckThreshold(maximumChunk: 5000, maximumWindow: 1, chunkBytes: 65536), 5000)
    XCTAssertEqual(transferAckThreshold(maximumChunk: 3072, maximumWindow: 4, chunkBytes: 4096), 6144)
    XCTAssertEqual(transferAckThreshold(maximumChunk: 3072, maximumWindow: 64, chunkBytes: 1), 24576)
  }

  func testReceiveDestinationBookmarkPersistsAndCanBeReset() throws {
    let suite = "aniCe.transfer-destination.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let folder = tempDir.appendingPathComponent("Received", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let preferences = TransferReceiveDestinationPreferences(storage: defaults)

    try preferences.save(folder: folder)
    XCTAssertTrue(preferences.hasCustomFolder)
    XCTAssertEqual(preferences.summary, "Received")
    XCTAssertEqual(try preferences.folderForReceive().standardizedFileURL, folder.standardizedFileURL)
    XCTAssertEqual(TransferReceiveDestinationPreferences(storage: defaults).summary, "Received")

    preferences.reset()
    XCTAssertFalse(preferences.hasCustomFolder)
    XCTAssertEqual(preferences.summary, "aniCe")
  }

  func testAutoReceiveConsentUsesTheFullTrustedIdentityAndCanBeCleared() throws {
    let suite = "aniCe.transfer-auto-receive.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = TransferAutoReceivePreferences(storage: defaults)
    let peer = try androidPeer()
    let replacementIdentity = try androidPeer(deviceId: peer.deviceId)

    XCTAssertTrue(preferences.enabled(for: peer))
    preferences.setEnabled(false, for: peer)
    XCTAssertFalse(TransferAutoReceivePreferences(storage: defaults).enabled(for: peer))
    XCTAssertTrue(preferences.enabled(for: replacementIdentity))

    preferences.prune([replacementIdentity])
    XCTAssertTrue(preferences.enabled(for: peer))
    preferences.setEnabled(false, for: replacementIdentity)
    preferences.clear()
    XCTAssertTrue(preferences.enabled(for: replacementIdentity))
  }

  func testConsentedAndroidOfferIsAcceptedToTheCapturedDestination() async throws {
    let suite = "aniCe.transfer-auto-receive-flow.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let peer = try androidPeer()
    let consent = TransferAutoReceivePreferences(storage: defaults)
    consent.setEnabled(true, for: peer)
    let destinations = TransferReceiveDestinationPreferences(storage: defaults)
    try destinations.save(folder: tempDir)
    let owner = MacTransferModel(autoReceivePreferences: consent, receiveDestinationPreferences: destinations)
    let channel = MockSecuredChannel(peer: peer)
    owner.available(channel)
    defer { owner.dismiss() }
    _ = await owner.handle(try TransferMessage.capability().encode(), on: channel.descriptor)

    try await offer(owner, channel, size: 1)
    for _ in 0..<200 {
      if channel.sentData.compactMap({ try? TransferMessage.decode($0) }).contains(where: { $0.kind == 3 }) { break }
      try await Task.sleep(for: .milliseconds(5))
    }

    XCTAssertTrue(channel.sentData.compactMap { try? TransferMessage.decode($0) }.contains { $0.kind == 3 })
    guard case .transferring = owner.state else { return XCTFail("Consented offer did not start receiving") }
    XCTAssertEqual(owner.destinationFolder?.standardizedFileURL, tempDir.standardizedFileURL)
  }

  func testExecutableAndInstallerFilesBypassAutoReceiveAndEmitOfferEvent() async throws {
    let suite = "aniCe.transfer-auto-receive-guard.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let peer = try androidPeer()
    let consent = TransferAutoReceivePreferences(storage: defaults)
    consent.setEnabled(true, for: peer)
    let destinations = TransferReceiveDestinationPreferences(storage: defaults)
    try destinations.save(folder: tempDir)
    let owner = MacTransferModel(autoReceivePreferences: consent, receiveDestinationPreferences: destinations)
    let channel = MockSecuredChannel(peer: peer)
    var events: [TransferEvent] = []
    owner.onEvent = { events.append($0) }
    owner.available(channel)
    defer { owner.dismiss() }
    _ = await owner.handle(try TransferMessage.capability().encode(), on: channel.descriptor)

    XCTAssertFalse(TransferBatch.requiresManualConfirmation(fileName: "photo.jpg"))
    XCTAssertFalse(TransferBatch.requiresManualConfirmation(fileName: "archive.zip"))
    XCTAssertFalse(TransferBatch.requiresManualConfirmation(fileName: "README"))
    for name in [".env", ".zshrc", ".gitconfig", "app.dmg", "pkg.pkg", "tool.app", "setup.exe", "UPPER.APK", "script.sh. "] {
      XCTAssertTrue(TransferBatch.requiresManualConfirmation(fileName: name), "Expected guard for \(name)")
    }

    // Pre-capability offer must not auto-receive even when auto-receive is enabled for the peer.
    let preCapOwner = MacTransferModel(
      autoReceivePreferences: TransferAutoReceivePreferences(storage: defaults),
      receiveDestinationPreferences: TransferReceiveDestinationPreferences(storage: defaults)
    )
    preCapOwner.autoReceivePreferences.setEnabled(true, for: channel.descriptor.peer)
    preCapOwner.available(channel)
    let preCapOffer = TransferMessage.offer(
      batch: UUID().uuidString.lowercased(), sliceIndex: 0, totalSlices: 1, totalFiles: 1, totalBytes: 1,
      files: [SessionCBOR.array([.text(UUID().uuidString.lowercased()), .text("photo.jpg"), .integer(1), .bytes(Data(repeating: 3, count: 32))])]
    )
    _ = await preCapOwner.handle(try preCapOffer.encode(), on: channel.descriptor)
    if case .incomingOffer = preCapOwner.state {
      XCTAssertNil(preCapOwner.pendingAutomaticReceive)
    } else {
      XCTFail("Expected IncomingOffer before capability")
    }
    preCapOwner.dismiss()

    let batchId = UUID().uuidString.lowercased()
    let offerMsg = TransferMessage.offer(
      batch: batchId, sliceIndex: 0, totalSlices: 1, totalFiles: 2, totalBytes: 2,
      files: [
        SessionCBOR.array([.text(UUID().uuidString.lowercased()), .text("archive.zip"), .integer(1), .bytes(Data(repeating: 1, count: 32))]),
        SessionCBOR.array([.text(UUID().uuidString.lowercased()), .text("installer.dmg"), .integer(1), .bytes(Data(repeating: 2, count: 32))]),
      ]
    )
    _ = await owner.handle(try offerMsg.encode(), on: channel.descriptor)

    guard case .incomingOffer(let batch) = owner.state else {
      return XCTFail("Expected IncomingOffer when batch includes an executable/installer")
    }
    XCTAssertTrue(batch.requiresManualConfirmation)
    XCTAssertFalse(owner.hasSleepAssertion)
    XCTAssertFalse(channel.sentData.compactMap { try? TransferMessage.decode($0) }.contains { $0.kind == 3 })
    XCTAssertTrue(events.contains { if case .incomingOffer(let b) = $0 { b.idString == batchId } else { false } })

    // Pausing an offer during preparation releases any sleep assertion.
    owner.acquireSleepAssertion()
    XCTAssertTrue(owner.hasSleepAssertion)
    owner.pauseOffer(.incomingOffer(batch: batch), descriptor: channel.descriptor)
    XCTAssertFalse(owner.hasSleepAssertion)
    owner.cancelTransfer()
  }

  func testAnIncomingOfferCannotBeAcceptedOrDeclinedTwiceWhilePreparing() async throws {
    let entered = expectation(description: "Receive capacity check entered")
    let (permission, release) = AsyncStream<Void>.makeStream()
    let capacityChecks = OSAllocatedUnfairLock(initialState: 0)
    let owner = MacTransferModel(checkReceiveCapacity: { _, _ in
      let count = capacityChecks.withLock { $0 += 1; return $0 }
      guard count == 1 else { return }
      entered.fulfill()
      var iterator = permission.makeAsyncIterator()
      _ = await iterator.next()
    })
    defer { release.finish(); owner.dismiss() }
    let channel = MockSecuredChannel()
    owner.available(channel)
    try await offer(owner, channel, size: 1)
    let batch = try XCTUnwrap(owner.pendingOffer)
    let first = Task { await owner.acceptIncomingOffer(destination: tempDir) }
    await fulfillment(of: [entered], timeout: 2)
    XCTAssertTrue(owner.receiveOfferBusy)

    await owner.acceptIncomingOffer(destination: tempDir)
    await owner.rejectIncomingOffer()
    XCTAssertEqual(owner.pendingOffer?.id, batch.id)
    XCTAssertEqual(capacityChecks.withLock { $0 }, 1)
    release.finish()
    await first.value

    let sent = try channel.sentData.compactMap { try TransferMessage.decode($0) }
    XCTAssertEqual(sent.filter { $0.kind == 3 }.count, 1)
    XCTAssertFalse(sent.contains { $0.kind == 4 })
    let partials = try FileManager.default.contentsOfDirectory(atPath: tempDir.path).filter { $0.hasSuffix(".part") }
    XCTAssertEqual(partials.count, 1)
    XCTAssertFalse(owner.receiveOfferBusy)
  }

  func testOlderCheckpointWithoutDestinationBackendStillDecodes() async throws {
    let (saved, _, _, _) = try await checkpointFixture()
    let encoded = try JSONEncoder().encode(saved)
    var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    object.removeValue(forKey: "destinationBackend")
    let legacy = try JSONSerialization.data(withJSONObject: object)
    let decoded = try JSONDecoder().decode(TransferCheckpoint.self, from: legacy)
    XCTAssertNil(decoded.destinationBackend)
  }

  func testDelayedLanRetriesAfterFiveSecondsAndDrainsBeforeReprobe() {
    var window = TransferSendWindow(maximumChunk: 262016, maximumWindow: 8, lan: true, started: 0)
    window.beginSubmission(0)
    window.acknowledged(0.101, fullyConfirmed: true); window.advance()
    for now in 1...4 {
      window.acknowledged(Double(now), fullyConfirmed: false); window.advance()
      XCTAssertEqual(window.creditBytes, 131072, "A delayed path must keep its existing pipeline")
    }
    window.acknowledged(5, fullyConfirmed: false); window.advance()
    XCTAssertEqual(window.creditBytes, 65536, "The retry timer drains even when ACK gaps are slow")
    for now in 6...30 {
      window.acknowledged(Double(now), fullyConfirmed: false); window.advance()
      XCTAssertEqual(window.creditBytes, 65536, "Drain keeps one chunk in flight until confirmed")
    }
    for millis in [30050, 30100, 30300] + Array(stride(from: 30350, through: 31200, by: 50)) {
      window.acknowledged(Double(millis) / 1000, fullyConfirmed: false); window.advance()
      XCTAssertEqual(window.creditBytes, 65536, "Slow ACKs do not restore the larger fallback budget")
    }
    window.acknowledged(31.3, fullyConfirmed: false); window.advance()
    XCTAssertEqual(window.creditBytes, 65536)
    window.acknowledged(31.55, fullyConfirmed: true); window.advance()
    XCTAssertEqual(window.creditBytes, 4096, "A slow drain completion must not strand the one-chunk budget")
    window.beginSubmission(31.6)
    window.acknowledged(31.7, fullyConfirmed: true); window.advance()
    XCTAssertEqual(window.creditBytes, 2096128)
  }

  func testConstrainedSourceIdleCannotQualifyRecovery() {
    var window = TransferSendWindow(maximumChunk: 262016, maximumWindow: 8, lan: true, started: 0)
    window.beginSubmission(0)
    for now in [0.101, 0.15, 0.2] { window.acknowledged(now, fullyConfirmed: true); window.advance() }
    window.beginSubmission(10, windowEmpty: true)
    window.acknowledged(10.05, fullyConfirmed: true); window.advance()
    XCTAssertEqual(window.creditBytes, 131072, "Source idle is not sustained ACK progress")
  }

  func testDelayedLanAmortizesValidationWithoutExceedingPeerCredit() {
    for latency in [0.101, 0.6, 1.5] {
      let chunkLimits: [Int64] = [3072, 4096, 5000, 65535, 65536, 131071, 131072, 131073, 262016]
      XCTAssertGreaterThanOrEqual(chunkLimits.count, 9)
      for maximumChunk in chunkLimits {
        for maximumWindow: Int64 in [1, 2, 8] {
          var window = TransferSendWindow(maximumChunk: maximumChunk, maximumWindow: maximumWindow, lan: true, started: 0)
          window.beginSubmission(0)
          window.acknowledged(latency, fullyConfirmed: true); window.advance()
          let expectedChunk = min(maximumChunk, 65536)
          XCTAssertEqual(window.chunkBytes, expectedChunk)
          XCTAssertEqual(window.creditBytes, expectedChunk * (maximumChunk > 4096 ? min(maximumWindow, 2) : maximumWindow))
          XCTAssertLessThanOrEqual(window.creditBytes, maximumChunk * maximumWindow)
        }
      }
    }
  }

  func testLanProbeExcludesSourcePreparationButCountsTheWholeSubmission() {
    for latency in [0.1, 0.101] {
      var window = TransferSendWindow(maximumChunk: 262016, maximumWindow: 8, lan: true, started: 0)
      window.beginSubmission(3)
      window.beginSubmission(3.09)
      window.acknowledged(3 + latency, fullyConfirmed: true); window.advance()
      XCTAssertEqual(window.chunkBytes, latency == 0.1 ? 262016 : 65536)
    }
    var fast = TransferSendWindow(maximumChunk: 262016, maximumWindow: 8, lan: true, started: 0)
    fast.beginSubmission(0)
    fast.acknowledged(0.05, fullyConfirmed: true); fast.advance()
    fast.beginSubmission(5, windowEmpty: true)
    fast.acknowledged(5.05, fullyConfirmed: true); fast.advance()
    XCTAssertEqual(fast.chunkBytes, 262016, "Source idle time with no outstanding bytes cannot mark LAN slow")
    fast.beginSubmission(6, windowEmpty: false)
    fast.acknowledged(6.051, fullyConfirmed: false); fast.advance()
    XCTAssertEqual(fast.chunkBytes, 65536, "An outstanding-data stall must still shrink the window")
    var resumed = TransferSendWindow(maximumChunk: 262016, maximumWindow: 8, lan: true, started: 0)
    resumed.beginSubmission(3)
    resumed.acknowledged(3.101, fullyConfirmed: true); resumed.advance()
    resumed.acknowledged(7.999, fullyConfirmed: true); resumed.advance()
    XCTAssertEqual(resumed.creditBytes, 131072, "Recovery interval starts at actual probe submission")
    resumed.acknowledged(8, fullyConfirmed: true); resumed.advance()
    XCTAssertEqual(resumed.creditBytes, 4096)
    resumed.beginSubmission(8.01)
    resumed.acknowledged(8.06, fullyConfirmed: true); resumed.advance()
    XCTAssertEqual(resumed.chunkBytes, 262016, "A fresh timely probe restores negotiated chunks")
  }

  func testReceiverResumeRunsInTheChunkConsumerBeforeLaterOldChannelData() async throws {
    let owner = MacTransferModel(), ble = MockSecuredChannel(instance: "old", transport: "ble")
    let lan = MockSecuredChannel(instance: "new", peer: ble.descriptor.peer)
    defer { owner.dismiss() }
    owner.available(ble)
    _ = await owner.handle(try TransferMessage.capability().encode(), on: ble.descriptor)
    try await offer(owner, ble, size: 3)
    let batch = try XCTUnwrap(owner.pendingOffer)
    await owner.acceptIncomingOffer(destination: tempDir)
    owner.available(lan)
    _ = await owner.handle(try TransferMessage.capability().encode(), on: lan.descriptor)
    let resume = try TransferMessage.resume(batch: batch.idString, file: batch.files[0].idString,
      offset: 0, prefixHash: Data(SHA256.hash(data: Data()))).encode()
    let admitted = await owner.ingest(resume, on: lan.descriptor)
    XCTAssertEqual(admitted, .queued)
    _ = await owner.ingest(try TransferMessage.chunk(batch: batch.idString, file: batch.files[0].idString,
      offset: 0, data: Data([1])).encode(), on: ble.descriptor)
    await owner.drain(lan.descriptor)
    let status = try XCTUnwrap(statuses(lan).last)
    XCTAssertEqual(status.number(2), 0); XCTAssertEqual(status.number(3), 0)
    _ = await owner.ingest(try TransferMessage.chunk(batch: batch.idString, file: batch.files[0].idString,
      offset: 0, data: Data(repeating: 0, count: 3)).encode(), on: lan.descriptor)
    await owner.drain(lan.descriptor)
    for _ in 0..<200 {
      if case .completed = owner.state { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    guard case .completed = owner.state else { return XCTFail("Rebound transfer did not complete") }
    XCTAssertEqual(try Data(contentsOf: tempDir.appendingPathComponent("empty.bin")), Data(repeating: 0, count: 3))
  }

  func testCancelledResumeReleasesItsSuspendedOwner() async throws {
    let cases = [false, true]
    XCTAssertEqual(cases.count, 2)
    for blockedSubmission in cases {
      var owner: MacTransferModel? = MacTransferModel()
      weak var released = owner
      let lan = MockSecuredChannel(instance: "lan")
      let ble = MockSecuredChannel(instance: "ble", transport: "ble", peer: lan.descriptor.peer)
      defer { owner?.dismiss(); ble.onSendData = nil }
      for channel in [lan, ble] {
        owner!.available(channel)
        _ = await owner!.handle(try TransferMessage.capability().encode(), on: channel.descriptor)
      }
      try await offer(owner!, lan, size: 3)
      await owner!.acceptIncomingOffer(destination: tempDir)
      owner!.retired(lan.descriptor)
      let requested = expectation(description: "Resume waits for peer status")
      ble.onSendData = { bytes in
        if try TransferMessage.decode(bytes)?.kind == 10 {
          requested.fulfill()
          if blockedSubmission { try await Task.sleep(for: .seconds(30)) }
        }
      }
      owner!.resumeOverBluetooth()
      await fulfillment(of: [requested], timeout: 2)
      owner!.cancelTransfer(local: false)
      owner = nil
      for _ in 0..<200 {
        if released == nil { break }
        try await Task.sleep(for: .milliseconds(5))
      }
      XCTAssertNil(released, "Cancellation left a resume continuation retaining the model")
    }
  }

  func testCancelledSourceCloseCannotStealReplacementConfirmation() async throws {
    let entered = expectation(description: "Old source close held")
    let replacementClosed = expectation(description: "Replacement source closed")
    let oldCloseReturned = expectation(description: "Old source close released")
    let release = DispatchSemaphore(value: 0)
    let calls = OSAllocatedUnfairLock(initialState: 0)
    let owner = MacTransferModel(closeSource: { handle in
      try handle.close()
      let first = calls.withLock { value in value += 1; return value == 1 }
      if first {
        entered.fulfill()
        XCTAssertEqual(release.wait(timeout: .now() + 5), .success, "Old source close was not released")
        oldCloseReturned.fulfill()
      } else { replacementClosed.fulfill() }
    })
    let channel = MockSecuredChannel()
    defer { release.signal(); channel.onSendData = nil; owner.dismiss() }
    owner.available(channel)
    _ = await owner.handle(try TransferMessage.capability().encode(), on: channel.descriptor)
    let source = tempDir.appendingPathComponent("source.bin")
    try Data([1, 2, 3]).write(to: source)
    channel.onSendData = { bytes in
      guard let chunk = try TransferMessage.decode(bytes), chunk.kind == 5 else { return }
      _ = await owner.handle(try TransferMessage.ack(batch: chunk.string(0), file: chunk.string(1),
        written: chunk.number(2) + Int64(chunk.bytes(3).count)).encode(), on: channel.descriptor)
    }
    await owner.sendFiles(urls: [source])
    guard case .waitingForPeerApproval(let first) = owner.state else { return XCTFail("Missing first offer") }
    _ = await owner.handle(try TransferMessage.accept(batch: first.idString).encode(), on: channel.descriptor)
    await fulfillment(of: [entered], timeout: 2)
    owner.cancelTransfer(local: false)
    await owner.sendFiles(urls: [source])
    guard case .waitingForPeerApproval(let next) = owner.state else { return XCTFail("Missing replacement offer") }
    _ = await owner.handle(try TransferMessage.accept(batch: next.idString).encode(), on: channel.descriptor)
    await fulfillment(of: [replacementClosed], timeout: 2)
    for _ in 0..<20 { await Task.yield() }
    release.signal()
    await fulfillment(of: [oldCloseReturned], timeout: 2)
    for _ in 0..<20 { await Task.yield() }
    _ = await owner.handle(try TransferMessage.fileResult(batch: next.idString, file: next.files[0].idString,
      result: 0, hash: next.files[0].sha256).encode(), on: channel.descriptor)
    for _ in 0..<200 {
      if case .completed = owner.state { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    guard case .completed(let batch, _, _) = owner.state else { return XCTFail("Old close stole replacement completion") }
    XCTAssertEqual(batch, next.id)
  }

  func testReviewedRecipientChangeKeepsTheSelectionPinnedUntilThatPhoneReturns() async throws {
    let owner = MacTransferModel(), channel = MockSecuredChannel()
    owner.available(channel)
    let reviewedPeer = MockSecuredChannel().descriptor.peer
    let missingFile = tempDir.appendingPathComponent("must-not-be-read.bin")

    await owner.sendFiles(urls: [missingFile], reviewedPeer: reviewedPeer)

    XCTAssertEqual(owner.pendingRouteSelection?.recipient.deviceId, reviewedPeer.deviceId)
    XCTAssertEqual(owner.pendingRouteSelection?.recipient.fingerprint, reviewedPeer.fingerprint)
    XCTAssertTrue(owner.isBusy)
    XCTAssertTrue(channel.sentData.isEmpty)
    XCTAssertFalse(owner.preparing)
  }

  func testDropValidationAcceptsRegularFilesAndRejectsLinksDirectoriesAndOversize() throws {
    let file = tempDir.appendingPathComponent("drop.bin")
    try Data([1, 2, 3]).write(to: file)
    XCTAssertNoThrow(try TransferDropValidation.validate([file]))

    let directory = tempDir.appendingPathComponent("folder", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    XCTAssertThrowsError(try TransferDropValidation.validate([directory]))

    let link = tempDir.appendingPathComponent("link.bin")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    XCTAssertThrowsError(try TransferDropValidation.validate([link]))
    XCTAssertThrowsError(try TransferDropValidation.validate(Array(repeating: file, count: 129)))
  }

  func testDropValidationRejectsFilePromises() {
    XCTAssertTrue(TransferDropValidation.containsPromisedFile(NSFilePromiseReceiver.readableDraggedTypes))
    XCTAssertFalse(TransferDropValidation.containsPromisedFile([UTType.fileURL.identifier]))
  }

  func testEdgeDropDefaultsOnAtRightAndPersistsTheSelectedEdge() throws {
    let suite = "aniCe.edge-drop.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = EdgeDropPreferences(storage: defaults)

    XCTAssertTrue(preferences.enabled)
    XCTAssertEqual(preferences.edge, .right)
    preferences.setEnabled(true)
    preferences.setEdge(.top)

    let restored = EdgeDropPreferences(storage: defaults)
    XCTAssertTrue(restored.enabled)
    XCTAssertEqual(restored.edge, .top)
    restored.setEnabled(false)
    XCTAssertFalse(EdgeDropPreferences(storage: defaults).enabled)
  }

  func testEdgeDropRequiresFreshHeldFileDragAndRespectsDisplaySafeArea() {
    let frame = NSRect(x: -1200, y: 100, width: 1000, height: 800)
    let visible = NSRect(x: -1200, y: 128, width: 1000, height: 748)
    let right = NSPoint(x: frame.maxX - 10, y: frame.midY)
    func qualifies(_ point: NSPoint, edge: EdgeDropEdge, fresh: Bool = true, held: Bool = true) -> Bool {
      EdgeDropGeometry.qualifies(point: point, edge: edge, screenFrame: frame, visibleFrame: visible,
        hasFreshFileDrag: fresh, leftMouseDown: held)
    }

    XCTAssertTrue(qualifies(right, edge: .right))
    XCTAssertFalse(qualifies(right, edge: .right, fresh: false))
    XCTAssertFalse(qualifies(right, edge: .right, held: false))
    XCTAssertTrue(qualifies(NSPoint(x: frame.maxX - 40, y: frame.midY), edge: .right))
    XCTAssertFalse(qualifies(NSPoint(x: frame.maxX - 52, y: frame.midY), edge: .right))
    XCTAssertTrue(qualifies(NSPoint(x: frame.minX + 10, y: frame.midY), edge: .left))
    XCTAssertTrue(qualifies(NSPoint(x: frame.midX, y: visible.maxY - 10), edge: .top))
    XCTAssertFalse(qualifies(NSPoint(x: frame.midX, y: frame.maxY - 2), edge: .top))

    let rightShelf = EdgeDropGeometry.shelfFrame(edge: .right, point: right, screenFrame: frame, visibleFrame: visible)
    let leftShelf = EdgeDropGeometry.shelfFrame(edge: .left, point: right, screenFrame: frame, visibleFrame: visible)
    XCTAssertEqual(rightShelf.maxX, frame.maxX)
    XCTAssertEqual(leftShelf.minX, frame.minX)
    XCTAssertEqual(rightShelf.height, 152)

    let topShelf = EdgeDropGeometry.shelfFrame(edge: .top,
      point: NSPoint(x: frame.maxX - 4, y: visible.maxY - 10), screenFrame: frame, visibleFrame: visible)
    XCTAssertEqual(topShelf.maxY, visible.maxY)
    XCTAssertEqual(topShelf.maxX, visible.maxX)
    XCTAssertEqual(EdgeDropGeometry.offscreenFrame(from: topShelf, edge: .top).minY, topShelf.maxY)
  }

  func testDropReservationPinsFullPeerIdentityAndRejectsBusyOrChangedPeer() throws {
    let owner = MacTransferModel()
    let first = MockSecuredChannel(deviceName: "Same phone", peer: try androidPeer(name: "Same phone"))
    let second = MockSecuredChannel(deviceName: "Same phone", peer: try androidPeer(name: "Same phone"))
    owner.activeChannel = first
    owner.peerConnected = true
    owner.peerCompatible = true
    let recipient = TransferRecipient(peer: first.descriptor.peer)
    XCTAssertTrue(recipient.matches(first.descriptor.peer))
    XCTAssertFalse(recipient.matches(second.descriptor.peer))

    let reservation = try XCTUnwrap(owner.reserveDrop(for: recipient))
    XCTAssertTrue(owner.preparing)
    XCTAssertNil(owner.reserveDrop(for: recipient))
    XCTAssertTrue(owner.dropStatus?.contains("already in progress") == true)
    owner.failDrop(reservation: reservation, message: "Drop failed")
    XCTAssertFalse(owner.preparing)
    XCTAssertNil(owner.dropReservation)

    XCTAssertNil(owner.reserveDrop(for: TransferRecipient(peer: second.descriptor.peer)))
    XCTAssertTrue(owner.dropStatus?.contains("phone changed") == true)
  }

  func testCompletedDropSendEmitsItsReservationOnlyAfterVerification() async throws {
    let owner = MacTransferModel(), channel = MockSecuredChannel(peer: try androidPeer())
    owner.available(channel)
    _ = await owner.handle(try TransferMessage.capability().encode(), on: channel.descriptor)
    let recipient = TransferRecipient(peer: channel.descriptor.peer)
    let source = tempDir.appendingPathComponent("edge-drop.bin")
    try Data([1, 2, 3, 4]).write(to: source)
    let reservation = try XCTUnwrap(owner.reserveDrop(for: recipient))
    var events: [TransferEvent] = []
    owner.onEvent = { events.append($0) }
    defer { owner.dismiss() }

    await owner.sendFiles(urls: [source], recipient: recipient, transportPolicy: .preferAvailable,
      dropReservation: reservation, fileAccess: TransferFileAccessLease(urls: [source]))
    guard case .waitingForPeerApproval(let batch) = owner.state else {
      return XCTFail("Drop did not start an offer")
    }
    _ = await owner.handle(try TransferMessage.accept(batch: batch.idString, files: []).encode(),
      on: channel.descriptor)
    for _ in 0..<200 {
      if channel.sentData.compactMap({ try? TransferMessage.decode($0) }).contains(where: { $0.kind == 5 }) {
        break
      }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertTrue(events.isEmpty, "A drop cannot report success before the receiver verifies the file")
    _ = await owner.handle(try TransferMessage.fileResult(batch: batch.idString,
      file: batch.files[0].idString, result: 0, hash: batch.files[0].sha256).encode(),
      on: channel.descriptor)
    for _ in 0..<200 {
      if case .completed = owner.state { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    guard case .completed = owner.state else { return XCTFail("Drop did not complete") }
    XCTAssertEqual(events.count, 1)
    guard case .sentFromDrop(let sourceID, let verified) = events[0] else {
      return XCTFail("Expected one verified drop event")
    }
    XCTAssertEqual(sourceID, reservation)
    XCTAssertEqual(verified, batch)
    XCTAssertFalse(owner.receiving, "A send must never emit a receive-completion event")
  }

  func testEdgeDropFeedbackRequiresTheMatchingReservationAndCompletedState() throws {
    let suite = "aniCe.edge-drop-feedback.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = EdgeDropPreferences(storage: defaults)
    preferences.setEnabled(true)
    let owner = MacTransferModel()
    let controller = MacEdgeDropController(model: owner, preferences: preferences)
    let channel = MockSecuredChannel(peer: try androidPeer())
    owner.activeChannel = channel
    owner.peerConnected = true
    owner.peerCompatible = true
    let source = tempDir.appendingPathComponent("feedback.bin")
    try Data([9]).write(to: source)
    XCTAssertTrue(controller.finishDrop([source]))
    XCTAssertEqual(controller.acceptedDrop?.count, 1)
    XCTAssertEqual(controller.acceptedDrop?.peerName, channel.descriptor.peer.displayName)
    XCTAssertEqual(controller.shelfTitle, "Preparing 1 file for")
    XCTAssertEqual(controller.shelfSymbol, "arrow.triangle.2.circlepath")
    XCTAssertNil(controller.sentFeedback, "Accepting a drop is not transfer success")
    let reservation = try XCTUnwrap(controller.pendingDropID)
    owner.cancelTransfer(local: false)
    let batch = TransferBatch(id: UUID(), files: [
      TransferFile(id: UUID(), name: "feedback.bin", size: 1,
        sha256: Data(repeating: 0, count: 32), localURL: nil)
    ], totalBytes: 1, peerName: "Pixel 9")
    owner.dropSourceID = reservation
    owner.preparing = false
    owner.state = .waitingForPeerApproval(batch: batch)
    XCTAssertEqual(controller.shelfTitle, "Waiting for approval from")
    owner.state = .transferring(batch: batch, fileIndex: 0, fileName: "feedback.bin",
      fileBytes: 0, fileSize: 1, totalBytes: 0, speedBps: 0)
    XCTAssertEqual(controller.shelfTitle, "Sending 1 file to")
    XCTAssertEqual(controller.shelfSymbol, "paperplane")
    owner.state = .transferring(batch: batch, fileIndex: 0, fileName: "feedback.bin",
      fileBytes: 1, fileSize: 1, totalBytes: 1, speedBps: 0)
    XCTAssertEqual(controller.shelfTitle, "Verifying 1 file with")
    owner.dropSourceID = UUID()
    XCTAssertEqual(controller.acceptedDropPhase, .ended)
    owner.state = .cancelled

    controller.handle(.sentFromDrop(reservation: UUID(), batch: batch))
    XCTAssertNil(controller.sentFeedback, "A different drop cannot reuse an old result")
    controller.handle(.sentFromDrop(reservation: reservation, batch: batch))
    XCTAssertNil(controller.sentFeedback, "Success cannot appear before the completed state")

    owner.state = .completed(batchId: batch.id, fileCount: 1, totalBytes: 1)
    controller.handle(.sentFromDrop(reservation: reservation, batch: batch))
    XCTAssertEqual(controller.sentFeedback, batch)
    XCTAssertNil(controller.acceptedDrop)
    XCTAssertEqual(controller.shelfTitle, "Sent 1 file to")
    XCTAssertEqual(controller.shelfDetail, "Pixel 9")
    XCTAssertEqual(controller.shelfSymbol, "checkmark.circle")
    XCTAssertEqual(controller.edgeHint, "Edge Drop")
    XCTAssertEqual(controller.presentationSize, EdgeDropGeometry.feedbackSize)
  }

  func testEdgeDropRejectedOrBusySelectionCannotShowNewPreparation() throws {
    let owner = MacTransferModel()
    let controller = MacEdgeDropController(model: owner)
    XCTAssertFalse(controller.finishDrop([]))
    XCTAssertNil(controller.acceptedDrop)
    let channel = MockSecuredChannel(peer: try androidPeer())
    owner.activeChannel = channel
    owner.peerConnected = true
    owner.peerCompatible = true
    let reservation = try XCTUnwrap(owner.reserveDrop(for: TransferRecipient(peer: channel.descriptor.peer)))
    XCTAssertTrue(controller.finishDrop([tempDir.appendingPathComponent("busy.bin")]))
    XCTAssertNil(controller.acceptedDrop)
    XCTAssertNil(controller.pendingDropID)
    XCTAssertEqual(owner.dropReservation, reservation)
    owner.cancelTransfer(local: false)
  }

  func testCancelledDropReservationCannotSendAfterProviderLoadCompletes() async throws {
    let owner = MacTransferModel(), channel = MockSecuredChannel(peer: try androidPeer())
    owner.activeChannel = channel
    owner.peerConnected = true
    owner.peerCompatible = true
    let recipient = TransferRecipient(peer: channel.descriptor.peer)
    let reservation = try XCTUnwrap(owner.reserveDrop(for: recipient))
    let file = tempDir.appendingPathComponent("late-drop.bin")
    try Data([4, 5, 6]).write(to: file)

    owner.cancelTransfer(local: false)
    await owner.sendFiles(urls: [file], recipient: recipient, transportPolicy: .preferAvailable,
      dropReservation: reservation, fileAccess: TransferFileAccessLease(urls: [file]))

    XCTAssertTrue(channel.sentData.isEmpty)
    XCTAssertFalse(owner.preparing)
    XCTAssertNil(owner.dropReservation)
  }

  func testInvalidDropBatchReleasesItsReservation() async throws {
    let owner = MacTransferModel(), channel = MockSecuredChannel(peer: try androidPeer())
    owner.activeChannel = channel
    owner.peerConnected = true
    owner.peerCompatible = true
    let recipient = TransferRecipient(peer: channel.descriptor.peer)
    let reservation = try XCTUnwrap(owner.reserveDrop(for: recipient))
    let urls = Array(repeating: URL(fileURLWithPath: "/missing"), count: 129)

    await owner.sendFiles(urls: urls, recipient: recipient, transportPolicy: .preferAvailable,
      dropReservation: reservation)

    XCTAssertFalse(owner.preparing)
    XCTAssertNil(owner.dropReservation)
    XCTAssertTrue(owner.dropStatus?.contains("1 to 128 files") == true)
  }

  func testDropKeepsPinnedSelectionUntilBluetoothIsExplicitlyChosen() async throws {
    let owner = MacTransferModel()
    let peer = try androidPeer()
    let ble = MockSecuredChannel(instance: "drop-ble", transport: "ble", peer: peer)
    owner.available(ble)
    _ = await owner.handle(try TransferMessage.capability().encode(), on: ble.descriptor)
    let source = tempDir.appendingPathComponent("pending-route.txt")
    try Data("selection stays local until a route is ready".utf8).write(to: source)
    let recipient = TransferRecipient(peer: peer)
    let access = TransferFileAccessLease(urls: [source])
    var lanRequests = 0
    owner.onLanRequired = { lanRequests += 1; return false }
    defer { owner.dismiss() }

    await owner.sendFiles(urls: [source], recipient: recipient,
      transportPolicy: .preferLanWithChoice, fileAccess: access)

    XCTAssertEqual(lanRequests, 1)
    XCTAssertEqual(owner.pendingRouteSelection?.recipient, recipient)
    XCTAssertEqual(owner.pendingRouteSelection?.urls, [source])
    XCTAssertTrue(owner.dropFileAccess === access)
    XCTAssertTrue(owner.canSendPendingOverBluetooth)
    XCTAssertTrue(owner.isBusy)
    XCTAssertFalse(ble.sentData.contains { (try? TransferMessage.decode($0))?.kind == 2 },
      "The pending selection must not start over Bluetooth without a choice")

    await owner.sendPendingRouteOverBluetooth()

    guard case .waitingForPeerApproval = owner.state else { return XCTFail("Bluetooth choice did not start the offer") }
    XCTAssertNil(owner.pendingRouteSelection)
    XCTAssertTrue(owner.preferBluetoothForCurrentTransfer)
    XCTAssertEqual(lanRequests, 1, "Explicit Bluetooth must not request LAN again")
    XCTAssertTrue(ble.sentData.contains { (try? TransferMessage.decode($0))?.kind == 2 })
  }

  func testPendingDropCanRetryOrCancelAndReleasesItsSourceAccess() async throws {
    let owner = MacTransferModel()
    let peer = try androidPeer()
    let ble = MockSecuredChannel(instance: "retry-ble", transport: "ble", peer: peer)
    owner.available(ble)
    _ = await owner.handle(try TransferMessage.capability().encode(), on: ble.descriptor)
    let source = tempDir.appendingPathComponent("retry-route.txt")
    try Data([1, 2, 3]).write(to: source)
    let recipient = TransferRecipient(peer: peer)
    let access = TransferFileAccessLease(urls: [source])
    var lanRequests = 0
    owner.onLanRequired = { lanRequests += 1; return false }
    defer { owner.dismiss() }

    await owner.sendFiles(urls: [source], recipient: recipient,
      transportPolicy: .preferLanWithChoice, fileAccess: access)
    await owner.retryPendingRouteSelection()

    XCTAssertEqual(lanRequests, 2)
    XCTAssertNotNil(owner.pendingRouteSelection)
    XCTAssertEqual(owner.dropFileAccess === access, true)
    XCTAssertFalse(ble.sentData.contains { (try? TransferMessage.decode($0))?.kind == 2 })

    owner.cancelPendingRouteSelection()

    XCTAssertNil(owner.pendingRouteSelection)
    XCTAssertNil(owner.dropFileAccess)
    XCTAssertFalse(owner.isBusy)
    guard case .cancelled = owner.state else { return XCTFail("Cancel should leave a visible cancelled state") }
  }

  func testPendingDropSurvivesLinkLossWithoutRedirectingToAnotherPhone() async throws {
    let owner = MacTransferModel()
    let originalPeer = try androidPeer(name: "Shared name")
    let original = MockSecuredChannel(instance: "pending-original", transport: "ble", peer: originalPeer)
    owner.available(original)
    _ = await owner.handle(try TransferMessage.capability().encode(), on: original.descriptor)
    let source = tempDir.appendingPathComponent("pinned-route.txt")
    try Data([1]).write(to: source)
    let recipient = TransferRecipient(peer: originalPeer)
    owner.onLanRequired = { false }
    defer { owner.dismiss() }

    await owner.sendFiles(urls: [source], recipient: recipient, transportPolicy: .preferLanWithChoice)
    owner.retired(original.descriptor)
    let other = MockSecuredChannel(instance: "other-phone", transport: "ble", peer: try androidPeer(name: "Shared name"))
    owner.available(other)

    XCTAssertEqual(owner.pendingRouteSelection?.recipient, recipient)
    XCTAssertFalse(owner.canSendPendingOverBluetooth)
    XCTAssertNil(owner.activeChannel)
    XCTAssertFalse(owner.peerConnected)
    XCTAssertFalse(other.sentData.contains { (try? TransferMessage.decode($0))?.kind == 2 })

    owner.cancelPendingRouteSelection()
  }

  func testDropUsesAReadyLanChannelWithoutOfferingOverBluetooth() async throws {
    let owner = MacTransferModel()
    let peer = try androidPeer()
    let ble = MockSecuredChannel(instance: "preferred-ble", transport: "ble", peer: peer)
    let lan = MockSecuredChannel(instance: "preferred-lan", transport: "lan", peer: peer)
    owner.available(ble)
    _ = await owner.handle(try TransferMessage.capability().encode(), on: ble.descriptor)
    owner.available(lan)
    _ = await owner.handle(try TransferMessage.capability().encode(), on: lan.descriptor)
    let source = tempDir.appendingPathComponent("lan-route.txt")
    try Data([7, 8, 9]).write(to: source)
    let recipient = TransferRecipient(peer: peer)
    defer { owner.dismiss() }

    await owner.sendFiles(urls: [source], recipient: recipient, transportPolicy: .preferLanWithChoice)

    guard case .waitingForPeerApproval = owner.state else { return XCTFail("LAN route did not start the offer") }
    XCTAssertTrue(lan.sentData.contains { (try? TransferMessage.decode($0))?.kind == 2 })
    XCTAssertFalse(ble.sentData.contains { (try? TransferMessage.decode($0))?.kind == 2 })
    XCTAssertNil(owner.pendingRouteSelection)
  }

  func testPendingAckRetainsSmallProgressWhenItsTimerExpiresDuringSubmission() async throws {
    let owner = MacTransferModel(), channel = MockSecuredChannel(maximumDataBytes: 262144)
    let firstAck = expectation(description: "First ACK submission held")
    let nextAck = expectation(description: "Newer credit acknowledged after submission")
    var release: CheckedContinuation<Void, Never>?
    func acks() -> [TransferMessage] {
      channel.sentData.compactMap { try? TransferMessage.decode($0, maximumChunkBytes: 262016) }.filter { $0.kind == 6 }
    }
    owner.available(channel)
    _ = await owner.handle(try TransferMessage.capability(version: 2, maxChunkBytes: 8192, maxWindow: 8).encode(maximumChunkBytes: 262016), on: channel.descriptor)
    try await offer(owner, channel, size: 65536)
    guard case .incomingOffer(let batch) = owner.state else { return XCTFail("Missing offer") }
    channel.onSendData = { bytes in
      guard (try? TransferMessage.decode(bytes, maximumChunkBytes: 262016))?.kind == 6 else { return }
      if acks().count == 1 {
        await withCheckedContinuation { release = $0; firstAck.fulfill() }
      } else if acks().count == 2 { nextAck.fulfill() }
    }
    defer { release?.resume(); owner.dismiss(); channel.onSendData = nil }
    await owner.acceptIncomingOffer(destination: tempDir)
    for offset in [0, 8192] {
      _ = await owner.handle(try TransferMessage.chunk(batch: batch.idString, file: batch.files[0].idString,
        offset: Int64(offset), data: Data(repeating: 0, count: 8192)).encode(maximumChunkBytes: 262016), on: channel.descriptor)
      if offset == 0 { await fulfillment(of: [firstAck], timeout: 1) }
    }
    // Let the second chunk's timer expire while the first ACK is still being submitted.
    try await Task.sleep(for: .milliseconds(60))
    XCTAssertEqual(acks().count, 1)
    release?.resume(); release = nil
    await fulfillment(of: [nextAck], timeout: 1)
    XCTAssertEqual(acks().map { $0.number(2) }, [8192, 16384])
    try await Task.sleep(for: .milliseconds(60))
    XCTAssertEqual(acks().count, 2, "No ACK polling after credit is drained")
  }

  func testConstrainedLanRequalifiesOnlyWithADrainedWindowAndANewCompleteProbe() {
    var window = TransferSendWindow(maximumChunk: 262016, maximumWindow: 8, lan: true, started: 0)
    window.acknowledged(0.101, fullyConfirmed: true); window.advance()
    for millis in stride(from: 3800, through: 4900, by: 100) { window.acknowledged(Double(millis) / 1000, fullyConfirmed: true); window.advance() }
    XCTAssertEqual(window.creditBytes, 131072)
    window.acknowledged(5, fullyConfirmed: false)
    XCTAssertEqual(window.creditBytes, 131072, "The current source read retains its budget")
    window.advance()
    XCTAssertEqual(window.creditBytes, 65536, "Drain outstanding bytes before another probe")
    window.acknowledged(5, fullyConfirmed: true)
    XCTAssertEqual(window.creditBytes, 65536)
    window.advance()
    XCTAssertEqual(window.creditBytes, 4096)
    window.acknowledged(5.09, fullyConfirmed: false); window.advance()
    window.acknowledged(5.15, fullyConfirmed: true); window.advance()
    XCTAssertEqual(window.creditBytes, 131072, "Partial confirmation cannot disguise a slow probe")
    window.beginSubmission(10, windowEmpty: true)
    window.acknowledged(10.05, fullyConfirmed: true); window.advance()
    XCTAssertEqual(window.creditBytes, 131072, "Source idle resets the retry interval")
    window.beginSubmission(10.1, windowEmpty: true)
    window.acknowledged(15.1, fullyConfirmed: false); window.advance()
    XCTAssertEqual(window.creditBytes, 65536, "A slow active transfer still reaches its scheduled retry")
    window.acknowledged(15.15, fullyConfirmed: true); window.advance()
    XCTAssertEqual(window.creditBytes, 4096)
    window.beginSubmission(15.2)
    window.acknowledged(15.25, fullyConfirmed: true); window.advance()
    XCTAssertEqual(window.chunkBytes, 262016); XCTAssertEqual(window.creditBytes, 2096128)
  }

  func testLanSendWindowRequiresTimelyProgressAndAppliesChangesBetweenRecords() {
    for delay in [0.1, 0.101] {
      var window = TransferSendWindow(maximumChunk: 262016, maximumWindow: 8, lan: true, started: 0)
      XCTAssertEqual(window.chunkBytes, 4096); XCTAssertEqual(window.creditBytes, 4096)
      window.acknowledged(delay, fullyConfirmed: true)
      XCTAssertEqual(window.creditBytes, 4096, "An admitted read keeps its window")
      window.advance()
      XCTAssertEqual(window.chunkBytes, delay == 0.1 ? 262016 : 65536)
      XCTAssertEqual(window.creditBytes, delay == 0.1 ? 2096128 : 131072)
      window.acknowledged(delay + 1.001, fullyConfirmed: true); window.advance()
      XCTAssertEqual(window.chunkBytes, 65536); XCTAssertEqual(window.creditBytes, 131072)
      window.acknowledged(delay + 1.002, fullyConfirmed: true); window.advance()
      XCTAssertEqual(window.creditBytes, 131072, "Fast subsequent ACKs cannot oscillate the window")
    }
    var single = TransferSendWindow(maximumChunk: 5000, maximumWindow: 1, lan: true, started: 0)
    single.acknowledged(0.101, fullyConfirmed: true); single.advance()
    XCTAssertEqual(single.creditBytes, 5000)
    var ble = TransferSendWindow(maximumChunk: 3072, maximumWindow: 4, lan: false, started: 0)
    ble.acknowledged(5, fullyConfirmed: true); ble.advance()
    XCTAssertEqual(ble.chunkBytes, 3072); XCTAssertEqual(ble.creditBytes, 12288)
    var partial = TransferSendWindow(maximumChunk: 262016, maximumWindow: 8, lan: true, started: 0)
    partial.acknowledged(0.09, fullyConfirmed: false); partial.advance()
    XCTAssertEqual(partial.creditBytes, 4096)
    partial.acknowledged(0.15, fullyConfirmed: true); partial.advance()
    XCTAssertEqual(partial.creditBytes, 131072, "Partial ACK must not reset the probe's start time")
  }

  func testIngressBoundsIncludeActiveWriteAndCancellationRemovesWaiter() async throws {
    for (byteLimit, recordLimit) in [(4, 8), (100, 2)] {
      let descriptor = MockSecuredChannel().descriptor, epoch = UUID()
      var release: CheckedContinuation<Void, Never>?
      var consumed: [UInt8] = []
      let queue = TransferIngress { _, _, bytes in
        if bytes.first == 1 { await withCheckedContinuation { release = $0 } }
        consumed.append(bytes.first!)
      }
      func send(_ value: UInt8) async -> Bool {
        await queue.enqueue(Data([value, 0]), on: descriptor, epoch: epoch,
          byteLimit: byteLimit, recordLimit: recordLimit) { true }
      }
      let first = await send(1); XCTAssertTrue(first)
      for _ in 0..<1000 { if release != nil { break }; await Task.yield() }
      XCTAssertNotNil(release)
      let second = await send(2); XCTAssertTrue(second)
      var admitted = false
      let blocked = Task { admitted = await send(3) }
      let cancelled = Task { await send(4) }
      for _ in 0..<20 { await Task.yield() }
      XCTAssertFalse(admitted)
      cancelled.cancel()
      let cancelledAccepted = await cancelled.value; XCTAssertFalse(cancelledAccepted)
      release?.resume()
      await blocked.value
      XCTAssertTrue(admitted)
      let drained = await queue.drain(); XCTAssertTrue(drained)
      XCTAssertEqual(consumed, [1, 2, 3])
    }
  }

  func testIngressInvalidationRetainsActiveCapacityAndDrainIsBounded() async throws {
    let descriptor = MockSecuredChannel().descriptor, epoch = UUID()
    var release: CheckedContinuation<Void, Never>?
    var live = true, consumed: [UInt8] = []
    let queue = TransferIngress { _, _, bytes in
      if bytes.first == 1 { await withCheckedContinuation { release = $0 } }
      consumed.append(bytes.first!)
    }
    func send(_ value: UInt8) async -> Bool {
      await queue.enqueue(Data([value]), on: descriptor, epoch: epoch, byteLimit: 2, recordLimit: 2) { live }
    }
    let first = await send(1); XCTAssertTrue(first)
    for _ in 0..<1000 { if release != nil { break }; await Task.yield() }
    XCTAssertNotNil(release)
    let second = await send(2); XCTAssertTrue(second)
    let blocked = Task { await send(3) }
    for _ in 0..<20 { await Task.yield() }
    live = false; queue.invalidate(descriptor)
    let staleAccepted = await blocked.value; XCTAssertFalse(staleAccepted)
    let timedOut = await queue.drain(timeout: .milliseconds(5)); XCTAssertFalse(timedOut)
    release?.resume()
    let drained = await queue.drain(); XCTAssertTrue(drained)
    XCTAssertEqual(consumed, [1])
    live = true
    let fresh = await send(4); XCTAssertTrue(fresh)
    let freshDrained = await queue.drain(); XCTAssertTrue(freshDrained)
    XCTAssertEqual(consumed, [1, 4])
  }

  func testSuccessorEpochUsesAFreshConsumerAfterAnUninterruptibleWrite() async throws {
    let old = MockSecuredChannel(instance: "old").descriptor
    let fresh = MockSecuredChannel(instance: "fresh").descriptor
    var release: CheckedContinuation<Void, Never>?
    var consumed: [UInt8] = []
    let queue = TransferIngress { descriptor, _, bytes in
      if descriptor == old { await withCheckedContinuation { release = $0 } }
      else { XCTAssertFalse(Task.isCancelled, "Successor must not inherit cancellation") }
      consumed.append(bytes.first!)
    }
    let first = await queue.enqueue(Data([1]), on: old, epoch: UUID(), byteLimit: 2, recordLimit: 2) { true }
    XCTAssertTrue(first)
    for _ in 0..<1000 { if release != nil { break }; await Task.yield() }
    XCTAssertNotNil(release); queue.invalidate(old)
    let second = await queue.enqueue(Data([2]), on: fresh, epoch: UUID(), byteLimit: 2, recordLimit: 2) { true }
    XCTAssertTrue(second); release?.resume()
    let drained = await queue.drain(); XCTAssertTrue(drained)
    XCTAssertEqual(consumed, [1, 2])
  }

  func testDrainingAnotherChannelDoesNotWaitForOrCancelActiveStorage() async throws {
    let active = MockSecuredChannel(instance: "active").descriptor
    let other = MockSecuredChannel(instance: "other").descriptor
    var release: CheckedContinuation<Void, Never>?
    var completed = false
    let queue = TransferIngress { _, _, _ in
      await withCheckedContinuation { release = $0 }; completed = true
    }
    let accepted = await queue.enqueue(Data([1]), on: active, epoch: UUID(), byteLimit: 1, recordLimit: 1) { true }
    XCTAssertTrue(accepted)
    for _ in 0..<1000 { if release != nil { break }; await Task.yield() }
    XCTAssertNotNil(release)
    queue.invalidate(other)
    let otherDrained = await queue.drain(other, timeout: .milliseconds(5))
    XCTAssertTrue(otherDrained); XCTAssertFalse(completed)
    release?.resume()
    let activeDrained = await queue.drain(active); XCTAssertTrue(activeDrained); XCTAssertTrue(completed)
  }

  func testIngressUsesLocalReceiveCreditWithAsymmetricPeerCapability() async throws {
    let owner = MacTransferModel(), channel = MockSecuredChannel(maximumDataBytes: 262144)
    let dispatch = FeatureDispatch()
    dispatch.register(owner); dispatch.available(channel.descriptor) { try await channel.sendData($0) }
    defer { owner.dismiss() }
    _ = await owner.handle(try TransferMessage.capability(version: 3, maxChunkBytes: 1, maxWindow: 1).encode(maximumChunkBytes: 262016), on: channel.descriptor)
    let bytes = Data(repeating: 0, count: 131072), batch = UUID().uuidString.lowercased(), file = UUID().uuidString.lowercased()
    _ = await owner.handle(try TransferMessage.offer(batch: batch, sliceIndex: 0, totalSlices: 1, totalFiles: 1, totalBytes: Int64(bytes.count),
      files: [.array([.text(file), .text("asymmetric.bin"), .integer(Int64(bytes.count)), .bytes(Data(SHA256.hash(data: bytes)))])]).encode(), on: channel.descriptor)
    await owner.acceptIncomingOffer(destination: tempDir)
    let result = await dispatch.handle(try TransferMessage.chunk(batch: batch, file: file, offset: 0, data: bytes).encode(maximumChunkBytes: 262016), transport: "lan", instance: channel.descriptor.instance)
    XCTAssertEqual(result, .queued)
    await dispatch.drain("lan", instance: channel.descriptor.instance)
    XCTAssertEqual(try Data(contentsOf: tempDir.appendingPathComponent("asymmetric.bin")), bytes)
  }

  func testProductionIngressDrainsChunksBeforeCloseAndPreservesFileBytes() async throws {
    let owner = MacTransferModel(), channel = MockSecuredChannel()
    let dispatch = FeatureDispatch()
    dispatch.register(owner)
    dispatch.available(channel.descriptor) { try await channel.sendData($0) }
    defer { owner.dismiss() }
    _ = await dispatch.handle(try TransferMessage.capability().encode(), transport: "lan", instance: channel.descriptor.instance)
    let data = Data([1, 2, 3]), batch = UUID().uuidString.lowercased(), file = UUID().uuidString.lowercased()
    let offer = try TransferMessage.offer(batch: batch, sliceIndex: 0, totalSlices: 1, totalFiles: 1, totalBytes: 3,
      files: [.array([.text(file), .text("queued.bin"), .integer(3), .bytes(Data(SHA256.hash(data: data)))])]).encode()
    _ = await dispatch.handle(offer, transport: "lan", instance: channel.descriptor.instance)
    await owner.acceptIncomingOffer(destination: tempDir)
    for (offset, byte) in data.enumerated() {
      let result = await dispatch.handle(try TransferMessage.chunk(batch: batch, file: file, offset: Int64(offset), data: Data([byte])).encode(), transport: "lan", instance: channel.descriptor.instance)
      XCTAssertEqual(result, .queued)
    }
    await dispatch.drain("lan", instance: channel.descriptor.instance)
    XCTAssertEqual(try Data(contentsOf: tempDir.appendingPathComponent("queued.bin")), data)
  }


  func testCancelledDecodeCannotPresentAnOfferAndFreshDeliveryStillWorks() async throws {
    let owner = MacTransferModel(), channel = MockSecuredChannel()
    owner.available(channel)
    defer { owner.dismiss() }
    _ = await owner.handle(try TransferMessage.capability().encode(), on: channel.descriptor)
    let payload = try TransferMessage.offer(batch: UUID().uuidString.lowercased(), sliceIndex: 0,
      totalSlices: 1, totalFiles: 1, totalBytes: 0,
      files: [.array([.text(UUID().uuidString.lowercased()), .text("empty.txt"), .integer(0),
        .bytes(Data(SHA256.hash(data: Data())))])]).encode()
    let cancelled = Task { await owner.handle(payload, on: channel.descriptor) }
    cancelled.cancel()
    let result = await cancelled.value
    if case .discarded = result {} else { XCTFail("Cancelled decode reached feature handling") }
    XCTAssertNil(owner.pendingOffer)
    _ = await owner.handle(payload, on: channel.descriptor)
    XCTAssertNotNil(owner.pendingOffer)
    owner.retired(channel.descriptor)
    _ = await owner.handle(payload, on: channel.descriptor)
    XCTAssertNil(owner.pendingOffer, "Retired delivery must not recreate an offer")
  }

  func testLateConfirmationStaysPendingAndCapacityCallbacksDoNotSpin() async throws {
    let owner = MacTransferModel(pauseTimeout: .seconds(5), resumeTimeout: .milliseconds(25), confirmationTimeout: .milliseconds(25))
    let channel = MockSecuredChannel()
    owner.available(channel)
    defer { owner.dismiss() }
    _ = await owner.handle(try TransferMessage.capability().encode(), on: channel.descriptor)
    let source = tempDir.appendingPathComponent("late.bin")
    try Data(repeating: 0, count: 4).write(to: source)
    await owner.sendFiles(urls: [source])
    guard case .waitingForPeerApproval(let batch) = owner.state else { return XCTFail("Missing offer") }
    channel.onSendData = { bytes in
      if try TransferMessage.decode(bytes)?.kind == 10 {
        _ = await owner.handle(try TransferMessage.status(batch: batch.idString, file: batch.files[0].idString,
          bytesTransferred: 0, state: 3).encode(), on: channel.descriptor)
      }
    }
    _ = await owner.handle(try TransferMessage.accept(batch: batch.idString, files: []).encode(), on: channel.descriptor)
    func resumes() -> Int { channel.sentData.compactMap { try? TransferMessage.decode($0) }.filter { $0.kind == 10 }.count }
    for _ in 0..<200 {
      if case .paused = owner.state, resumes() > 0 { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    guard case .paused = owner.state else { return XCTFail("Late confirmation discarded the batch") }
    try await Task.sleep(for: .milliseconds(30))
    for _ in 0..<100 { owner.capacityAvailable(channel.descriptor) }
    XCTAssertEqual(resumes(), 1)
    XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
  }

  func testBleCreditLeavesRoomForControlsInTheEightMessageIngressQueue() async throws {
    let owner = MacTransferModel(), channel = MockSecuredChannel(transport: "ble")
    owner.available(channel)
    defer { owner.dismiss() }
    for _ in 0..<200 {
      if !channel.sentData.isEmpty { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    let advertised = try XCTUnwrap(channel.sentData.first)
    XCTAssertEqual(try TransferMessage.decode(advertised)?.number(2), 4)
    _ = await owner.handle(try TransferMessage.capability().encode(), on: channel.descriptor)
    let source = tempDir.appendingPathComponent("window.bin")
    try Data(repeating: 0, count: 20000).write(to: source)
    await owner.sendFiles(urls: [source])
    guard case .waitingForPeerApproval(let batch) = owner.state else { return XCTFail("Missing offer") }
    _ = await owner.handle(try TransferMessage.accept(batch: batch.idString, files: []).encode(), on: channel.descriptor)
    func chunks() -> [TransferMessage] { channel.sentData.compactMap { try? TransferMessage.decode($0) }.filter { $0.kind == 5 } }
    for _ in 0..<200 {
      if chunks().count >= 4 { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    try await Task.sleep(for: .milliseconds(30))
    XCTAssertEqual(chunks().count, 4)
    _ = await owner.handle(try TransferMessage.ack(batch: batch.idString, file: batch.files[0].idString, written: 12288).encode(), on: channel.descriptor)
    for _ in 0..<200 {
      if chunks().count >= 7 { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertEqual(chunks().count, 7)
    _ = await owner.handle(try TransferMessage.fileResult(batch: batch.idString, file: batch.files[0].idString,
      result: 0, hash: batch.files[0].sha256).encode(), on: channel.descriptor)
    for _ in 0..<200 {
      if case .completed = owner.state { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    guard case .completed = owner.state else { return XCTFail("Credited BLE transfer did not complete") }
  }

  private func checkpointFixture(receiving: Bool = true, stage: Int = 0, transport: String = "lan") async throws -> (TransferCheckpoint, IdentityService, MockSecuredChannel, URL) {
    let identity = IdentityService(storage: PairingMemoryIdentity(), deviceName: "Recovery Mac", tagPrefix: "checkpoint.test.")
    let local = try await identity.publicIdentity(), channel = MockSecuredChannel()
    let source = tempDir.appendingPathComponent("source.bin")
    try Data(repeating: 0, count: 4).write(to: source)
    let file = TransferFile(id: UUID(), name: "received.bin", size: 4,
      sha256: Data(SHA256.hash(data: Data(repeating: 0, count: 4))), localURL: receiving ? nil : source)
    let batch = TransferBatch(id: UUID(), files: [file], totalBytes: 4, peerName: "Phone")
    let part = tempDir.appendingPathComponent(".anice-\(batch.idString)-\(file.idString)-\(UUID().uuidString).part")
    try Data([0]).write(to: part)
    let saved = TransferCheckpoint(localFingerprint: local.fingerprint, peerId: channel.descriptor.peer.deviceId,
      peerFingerprint: channel.descriptor.peer.fingerprint, batch: batch, receiving: receiving, index: 0,
      offset: receiving ? 1 : 0, folder: receiving ? tempDir : nil, partial: receiving ? part : nil,
      transport: transport, expiresAt: Date().addingTimeInterval(60), stage: stage)
    return (saved, identity, channel, tempDir.appendingPathComponent("private/checkpoint-\(UUID().uuidString).json"))
  }

  func testStatusRepliesAreBoundToTheIssuingChannelEpochAndFile() async throws {
    let owner = MacTransferModel(resumeTimeout: .milliseconds(100))
    let lan = MockSecuredChannel()
    let ble = MockSecuredChannel(transport: "ble", peer: lan.descriptor.peer)
    let file = TransferFile(id: UUID(), name: "file.bin", size: 4, sha256: Data(repeating: 0, count: 32), localURL: nil)
    let batch = TransferBatch(id: UUID(), files: [file], totalBytes: 4, peerName: "Phone")
    owner.channels = ["lan": lan, "ble": ble]; owner.activeChannel = ble
    owner.currentBatch = batch
    owner.state = .transferring(batch: batch, fileIndex: 1, fileName: file.name, fileBytes: 0, fileSize: 4, totalBytes: 0, speedBps: 0)
    defer { owner.dismiss() }
    let request = try TransferMessage.resume(batch: batch.idString, file: file.idString, offset: 0, prefixHash: file.sha256).encode()
    let pending = Task { await owner.requestStatus(request, on: lan) }
    for _ in 0..<200 {
      if owner.statusRequest != nil { break }
      try await Task.sleep(for: .milliseconds(1))
    }
    XCTAssertNotNil(owner.statusRequest)
    let reply = TransferMessage.status(batch: batch.idString, file: file.idString, bytesTransferred: 2, state: 0)
    let wrongChannel = await owner.handle(try reply.encode(), on: ble.descriptor)
    XCTAssertEqual(wrongChannel, .discarded)
    for wrong in [
      TransferMessage.status(batch: UUID().uuidString.lowercased(), file: file.idString, bytesTransferred: 2, state: 0),
      TransferMessage.status(batch: batch.idString, file: UUID().uuidString.lowercased(), bytesTransferred: 2, state: 0),
      TransferMessage.status(batch: batch.idString, file: file.idString, bytesTransferred: 5, state: 0)
    ] {
      let result = await owner.handle(try wrong.encode(), on: lan.descriptor)
      XCTAssertEqual(result, .discarded)
    }
    XCTAssertNotNil(owner.statusWaiter)
    XCTAssertEqual(owner.sentBytes, 0)
    let accepted = await owner.handle(try reply.encode(), on: lan.descriptor)
    XCTAssertEqual(accepted, .handled)
    let answer = await pending.value
    XCTAssertEqual(answer, reply)
    XCTAssertEqual(owner.sentBytes, 2)
    XCTAssertNil(owner.statusRequest)
    let duplicate = await owner.handle(try reply.encode(), on: lan.descriptor)
    XCTAssertEqual(duplicate, .discarded)
  }

  func testReturningLanRequiresAFreshResumeBeforeStreamingOnTheNewRoute() async throws {
    let (saved, identity, peer, journal) = try await checkpointFixture(receiving: false, transport: "ble")
    try await TransferRecoveryStore(journal).save(saved)
    let owner = MacTransferModel(recoveryURL: journal, identity: identity)
    defer { owner.dismiss() }
    for _ in 0..<200 {
      if owner.recoveryReady { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    let ble = MockSecuredChannel(instance: "old-ble", transport: "ble", peer: peer.descriptor.peer)
    owner.available(ble)
    _ = await owner.handle(try TransferMessage.capability().encode(), on: ble.descriptor)
    for _ in 0..<200 {
      if owner.statusRequest?.channel == ble.descriptor { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertEqual(owner.statusRequest?.channel, ble.descriptor)
    let file = saved.batch.files[0]
    let lan = MockSecuredChannel(instance: "returning-lan", peer: peer.descriptor.peer)
    lan.onSendData = { bytes in
      let message = try XCTUnwrap(TransferMessage.decode(bytes))
      if message.kind == 10 {
        _ = await owner.handle(try TransferMessage.status(batch: saved.batch.idString, file: file.idString,
          bytesTransferred: 0, state: 0).encode(), on: lan.descriptor)
      }
      if message.kind == 5 {
        _ = await owner.handle(try TransferMessage.fileResult(batch: saved.batch.idString, file: file.idString,
          result: 0, hash: file.sha256).encode(), on: lan.descriptor)
      }
    }
    defer { lan.onSendData = nil }
    owner.available(lan)
    _ = await owner.handle(try TransferMessage.capability().encode(), on: lan.descriptor)
    XCTAssertEqual(owner.activeChannel?.descriptor, lan.descriptor)
    XCTAssertEqual(owner.statusRequest?.channel, ble.descriptor)
    _ = await owner.handle(try TransferMessage.status(batch: saved.batch.idString, file: file.idString,
      bytesTransferred: 0, state: 0).encode(), on: ble.descriptor)
    for _ in 0..<200 {
      if case .completed = owner.state { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    guard case .completed = owner.state else { return XCTFail("The returning LAN did not complete its own resume") }
    XCTAssertFalse(ble.sentData.compactMap { try? TransferMessage.decode($0) }.contains { $0.kind == 5 })
    let kinds = lan.sentData.compactMap { try? TransferMessage.decode($0)?.kind }
    let resume = try XCTUnwrap(kinds.firstIndex(of: 10))
    let chunk = try XCTUnwrap(kinds.firstIndex(of: 5))
    XCTAssertGreaterThan(chunk, resume)
  }

  func testStatusWaitersReleaseOnStandbyRetirementCancellationAndStaleEpochTimeout() async throws {
    let owner = MacTransferModel(resumeTimeout: .milliseconds(50))
    let lan = MockSecuredChannel()
    let ble = MockSecuredChannel(transport: "ble", peer: lan.descriptor.peer)
    owner.channels = ["lan": lan, "ble": ble]; owner.activeChannel = ble
    defer { owner.dismiss() }
    let request = try TransferMessage.resume(batch: UUID().uuidString.lowercased(), file: UUID().uuidString.lowercased(),
      offset: 0, prefixHash: Data(repeating: 0, count: 32)).encode()
    for mode in ["retire", "cancel", "epoch"] {
      let channel = mode == "retire" ? lan : ble
      let pending = Task { await owner.requestStatus(request, on: channel) }
      for _ in 0..<200 {
        if owner.statusRequest != nil { break }
        try await Task.sleep(for: .milliseconds(1))
      }
      XCTAssertNotNil(owner.statusRequest)
      if mode == "retire" { owner.retired(lan.descriptor) }
      else if mode == "cancel" { pending.cancel() }
      else { owner.epoch = UUID() }
      let result = await pending.value
      XCTAssertNil(result)
      XCTAssertNil(owner.statusWaiter); XCTAssertNil(owner.statusRequest)
      XCTAssertNil(owner.statusSubmissionTask); XCTAssertNil(owner.statusTimeoutTask)
    }
  }

  func testPublicationFailureRetainsCheckpointAcrossRetirementAndRestart() async throws {
    let (saved, identity, channel, journal) = try await checkpointFixture()
    try await TransferRecoveryStore(journal).save(saved)
    let owner = MacTransferModel(recoveryURL: journal, identity: identity)
    defer { owner.dismiss() }
    for _ in 0..<200 {
      if owner.recoveryReady { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertTrue(owner.recoveryReady)
    owner.channels["lan"] = channel; owner.activeChannel = channel
    let storage = try XCTUnwrap(owner.receiverStorage)
    try await storage.write(Data(repeating: 0, count: 3))
    owner.receiverWrittenBytes = 4; owner.receiverTotalTransferred = 4
    owner.state = .transferring(batch: saved.batch, fileIndex: 1, fileName: saved.batch.files[0].name,
      fileBytes: 4, fileSize: 4, totalBytes: 4, speedBps: 0)
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: tempDir.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tempDir.path) }
    await owner.finalizeReceiverFile(saved.batch)
    await owner.recoveryWrite?.value
    guard case .failed = owner.state else { return XCTFail("Publication denial was not reported") }
    let retained = try await TransferRecoveryStore(journal).load()
    XCTAssertEqual(retained?.stage, 4); XCTAssertEqual(retained?.offset, 4)
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(saved.partial)), Data(repeating: 0, count: 4))
    XCTAssertFalse(channel.sentData.compactMap { try? TransferMessage.decode($0) }.contains { $0.kind == 7 && $0.number(2) == 0 })
    owner.retired(channel.descriptor)
    let afterRetirement = try await TransferRecoveryStore(journal).load()
    XCTAssertEqual(afterRetirement?.stage, 4)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tempDir.path)
    let restored = MacTransferModel(recoveryURL: journal, identity: identity)
    defer { restored.dismiss() }
    for _ in 0..<200 {
      if restored.recoveryReady { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    guard case .paused = restored.state else { return XCTFail("Failed publication was not recoverable") }
    restored.channels["lan"] = channel; restored.activeChannel = channel
    _ = await restored.handle(try TransferMessage.resume(batch: saved.batch.idString, file: saved.batch.files[0].idString,
      offset: 4, prefixHash: saved.batch.files[0].sha256).encode(), on: channel.descriptor)
    for _ in 0..<200 {
      if case .completed = restored.state { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    guard case .completed = restored.state else { return XCTFail("Retained publication did not complete") }
    let target = tempDir.appendingPathComponent(saved.batch.files[0].name)
    XCTAssertEqual(try Data(contentsOf: target), Data(repeating: 0, count: 4))
    XCTAssertFalse(FileManager.default.fileExists(atPath: try XCTUnwrap(saved.partial).path))
  }

  func testCrashAfterPublicationReplaysAReceiptWithoutPublishingAnotherFile() async throws {
    var (saved, identity, channel, journal) = try await checkpointFixture()
    let part = try XCTUnwrap(saved.partial)
    try Data(repeating: 0, count: 4).write(to: part)
    let attributes = try FileManager.default.attributesOfItem(atPath: part.path)
    let device = try XCTUnwrap(attributes[.systemNumber] as? NSNumber)
    let inode = try XCTUnwrap(attributes[.systemFileNumber] as? NSNumber)
    saved.stage = 4; saved.offset = 4; saved.fileIdentity = "\(device):\(inode)"
    let target = tempDir.appendingPathComponent("received.bin")
    try FileManager.default.linkItem(at: part, to: target)
    try FileManager.default.removeItem(at: part)
    try await TransferRecoveryStore(journal).save(saved)
    let owner = MacTransferModel(recoveryURL: journal, identity: identity)
    defer { owner.dismiss() }
    for _ in 0..<400 {
      if case .completed = owner.state { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    guard case .completed = owner.state else { return XCTFail("Publication was not reconciled: \(owner.state)") }
    let receipt = try await TransferRecoveryStore(journal).load()
    XCTAssertEqual(receipt?.stage, 3)
    owner.available(channel)
    _ = await owner.handle(try TransferMessage.resume(batch: saved.batch.idString, file: saved.batch.files[0].idString,
      offset: 4, prefixHash: saved.batch.files[0].sha256).encode(), on: channel.descriptor)
    XCTAssertTrue(channel.sentData.compactMap { try? TransferMessage.decode($0) }.contains { $0.kind == 7 && $0.number(2) == 0 })
    XCTAssertFalse(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("received (1).bin").path))
    XCTAssertEqual(try Data(contentsOf: target), Data(repeating: 0, count: 4))
  }

  func testUnansweredAndBusyResumeStayPendingAndANewChannelCanFinish() async throws {
    let (saved, identity, first, journal) = try await checkpointFixture(receiving: false)
    try await TransferRecoveryStore(journal).save(saved)
    let owner = MacTransferModel(recoveryURL: journal, identity: identity, resumeTimeout: .milliseconds(25))
    defer { owner.dismiss() }
    for _ in 0..<200 {
      if case .paused = owner.state { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    guard case .paused = owner.state else { return XCTFail("Sender checkpoint missing") }
    for attempt in 0..<3 {
      let channel = MockSecuredChannel(instance: "attempt-\(attempt)", peer: first.descriptor.peer)
      channel.onSendData = { bytes in
        let message = try XCTUnwrap(TransferMessage.decode(bytes))
        if message.kind == 10, attempt > 0 {
          _ = await owner.handle(try TransferMessage.status(batch: saved.batch.idString, file: saved.batch.files[0].idString,
            bytesTransferred: 0, state: attempt == 1 ? 3 : 0).encode(), on: channel.descriptor)
        }
        if message.kind == 5, attempt == 2 {
          _ = await owner.handle(try TransferMessage.fileResult(batch: saved.batch.idString, file: saved.batch.files[0].idString,
            result: 0, hash: saved.batch.files[0].sha256).encode(), on: channel.descriptor)
        }
      }
      owner.available(channel)
      _ = await owner.handle(try TransferMessage.capability().encode(), on: channel.descriptor)
      for _ in 0..<200 {
        if channel.sentData.compactMap({ try? TransferMessage.decode($0) }).contains(where: { $0.kind == 10 }) { break }
        try await Task.sleep(for: .milliseconds(5))
      }
      if attempt < 2 {
        try await Task.sleep(for: .milliseconds(75))
        guard case .paused = owner.state else { return XCTFail("Transient resume failure discarded the batch") }
        owner.retired(channel.descriptor)
      }
    }
    for _ in 0..<200 {
      if case .completed = owner.state { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    guard case .completed = owner.state else { return XCTFail("A fresh channel could not resume the retained batch") }
  }

  func testRestoredIncomingOfferStillRequiresApproval() async throws {
    let (saved, identity, channel, journal) = try await checkpointFixture(stage: 2)
    try await TransferRecoveryStore(journal).save(saved)
    let owner = MacTransferModel(recoveryURL: journal, identity: identity)
    defer { owner.dismiss() }
    for _ in 0..<200 {
      if case .paused = owner.state { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    owner.available(channel)
    _ = await owner.handle(try TransferMessage.capability().encode(), on: channel.descriptor)
    guard case .incomingOffer(let batch) = owner.state else { return XCTFail("Unapproved offer was lost") }
    XCTAssertEqual(batch.id, saved.batch.id)
    XCTAssertFalse(channel.sentData.compactMap { try? TransferMessage.decode($0) }.contains { $0.kind == 3 })
  }

  func testCapabilityArrivingDuringRestoreIsRetained() async throws {
    let (saved, identity, channel, journal) = try await checkpointFixture(stage: 2)
    try await TransferRecoveryStore(journal).save(saved)
    let owner = MacTransferModel(recoveryURL: journal, identity: identity)
    defer { owner.dismiss() }
    owner.available(channel)
    let result = await owner.handle(try TransferMessage.capability().encode(), on: channel.descriptor)
    XCTAssertEqual(result, .handled)
    XCTAssertTrue(owner.peerCompatible)
    XCTAssertEqual(owner.pendingOffer?.id, saved.batch.id)
  }

  func testCheckpointWriteFailurePreservesThePreviousJournalAndPartial() async throws {
    let (saved, _, _, journal) = try await checkpointFixture()
    let store = TransferRecoveryStore(journal)
    try await store.save(saved)
    let parent = journal.deletingLastPathComponent()
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: parent.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path) }
    do {
      var next = saved; next.offset = 2
      do { try await store.save(next); XCTFail("Ignored checkpoint write denial") }
      catch let error as CocoaError { XCTAssertEqual(error.code, .fileWriteUnknown) }
    }
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path)
    let retained = try await store.load()
    XCTAssertEqual(retained?.offset, saved.offset)
    XCTAssertEqual(retained?.batch, saved.batch)
    XCTAssertEqual(try Data(contentsOf: XCTUnwrap(saved.partial)), Data([0]))
  }

  func testBothRestartedOwnersRecoverLostApprovalAndAllPublishedReceipts() async throws {
    let (base, identity, peer, senderJournal) = try await checkpointFixture(receiving: false)
    let files = try [0, 4, 0].enumerated().map { index, length -> TransferFile in
      let source = tempDir.appendingPathComponent("source-\(index).bin")
      try Data(repeating: 0, count: length).write(to: source)
      return TransferFile(id: UUID(), name: source.lastPathComponent, size: Int64(length),
        sha256: Data(SHA256.hash(data: Data(repeating: 0, count: length))), localURL: source)
    }
    let batch = TransferBatch(id: base.batch.id, files: files, totalBytes: 4, peerName: "Phone")
    let received = TransferBatch(id: batch.id, files: files.map {
      TransferFile(id: $0.id, name: $0.name, size: $0.size, sha256: $0.sha256, localURL: nil)
    }, totalBytes: 4, peerName: "Mac")
    let receiverJournal = tempDir.appendingPathComponent("receiver/checkpoint.json")
    try await TransferRecoveryStore(senderJournal).save(TransferCheckpoint(localFingerprint: base.localFingerprint,
      peerId: base.peerId, peerFingerprint: base.peerFingerprint, batch: batch, receiving: false, index: 0,
      offset: 0, folder: nil, partial: nil, transport: "lan", expiresAt: Date().addingTimeInterval(60), stage: 1))
    try await TransferRecoveryStore(receiverJournal).save(TransferCheckpoint(localFingerprint: base.localFingerprint,
      peerId: base.peerId, peerFingerprint: base.peerFingerprint, batch: received, receiving: true, index: 2,
      offset: 0, folder: nil, partial: nil, transport: "lan", expiresAt: Date().addingTimeInterval(60), stage: 3))
    let sender = MacTransferModel(recoveryURL: senderJournal, identity: identity)
    let receiver = MacTransferModel(recoveryURL: receiverJournal, identity: identity)
    let outgoing = MockSecuredChannel(instance: "sender-new", peer: peer.descriptor.peer)
    let incoming = MockSecuredChannel(instance: "receiver-new", peer: peer.descriptor.peer)
    defer { sender.dismiss(); receiver.dismiss(); outgoing.onSendData = nil; incoming.onSendData = nil }
    for _ in 0..<200 {
      if case .paused = sender.state, case .completed = receiver.state { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    outgoing.onSendData = { _ = await receiver.handle($0, on: incoming.descriptor) }
    incoming.onSendData = { _ = await sender.handle($0, on: outgoing.descriptor) }
    sender.available(outgoing); receiver.available(incoming)
    _ = await sender.handle(try TransferMessage.capability().encode(), on: outgoing.descriptor)
    _ = await receiver.handle(try TransferMessage.capability().encode(), on: incoming.descriptor)
    for _ in 0..<800 {
      if case .completed = sender.state { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    guard case .completed(_, let count, _) = sender.state else { return XCTFail("Sender could not recover published receipts: \(sender.state)") }
    XCTAssertEqual(count, 3)
    XCTAssertFalse(outgoing.sentData.compactMap { try? TransferMessage.decode($0) }.contains { $0.kind == 5 })
    guard case .completed = receiver.state else { return XCTFail("Reoffering changed the completed receiver") }
  }

  func testRestartedReceiverUsesOnlyItsVerifiedCheckpointAndRejectsAnotherPeer() async throws {
    let identity = IdentityService(storage: PairingMemoryIdentity(), deviceName: "Recovery Mac", tagPrefix: "recovery.test.")
    let local = try await identity.publicIdentity()
    let channel = MockSecuredChannel(instance: "fresh")
    let file = TransferFile(id: UUID(), name: "recovered.bin", size: 4,
      sha256: Data(SHA256.hash(data: Data(repeating: 0, count: 4))), localURL: nil)
    let batch = TransferBatch(id: UUID(), files: [file], totalBytes: 4, peerName: "Phone")
    let part = tempDir.appendingPathComponent(".anice-\(batch.idString)-\(file.idString)-\(UUID().uuidString).part")
    try Data(repeating: 0, count: 3).write(to: part)
    let journal = tempDir.appendingPathComponent("private/checkpoint.json")
    let saved = TransferCheckpoint(localFingerprint: local.fingerprint, peerId: channel.descriptor.peer.deviceId,
      peerFingerprint: channel.descriptor.peer.fingerprint, batch: batch, receiving: true, index: 0,
      offset: 1, folder: tempDir, partial: part, transport: "lan", expiresAt: Date().addingTimeInterval(60))
    try await TransferRecoveryStore(journal).save(saved)
    let owner = MacTransferModel(recoveryURL: journal, identity: identity)
    defer { owner.dismiss() }
    for _ in 0..<200 {
      if case .paused = owner.state { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    guard case .paused = owner.state else { return XCTFail("Checkpoint was not restored: \(owner.state)") }
    XCTAssertEqual(try Data(contentsOf: part).count, 1)
    owner.available(MockSecuredChannel())
    XCTAssertNil(owner.activeChannel)
    owner.available(channel)
    _ = await owner.handle(try TransferMessage.capability().encode(), on: channel.descriptor)
    _ = await owner.handle(try TransferMessage.resume(batch: batch.idString, file: file.idString,
      offset: 1, prefixHash: Data(SHA256.hash(data: Data([0])))).encode(), on: channel.descriptor)
    _ = await owner.handle(try TransferMessage.chunk(batch: batch.idString, file: file.idString,
      offset: 1, data: Data(repeating: 0, count: 3)).encode(), on: channel.descriptor)
    for _ in 0..<200 {
      if case .completed = owner.state, try await TransferRecoveryStore(journal).load()?.stage == 3 { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    guard case .completed = owner.state else { return XCTFail("Recovered batch did not complete: \(owner.state)") }
    XCTAssertEqual(try Data(contentsOf: tempDir.appendingPathComponent("recovered.bin")), Data(repeating: 0, count: 4))
    let receipt = try await TransferRecoveryStore(journal).load()
    XCTAssertEqual(receipt?.stage, 3)
  }

  func testExpiredCheckpointRemovesOnlyItsOwnedPartial() async throws {
    let identity = IdentityService(storage: PairingMemoryIdentity(), deviceName: "Recovery Mac", tagPrefix: "expiry.test.")
    let local = try await identity.publicIdentity(), channel = MockSecuredChannel()
    let file = TransferFile(id: UUID(), name: "recovered.bin", size: 4,
      sha256: Data(SHA256.hash(data: Data(repeating: 0, count: 4))), localURL: nil)
    let batch = TransferBatch(id: UUID(), files: [file], totalBytes: 4, peerName: "Phone")
    let part = tempDir.appendingPathComponent(".anice-\(batch.idString)-\(file.idString)-\(UUID().uuidString).part")
    let unrelated = tempDir.appendingPathComponent(".anice-unrelated.part")
    try Data([0]).write(to: part); try Data([42]).write(to: unrelated)
    let journal = tempDir.appendingPathComponent("private/checkpoint.json")
    try await TransferRecoveryStore(journal).save(TransferCheckpoint(localFingerprint: local.fingerprint,
      peerId: channel.descriptor.peer.deviceId, peerFingerprint: channel.descriptor.peer.fingerprint,
      batch: batch, receiving: true, index: 0, offset: 1, folder: tempDir, partial: part,
      transport: "lan", expiresAt: Date().addingTimeInterval(-1)))
    let owner = MacTransferModel(recoveryURL: journal, identity: identity)
    defer { owner.dismiss() }
    for _ in 0..<200 {
      if case .failed = owner.state { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    guard case .failed = owner.state else { return XCTFail("Expired checkpoint was retained") }
    XCTAssertFalse(FileManager.default.fileExists(atPath: part.path))
    XCTAssertFalse(FileManager.default.fileExists(atPath: journal.path))
    XCTAssertEqual(try Data(contentsOf: unrelated), Data([42]))
  }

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

  func testLanAdvertisesLegacyCapabilityBeforeLargeChunkExtension() async throws {
    let owner = MacTransferModel()
    let channel = MockSecuredChannel(maximumDataBytes: 262144)
    owner.available(channel)
    defer { owner.dismiss() }
    for _ in 0..<100 {
      if channel.sentData.count >= 2 { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertEqual(channel.sentData.count, 2)
    let baseline = try XCTUnwrap(channel.sentData.first)
    let extensionBytes = try XCTUnwrap(channel.sentData.last)
    XCTAssertEqual(try TransferMessage.decode(baseline, maximumChunkBytes: 131072)?.number(0), 2)
    XCTAssertEqual(try TransferMessage.decode(extensionBytes, maximumChunkBytes: 262016)?.number(0), 3)
  }

  func testSenderProgressCountsReceiverWritesInsteadOfSocketSubmissions() async throws {
    let owner = MacTransferModel(), channel = MockSecuredChannel(transport: "ble")
    owner.available(channel)
    defer { owner.dismiss() }
    _ = await owner.handle(try TransferMessage.capability().encode(), on: channel.descriptor)
    let url = tempDir.appendingPathComponent("source.bin")
    try Data(repeating: 7, count: 12288).write(to: url)
    await owner.sendFiles(urls: [url])
    for _ in 0..<200 {
      if case .waitingForPeerApproval = owner.state { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    guard case .waitingForPeerApproval(let batch) = owner.state else { return XCTFail("Offer missing") }
    _ = await owner.handle(try TransferMessage.accept(batch: batch.idString, files: []).encode(), on: channel.descriptor)
    for _ in 0..<200 {
      if try channel.sentData.filter({ try TransferMessage.decode($0)?.kind == 5 }).count >= 4 { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    guard case .transferring(_, _, _, let queuedProgress, _, let queuedTotal, _) = owner.state else { return XCTFail("Stream missing") }
    XCTAssertEqual(queuedProgress, 0)
    XCTAssertEqual(queuedTotal, 0)
    _ = await owner.handle(try TransferMessage.ack(batch: batch.idString, file: batch.files[0].idString, written: 3072).encode(), on: channel.descriptor)
    try await Task.sleep(for: .milliseconds(300))
    guard case .transferring(_, _, _, let confirmed, _, let total, _) = owner.state else { return XCTFail("Stream missing") }
    XCTAssertEqual(confirmed, 3072)
    XCTAssertEqual(total, 3072)
    guard case .transferring(_, _, _, _, _, _, let speed) = owner.state else { return XCTFail("Stream missing") }
    XCTAssertGreaterThan(speed, 0)
    for _ in 0..<65 {
      if case .transferring(_, _, _, _, _, _, let currentSpeed) = owner.state, currentSpeed == 0 { break }
      try await Task.sleep(for: .milliseconds(100))
    }
    guard case .transferring(_, _, _, _, _, let stalledTotal, let stalledSpeed) = owner.state else { return XCTFail("Stream missing") }
    XCTAssertEqual(stalledTotal, 3072)
    XCTAssertEqual(stalledSpeed, 0)
  }

  func testLANWinsEitherConnectionOrderAndFallsBackOnlyOnItsRetirement() async throws {
    for lanFirst in [false, true] {
      let owner = MacTransferModel(), lan = MockSecuredChannel(instance: "lan")
      let ble = MockSecuredChannel(instance: "ble", transport: "ble", peer: lan.descriptor.peer)
      for channel in lanFirst ? [lan, ble] : [ble, lan] {
        owner.available(channel)
        _ = await owner.handle(try TransferMessage.capability().encode(), on: channel.descriptor)
      }
      XCTAssertEqual(owner.activeChannel?.descriptor, lan.descriptor)
      XCTAssertTrue(owner.peerCompatible)
      let handlingResult1 = await owner.handle(try TransferMessage.cancel(batch: UUID().uuidString.lowercased(), file: "", reason: 0).encode(), on: ble.descriptor)
      XCTAssertEqual(handlingResult1, .discarded)
      owner.retired(ChannelDescriptor(instance: "stale", transport: "lan", peer: lan.descriptor.peer))
      XCTAssertEqual(owner.activeChannel?.descriptor, lan.descriptor)
      owner.retired(lan.descriptor)
      XCTAssertEqual(owner.activeChannel?.descriptor, ble.descriptor)
      XCTAssertTrue(owner.peerCompatible)
      owner.retired(ble.descriptor)
      XCTAssertFalse(owner.peerConnected)
      XCTAssertFalse(owner.peerCompatible)
    }
  }

  func testCapabilityDoesNotLeakAcrossChannelsOrSessionReplacement() async throws {
    let owner = MacTransferModel(), ble = MockSecuredChannel(instance: "ble", transport: "ble")
    let lan = MockSecuredChannel(instance: "lan", peer: ble.descriptor.peer)
    owner.available(ble)
    _ = await owner.handle(try TransferMessage.capability().encode(), on: ble.descriptor)
    owner.available(lan)
    XCTAssertEqual(owner.activeChannel?.descriptor, ble.descriptor)
    XCTAssertTrue(owner.peerCompatible)
    owner.retired(ble.descriptor)
    XCTAssertEqual(owner.activeChannel?.descriptor, lan.descriptor)
    XCTAssertFalse(owner.peerCompatible)
    _ = await owner.handle(try TransferMessage.capability().encode(), on: lan.descriptor)
    let successor = MockSecuredChannel(instance: "successor", peer: lan.descriptor.peer)
    owner.available(successor)
    XCTAssertFalse(owner.peerCompatible)
    _ = await owner.handle(try TransferMessage.capability().encode(), on: lan.descriptor)
    XCTAssertFalse(owner.peerCompatible)
    owner.dismiss()
  }

  func testLANLossPausesReceiverRetainsPartialAndResumesOverBLE() async throws {
    let owner = MacTransferModel(), lan = MockSecuredChannel(instance: "lan")
    let ble = MockSecuredChannel(instance: "ble", transport: "ble", peer: lan.descriptor.peer)
    for channel in [lan, ble] {
      owner.available(channel)
      _ = await owner.handle(try TransferMessage.capability().encode(), on: channel.descriptor)
    }
    try await offer(owner, lan, size: 10)
    guard case .incomingOffer(let batch) = owner.state else { return XCTFail("Missing offer") }
    await owner.acceptIncomingOffer(destination: tempDir)
    _ = await owner.handle(try TransferMessage.chunk(batch: batch.idString, file: batch.files[0].idString,
      offset: 0, data: Data([0])).encode(), on: lan.descriptor)

    owner.retired(lan.descriptor)
    guard case .paused(_, _, _, let fileBytes, _, _, _, let canResumeOverBle) = owner.state else {
      return XCTFail("LAN loss must pause, not fail: \(owner.state)")
    }
    XCTAssertEqual(fileBytes, 1)
    XCTAssertTrue(canResumeOverBle, "A receiver with only a capable BLE channel may continue over it")
    XCTAssertEqual(owner.activeChannel?.descriptor, ble.descriptor)
    XCTAssertEqual(try partialNames(in: tempDir).count, 1, "The verified prefix must survive the pause")

    // Old-channel chunks are discarded; the retained prefix is untouched.
    let stale = await owner.handle(try TransferMessage.chunk(batch: batch.idString, file: batch.files[0].idString,
      offset: 1, data: Data(repeating: 0, count: 9)).encode(), on: lan.descriptor)
    XCTAssertEqual(stale, .discarded)
    XCTAssertTrue(owner.isPaused)

    // The sender resumes over BLE at the receiver's retained length.
    let prefix = Data(SHA256.hash(data: Data([0])))
    _ = await owner.handle(try TransferMessage.resume(batch: batch.idString, file: batch.files[0].idString,
      offset: 1, prefixHash: prefix).encode(), on: ble.descriptor)
    let status = try XCTUnwrap(statuses(ble).last)
    XCTAssertEqual(status.number(3), 0)
    XCTAssertEqual(status.number(2), 1)

    _ = await owner.handle(try TransferMessage.chunk(batch: batch.idString, file: batch.files[0].idString,
      offset: 1, data: Data(repeating: 0, count: 9)).encode(), on: ble.descriptor)
    for _ in 0..<200 {
      if case .completed = owner.state { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    guard case .completed = owner.state else { return XCTFail("Resumed batch did not complete: \(owner.state)") }
    XCTAssertEqual(try Data(contentsOf: tempDir.appendingPathComponent("empty.bin")), Data(repeating: 0, count: 10))
    XCTAssertTrue(try partialNames(in: tempDir).isEmpty)
    owner.dismiss()
  }

  func testPauseTimeoutRemovesPartialAndFails() async throws {
    let owner = MacTransferModel(pauseTimeout: .milliseconds(25))
    let channel = MockSecuredChannel(instance: "lan")
    owner.available(channel)
    _ = await owner.handle(try TransferMessage.capability().encode(), on: channel.descriptor)
    try await offer(owner, channel, size: 10)
    guard case .incomingOffer(let batch) = owner.state else { return XCTFail("Missing offer") }
    await owner.acceptIncomingOffer(destination: tempDir)
    _ = await owner.handle(try TransferMessage.chunk(batch: batch.idString, file: batch.files[0].idString,
      offset: 0, data: Data([0])).encode(), on: channel.descriptor)
    owner.retired(channel.descriptor)
    XCTAssertTrue(owner.isPaused)

    for _ in 0..<400 {
      if case .failed = owner.state { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    guard case .failed(let reason) = owner.state else { return XCTFail("Pause must time out: \(owner.state)") }
    XCTAssertTrue(reason.contains("paused for too long"))
    for _ in 0..<400 {
      if try partialNames(in: tempDir).isEmpty { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertTrue(try partialNames(in: tempDir).isEmpty, "The timed-out partial must be deleted")
    owner.dismiss()
  }

  func testCancelWhilePausedDeletesPartial() async throws {
    let owner = MacTransferModel(), channel = MockSecuredChannel()
    owner.available(channel)
    _ = await owner.handle(try TransferMessage.capability().encode(), on: channel.descriptor)
    try await offer(owner, channel, size: 10)
    guard case .incomingOffer(let batch) = owner.state else { return XCTFail("Missing offer") }
    await owner.acceptIncomingOffer(destination: tempDir)
    _ = await owner.handle(try TransferMessage.chunk(batch: batch.idString, file: batch.files[0].idString,
      offset: 0, data: Data([0])).encode(), on: channel.descriptor)
    owner.retired(channel.descriptor)
    XCTAssertTrue(owner.isPaused)

    owner.cancelTransfer()
    XCTAssertEqual(owner.state, .cancelled)
    for _ in 0..<400 {
      if try partialNames(in: tempDir).isEmpty { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertTrue(try partialNames(in: tempDir).isEmpty, "Cancel must delete the paused partial")
  }

  func testResumeOffsetMismatchAndPrefixMismatchRecover() async throws {
    let owner = MacTransferModel(), lan = MockSecuredChannel(instance: "lan")
    let ble = MockSecuredChannel(instance: "ble", transport: "ble", peer: lan.descriptor.peer)
    for channel in [lan, ble] {
      owner.available(channel)
      _ = await owner.handle(try TransferMessage.capability().encode(), on: channel.descriptor)
    }
    try await offer(owner, lan, size: 10)
    guard case .incomingOffer(let batch) = owner.state else { return XCTFail("Missing offer") }
    await owner.acceptIncomingOffer(destination: tempDir)
    _ = await owner.handle(try TransferMessage.chunk(batch: batch.idString, file: batch.files[0].idString,
      offset: 0, data: Data(repeating: 0, count: 4)).encode(), on: lan.descriptor)
    owner.retired(lan.descriptor)
    XCTAssertTrue(owner.isPaused)

    // A requested offset beyond the retained length reports the real length.
    _ = await owner.handle(try TransferMessage.resume(batch: batch.idString, file: batch.files[0].idString,
      offset: 9, prefixHash: Data(SHA256.hash(data: Data(repeating: 0, count: 9)))).encode(), on: ble.descriptor)
    XCTAssertEqual(try XCTUnwrap(statuses(ble).last).number(3), 1)
    XCTAssertEqual(try XCTUnwrap(statuses(ble).last).number(2), 4)

    // A prefix that does not match discards the retained bytes and restarts from zero.
    _ = await owner.handle(try TransferMessage.resume(batch: batch.idString, file: batch.files[0].idString,
      offset: 4, prefixHash: Data(repeating: 0, count: 32)).encode(), on: ble.descriptor)
    XCTAssertEqual(try XCTUnwrap(statuses(ble).last).number(3), 2)
    let parts = try FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
      .filter { $0.lastPathComponent.hasPrefix(".anice-") }
    XCTAssertEqual(parts.count, 1)
    XCTAssertEqual(try Data(contentsOf: try XCTUnwrap(parts.first)).count, 0)

    _ = await owner.handle(try TransferMessage.resume(batch: batch.idString, file: batch.files[0].idString,
      offset: 0, prefixHash: Data(SHA256.hash(data: Data()))).encode(), on: ble.descriptor)
    XCTAssertEqual(try XCTUnwrap(statuses(ble).last).number(3), 0)
    _ = await owner.handle(try TransferMessage.chunk(batch: batch.idString, file: batch.files[0].idString,
      offset: 0, data: Data(repeating: 0, count: 10)).encode(), on: ble.descriptor)
    for _ in 0..<200 {
      if case .completed = owner.state { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    guard case .completed = owner.state else { return XCTFail("Restarted batch did not complete: \(owner.state)") }
    XCTAssertEqual(try Data(contentsOf: tempDir.appendingPathComponent("empty.bin")), Data(repeating: 0, count: 10))
    owner.dismiss()
  }

  func testLastChunkPauseReplaysVerifiedFileResult() async throws {
    let owner = MacTransferModel(), channel = MockSecuredChannel()
    owner.available(channel)
    _ = await owner.handle(try TransferMessage.capability().encode(), on: channel.descriptor)
    try await offer(owner, channel, size: 4)
    guard case .incomingOffer(let batch) = owner.state else { return XCTFail("Missing offer") }
    await owner.acceptIncomingOffer(destination: tempDir)
    _ = await owner.handle(try TransferMessage.chunk(batch: batch.idString, file: batch.files[0].idString,
      offset: 0, data: Data(repeating: 0, count: 4)).encode(), on: channel.descriptor)
    for _ in 0..<200 {
      if case .completed = owner.state { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    guard case .completed = owner.state else { return XCTFail("File did not complete") }
    let resultsBefore = channel.sentData.compactMap { try? TransferMessage.decode($0) }.filter { $0.kind == 7 }.count

    // The sender reconnects after the final chunk was acknowledged but before it saw the result.
    _ = await owner.handle(try TransferMessage.resume(batch: batch.idString, file: batch.files[0].idString,
      offset: 4, prefixHash: Data(SHA256.hash(data: Data(repeating: 0, count: 4)))).encode(), on: channel.descriptor)
    let status = try XCTUnwrap(statuses(channel).last)
    XCTAssertEqual(status.number(3), 0)
    XCTAssertEqual(status.number(2), 4)
    let resultsAfter = channel.sentData.compactMap { try? TransferMessage.decode($0) }.filter { $0.kind == 7 }.count
    XCTAssertGreaterThan(resultsAfter, resultsBefore, "The verified file result must be replayed")
    owner.dismiss()
  }

  func testAsymmetricReceiverAcceptsResumeWhileStillTransferring() async throws {
    let owner = MacTransferModel(), lan = MockSecuredChannel(instance: "lan")
    let ble = MockSecuredChannel(instance: "ble", transport: "ble", peer: lan.descriptor.peer)
    for channel in [lan, ble] {
      owner.available(channel)
      _ = await owner.handle(try TransferMessage.capability().encode(), on: channel.descriptor)
    }
    try await offer(owner, lan, size: 10)
    guard case .incomingOffer(let batch) = owner.state else { return XCTFail("Missing offer") }
    await owner.acceptIncomingOffer(destination: tempDir)
    _ = await owner.handle(try TransferMessage.chunk(batch: batch.idString, file: batch.files[0].idString,
      offset: 0, data: Data([0])).encode(), on: lan.descriptor)
    XCTAssertEqual(owner.activeChannel?.descriptor, lan.descriptor)

    // Only the sender lost its channel; the receiver is still transferring but must accept the
    // sender's resume on the new channel and rebind to it.
    _ = await owner.handle(try TransferMessage.resume(batch: batch.idString, file: batch.files[0].idString,
      offset: 1, prefixHash: Data(SHA256.hash(data: Data([0])))).encode(), on: ble.descriptor)
    XCTAssertEqual(try XCTUnwrap(statuses(ble).last).number(3), 0)
    XCTAssertEqual(owner.activeChannel?.descriptor, ble.descriptor)

    _ = await owner.handle(try TransferMessage.chunk(batch: batch.idString, file: batch.files[0].idString,
      offset: 1, data: Data(repeating: 0, count: 9)).encode(), on: ble.descriptor)
    for _ in 0..<200 {
      if case .completed = owner.state { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    guard case .completed = owner.state else { return XCTFail("Asymmetric resume did not complete: \(owner.state)") }
    XCTAssertEqual(try Data(contentsOf: tempDir.appendingPathComponent("empty.bin")), Data(repeating: 0, count: 10))
    owner.dismiss()
  }

  func testLANPauseAutoResumesWhenLanReconnects() async throws {
    let sender = MacTransferModel(), receiver = MacTransferModel()
    let senderLan = MockSecuredChannel(instance: "sender-lan", deviceName: "MacBook")
    let receiverLan = MockSecuredChannel(instance: "receiver-lan", deviceName: "Phone")
    let capability = try TransferMessage.capability().encode()
    sender.available(senderLan); _ = await sender.handle(capability, on: senderLan.descriptor)
    receiver.available(receiverLan); _ = await receiver.handle(capability, on: receiverLan.descriptor)

    var gateReached = false
    senderLan.onSendData = { bytes in
      if let message = try? TransferMessage.decode(bytes), !gateReached,
        message.kind == 5, message.number(2) == 6144 {
        gateReached = true
        // Suspends the stream until the pause cancels it, so the third chunk never reaches the peer.
        try await Task.sleep(for: .seconds(600))
      }
      _ = await receiver.handle(bytes, on: receiverLan.descriptor)
    }
    receiverLan.onSendData = { bytes in _ = await sender.handle(bytes, on: senderLan.descriptor) }

    let data = Data((0..<20_000).map { UInt8($0 % 251) })
    let source = tempDir.appendingPathComponent("source.bin")
    try data.write(to: source)
    let dest = tempDir.appendingPathComponent("dest")
    try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)

    await sender.sendFiles(urls: [source])
    guard case .incomingOffer = receiver.state else { return XCTFail("Missing offer") }
    await receiver.acceptIncomingOffer(destination: dest)
    for _ in 0..<400 {
      if gateReached { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertTrue(gateReached)

    sender.retired(senderLan.descriptor)
    XCTAssertTrue(sender.isPaused, "A lost LAN channel must pause the sender")
    XCTAssertFalse(receiver.isPaused, "The receiver's partial must survive the sender's pause")

    // The same peer answers on a fresh LAN channel; the sender resumes automatically.
    let senderLan2 = MockSecuredChannel(instance: "sender-lan-2", deviceName: "MacBook", peer: senderLan.descriptor.peer)
    senderLan2.onSendData = { bytes in _ = await receiver.handle(bytes, on: receiverLan.descriptor) }
    receiverLan.onSendData = { bytes in _ = await sender.handle(bytes, on: senderLan2.descriptor) }
    sender.available(senderLan2)
    _ = await sender.handle(capability, on: senderLan2.descriptor)

    for _ in 0..<800 {
      if case .completed = sender.state, case .completed = receiver.state { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    guard case .completed = sender.state, case .completed = receiver.state else {
      return XCTFail("Auto-resume did not complete; sender: \(sender.state), receiver: \(receiver.state)")
    }
    XCTAssertEqual(try Data(contentsOf: dest.appendingPathComponent("source.bin")), data)
    XCTAssertTrue(try partialNames(in: dest).isEmpty)
    XCTAssertTrue(senderLan2.sentData.compactMap { try? TransferMessage.decode($0) }.contains { $0.kind == 10 },
      "A reconnected LAN channel must trigger a resume request")
    sender.dismiss(); receiver.dismiss()
  }

  func testBLEContinuationRequiresExplicitOptIn() async throws {
    let sender = MacTransferModel(), receiver = MacTransferModel()
    let senderLan = MockSecuredChannel(instance: "sender-lan", deviceName: "MacBook")
    let receiverLan = MockSecuredChannel(instance: "receiver-lan", deviceName: "Phone")
    let senderBle = MockSecuredChannel(instance: "sender-ble", transport: "ble", deviceName: "MacBook", peer: senderLan.descriptor.peer)
    let receiverBle = MockSecuredChannel(instance: "receiver-ble", transport: "ble", deviceName: "Phone", peer: receiverLan.descriptor.peer)
    let capability = try TransferMessage.capability().encode()
    for channel in [senderLan, senderBle] {
      sender.available(channel)
      _ = await sender.handle(capability, on: channel.descriptor)
    }
    for channel in [receiverLan, receiverBle] {
      receiver.available(channel)
      _ = await receiver.handle(capability, on: channel.descriptor)
    }

    var gateReached = false
    senderLan.onSendData = { bytes in
      if let message = try? TransferMessage.decode(bytes), !gateReached,
        message.kind == 5, message.number(2) == 6144 {
        gateReached = true
        try await Task.sleep(for: .seconds(600))
      }
      _ = await receiver.handle(bytes, on: receiverLan.descriptor)
    }
    senderBle.onSendData = { bytes in _ = await receiver.handle(bytes, on: receiverBle.descriptor) }
    receiverLan.onSendData = { bytes in _ = await sender.handle(bytes, on: senderLan.descriptor) }
    receiverBle.onSendData = { bytes in _ = await sender.handle(bytes, on: senderBle.descriptor) }

    let data = Data((0..<20_000).map { UInt8($0 % 251) })
    let source = tempDir.appendingPathComponent("source.bin")
    try data.write(to: source)
    let dest = tempDir.appendingPathComponent("dest")
    try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)

    await sender.sendFiles(urls: [source])
    guard case .incomingOffer = receiver.state else { return XCTFail("Missing offer") }
    await receiver.acceptIncomingOffer(destination: dest)
    for _ in 0..<400 {
      if gateReached { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertTrue(gateReached)

    sender.retired(senderLan.descriptor)
    receiver.retired(receiverLan.descriptor)
    XCTAssertTrue(sender.isPaused)
    XCTAssertTrue(receiver.isPaused)
    guard case .paused(_, _, _, _, _, _, _, let canResume) = sender.state else {
      return XCTFail("Sender must be paused")
    }
    XCTAssertTrue(canResume, "A LAN pause with a capable BLE channel must offer continuation")
    try await Task.sleep(for: .milliseconds(50))
    XCTAssertFalse(senderBle.sentData.compactMap { try? TransferMessage.decode($0) }.contains { $0.kind == 10 },
      "BLE must not resume a LAN pause before opt-in")

    let chunksBefore = senderBle.sentData.count
    sender.resumeOverBluetooth()
    for _ in 0..<800 {
      if case .completed = sender.state, case .completed = receiver.state { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    guard case .completed = sender.state, case .completed = receiver.state else {
      return XCTFail("BLE continuation did not complete; sender: \(sender.state), receiver: \(receiver.state)")
    }
    XCTAssertEqual(try Data(contentsOf: dest.appendingPathComponent("source.bin")), data)
    XCTAssertTrue(try partialNames(in: dest).isEmpty)
    let resumedChunks = senderBle.sentData.dropFirst(chunksBefore).compactMap { try? TransferMessage.decode($0) }
      .filter { $0.kind == 5 }
    XCTAssertFalse(resumedChunks.isEmpty, "Continuation must send chunks over BLE")
    for chunk in resumedChunks {
      XCTAssertLessThanOrEqual(try XCTUnwrap(chunk.bytes(3)).count, 3072)
    }
    sender.dismiss(); receiver.dismiss()
  }

  func testReceiverCanAskTheSenderToContinueOverBluetooth() async throws {
    let sender = MacTransferModel(), receiver = MacTransferModel()
    let senderLan = MockSecuredChannel(instance: "sender-lan", deviceName: "MacBook")
    let receiverLan = MockSecuredChannel(instance: "receiver-lan", deviceName: "Phone")
    let senderBle = MockSecuredChannel(instance: "sender-ble", transport: "ble", deviceName: "MacBook", peer: senderLan.descriptor.peer)
    let receiverBle = MockSecuredChannel(instance: "receiver-ble", transport: "ble", deviceName: "Phone", peer: receiverLan.descriptor.peer)
    let capability = try TransferMessage.capability().encode()
    for channel in [senderLan, senderBle] {
      sender.available(channel)
      _ = await sender.handle(capability, on: channel.descriptor)
    }
    for channel in [receiverLan, receiverBle] {
      receiver.available(channel)
      _ = await receiver.handle(capability, on: channel.descriptor)
    }

    var gateReached = false
    senderLan.onSendData = { bytes in
      if let message = try? TransferMessage.decode(bytes), !gateReached,
        message.kind == 5, message.number(2) == 6144 {
        gateReached = true
        try await Task.sleep(for: .seconds(600))
      }
      _ = await receiver.handle(bytes, on: receiverLan.descriptor)
    }
    senderBle.onSendData = { bytes in _ = await receiver.handle(bytes, on: receiverBle.descriptor) }
    receiverLan.onSendData = { bytes in _ = await sender.handle(bytes, on: senderLan.descriptor) }
    receiverBle.onSendData = { bytes in _ = await sender.handle(bytes, on: senderBle.descriptor) }

    let data = Data((0..<20_000).map { UInt8($0 % 251) })
    let source = tempDir.appendingPathComponent("source.bin")
    try data.write(to: source)
    let dest = tempDir.appendingPathComponent("dest")
    try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)

    await sender.sendFiles(urls: [source])
    guard case .incomingOffer = receiver.state else { return XCTFail("Missing offer") }
    await receiver.acceptIncomingOffer(destination: dest)
    for _ in 0..<400 {
      if gateReached { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertTrue(gateReached)

    sender.retired(senderLan.descriptor)
    receiver.retired(receiverLan.descriptor)
    guard case .paused(_, _, _, _, _, _, _, let canResume) = receiver.state else {
      return XCTFail("Receiver must be paused")
    }
    XCTAssertTrue(canResume, "The receiver with a capable BLE channel must offer continuation")
    try await Task.sleep(for: .milliseconds(30))
    XCTAssertFalse(receiverBle.sentData.compactMap { try? TransferMessage.decode($0) }.contains { $0.kind == 10 },
      "No continuation happens before the explicit opt-in")

    // The receiving device, not the sender, initiates the resume over Bluetooth.
    receiver.resumeOverBluetooth()
    for _ in 0..<800 {
      if case .completed = sender.state, case .completed = receiver.state { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    guard case .completed = sender.state, case .completed = receiver.state else {
      return XCTFail("Receiver-initiated continuation did not complete; sender: \(sender.state), receiver: \(receiver.state)")
    }
    XCTAssertTrue(receiverBle.sentData.compactMap { try? TransferMessage.decode($0) }.contains { $0.kind == 10 },
      "The receiver must send the resume request")
    XCTAssertTrue(senderBle.sentData.compactMap { try? TransferMessage.decode($0) }.contains { $0.kind == 11 },
      "The sender must answer over the same channel")
    XCTAssertEqual(try Data(contentsOf: dest.appendingPathComponent("source.bin")), data)
    XCTAssertTrue(try partialNames(in: dest).isEmpty)
    sender.dismiss(); receiver.dismiss()
  }

  func testLANReconnectUpgradesAnActiveBluetoothStream() async throws {
    let sender = MacTransferModel(), receiver = MacTransferModel()
    let senderBle = MockSecuredChannel(instance: "sender-ble", transport: "ble", deviceName: "MacBook")
    let receiverBle = MockSecuredChannel(instance: "receiver-ble", transport: "ble", deviceName: "Phone",
      peer: senderBle.descriptor.peer)
    let capability = try TransferMessage.capability().encode()
    for channel in [senderBle] {
      sender.available(channel)
      _ = await sender.handle(capability, on: channel.descriptor)
    }
    for channel in [receiverBle] {
      receiver.available(channel)
      _ = await receiver.handle(capability, on: channel.descriptor)
    }

    var gateReached = false
    senderBle.onSendData = { bytes in
      if let message = try? TransferMessage.decode(bytes), !gateReached,
        message.kind == 5, message.number(2) == 6144 {
        gateReached = true
        try await Task.sleep(for: .seconds(600))
      }
      _ = await receiver.handle(bytes, on: receiverBle.descriptor)
    }
    receiverBle.onSendData = { bytes in _ = await sender.handle(bytes, on: senderBle.descriptor) }

    let data = Data((0..<20_000).map { UInt8($0 % 251) })
    let source = tempDir.appendingPathComponent("source.bin")
    try data.write(to: source)
    let dest = tempDir.appendingPathComponent("dest")
    try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)

    await sender.sendFiles(urls: [source])
    guard case .incomingOffer = receiver.state else { return XCTFail("Missing offer") }
    await receiver.acceptIncomingOffer(destination: dest)
    for _ in 0..<400 {
      if gateReached { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertTrue(gateReached)

    // A live LAN appears while the Bluetooth stream is still in flight.
    let senderLan = MockSecuredChannel(instance: "sender-lan", deviceName: "MacBook", peer: senderBle.descriptor.peer)
    let receiverLan = MockSecuredChannel(instance: "receiver-lan", deviceName: "Phone", peer: receiverBle.descriptor.peer)
    senderLan.onSendData = { bytes in _ = await receiver.handle(bytes, on: receiverLan.descriptor) }
    receiverLan.onSendData = { bytes in _ = await sender.handle(bytes, on: senderLan.descriptor) }
    receiver.available(receiverLan)
    _ = await receiver.handle(capability, on: receiverLan.descriptor)
    sender.available(senderLan)
    _ = await sender.handle(capability, on: senderLan.descriptor)

    for _ in 0..<800 {
      if case .completed = sender.state, case .completed = receiver.state { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    guard case .completed = sender.state, case .completed = receiver.state else {
      return XCTFail("LAN upgrade did not complete; sender: \(sender.state), receiver: \(receiver.state)")
    }
    let lanMessages = senderLan.sentData.compactMap { try? TransferMessage.decode($0) }
    XCTAssertTrue(lanMessages.contains { $0.kind == 10 },
      "The sender must hand the stream over through the resume handshake")
    XCTAssertTrue(lanMessages.contains { $0.kind == 5 },
      "The remainder must continue over LAN, not Bluetooth")
    XCTAssertEqual(try Data(contentsOf: dest.appendingPathComponent("source.bin")), data)
    XCTAssertTrue(try partialNames(in: dest).isEmpty)
    sender.dismiss(); receiver.dismiss()
  }

  func testActiveBLEBatchKeepsItsGenerationUntilCleanupThenPrefersLAN() async throws {
    let owner = MacTransferModel(), ble = MockSecuredChannel(instance: "ble", transport: "ble")
    let lan = MockSecuredChannel(instance: "lan", peer: ble.descriptor.peer)
    owner.available(ble)
    _ = await owner.handle(try TransferMessage.capability().encode(), on: ble.descriptor)
    try await offer(owner, ble, size: 1)
    owner.available(lan)
    _ = await owner.handle(try TransferMessage.capability().encode(), on: lan.descriptor)
    XCTAssertEqual(owner.activeChannel?.descriptor, ble.descriptor)
    owner.cancelTransfer(local: false)
    XCTAssertEqual(owner.activeChannel?.descriptor, lan.descriptor)
    XCTAssertTrue(owner.peerCompatible)
  }

  func testFallbackRejectsAnotherPeer() async {
    let owner = MacTransferModel(), lan = MockSecuredChannel(instance: "lan")
    let other = MockSecuredChannel(instance: "other", transport: "ble")
    owner.available(lan)
    owner.available(other)
    owner.retired(lan.descriptor)
    XCTAssertFalse(owner.peerConnected)
  }

  func testCancellingBLEBatchStillNotifiesItsPeerWhenLANBecomesPreferred() async throws {
    let owner = MacTransferModel(), ble = MockSecuredChannel(instance: "ble", transport: "ble")
    let lan = MockSecuredChannel(instance: "lan", peer: ble.descriptor.peer)
    owner.available(ble)
    try await offer(owner, ble, size: 1)
    owner.available(lan)
    owner.cancelTransfer()
    XCTAssertEqual(owner.activeChannel?.descriptor, lan.descriptor)
    for _ in 0..<50 {
      if ble.sentData.compactMap({ try? TransferMessage.decode($0) }).contains(where: { $0.kind == 9 }) { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertTrue(ble.sentData.compactMap { try? TransferMessage.decode($0) }.contains { $0.kind == 9 })
    XCTAssertFalse(lan.sentData.compactMap { try? TransferMessage.decode($0) }.contains { $0.kind == 9 })
  }

  func testStandbyCapabilityWaitSurvivesJobCleanupAndUsesStandbyCapacity() async throws {
    let owner = MacTransferModel(), lan = MockSecuredChannel(instance: "lan")
    let ble = MockSecuredChannel(instance: "ble", transport: "ble", peer: lan.descriptor.peer)
    var attempts = 0
    ble.onSendData = { _ in attempts += 1; if attempts == 1 { throw SessionBackpressure() } }
    owner.available(lan)
    try await offer(owner, lan, size: 1)
    owner.available(ble)
    for _ in 0..<50 { if attempts == 1 { break }; try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertEqual(attempts, 1)
    owner.cancelTransfer(local: false)
    owner.capacityAvailable(ble.descriptor)
    for _ in 0..<50 { if attempts == 2 { break }; try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertEqual(attempts, 2)
    XCTAssertEqual(owner.activeChannel?.descriptor, lan.descriptor)
  }

  func testPartiallyAssembledBLEOfferKeepsItsChannelWhenLANArrives() async throws {
    let owner = MacTransferModel(), ble = MockSecuredChannel(instance: "ble", transport: "ble")
    let lan = MockSecuredChannel(instance: "lan", peer: ble.descriptor.peer)
    owner.available(ble)
    let batch = UUID().uuidString.lowercased()
    let rows: [SessionCBOR] = (0...1).map { index in
      .array([.text(UUID().uuidString.lowercased()), .text("\(index).bin"), .integer(0), .bytes(Data(SHA256.hash(data: Data())))])
    }
    _ = await owner.handle(try TransferMessage.offer(batch: batch, sliceIndex: 0, totalSlices: 2,
      totalFiles: 2, totalBytes: 0, files: [rows[0]]).encode(), on: ble.descriptor)
    owner.available(lan)
    XCTAssertEqual(owner.activeChannel?.descriptor, ble.descriptor)
    _ = await owner.handle(try TransferMessage.offer(batch: batch, sliceIndex: 1, totalSlices: 2,
      totalFiles: 2, totalBytes: 0, files: [rows[1]]).encode(), on: ble.descriptor)
    guard case .incomingOffer = owner.state else { return XCTFail("Offer lost during LAN arrival") }
    XCTAssertEqual(owner.activeChannel?.descriptor, ble.descriptor)
    await owner.rejectIncomingOffer()
    XCTAssertEqual(owner.activeChannel?.descriptor, lan.descriptor)
    XCTAssertTrue(ble.sentData.compactMap { try? TransferMessage.decode($0) }.contains { $0.kind == 4 })
    XCTAssertFalse(lan.sentData.compactMap { try? TransferMessage.decode($0) }.contains { $0.kind == 4 })
  }

  func testCapabilityArrivingAfterOfferRemainsUsableAfterCleanup() async throws {
    let owner = MacTransferModel(), channel = MockSecuredChannel()
    owner.available(channel)
    try await offer(owner, channel, size: 1)
    _ = await owner.handle(try TransferMessage.capability().encode(), on: channel.descriptor)
    await owner.rejectIncomingOffer()
    XCTAssertTrue(owner.peerCompatible)
    owner.retired(channel.descriptor)
    XCTAssertFalse(owner.peerCompatible)
  }

  func testQueuedAckCannotCrossIntoNextChannelOrBatch() async throws {
    let owner = MacTransferModel(), ble = MockSecuredChannel(instance: "ble", transport: "ble")
    let lan = MockSecuredChannel(instance: "lan", peer: ble.descriptor.peer)
    owner.available(ble)
    try await offer(owner, ble, size: 100_000)
    guard case .incomingOffer(let batch) = owner.state else { return XCTFail("Missing offer") }
    await owner.acceptIncomingOffer(destination: tempDir)
    owner.available(lan)
    for index in 0..<8 {
      _ = await owner.handle(try TransferMessage.chunk(batch: batch.idString, file: batch.files[0].idString,
        offset: Int64(index * 3072), data: Data(repeating: 0, count: 3072)).encode(), on: ble.descriptor)
    }
    owner.cancelTransfer(local: false)
    try await offer(owner, lan, size: 1)
    let next = owner.state
    try await Task.sleep(for: .milliseconds(30))
    XCTAssertEqual(owner.state, next)
    XCTAssertFalse(lan.sentData.compactMap { try? TransferMessage.decode($0) }.contains { $0.kind == 6 })
    XCTAssertFalse(ble.sentData.compactMap { try? TransferMessage.decode($0) }.contains { $0.kind == 6 })
    owner.dismiss()
  }

  func testLateAcceptFailureCannotFailTheNextOffer() async throws {
    let owner = MacTransferModel(), channel = MockSecuredChannel()
    owner.available(channel)
    try await offer(owner, channel, size: 1)
    var release: CheckedContinuation<Void, Never>?
    channel.onSendData = { bytes in
      if try TransferMessage.decode(bytes)?.kind == 3 {
        await withCheckedContinuation { release = $0 }
        throw SessionFailure.cancelled
      }
    }
    let accepting = Task { await owner.acceptIncomingOffer(destination: tempDir) }
    for _ in 0..<50 { if release != nil { break }; try await Task.sleep(for: .milliseconds(10)) }
    guard let pending = release else { accepting.cancel(); return XCTFail("Accept was not submitted") }
    owner.cancelTransfer(local: false)
    try await offer(owner, channel, size: 2)
    let next = owner.state
    pending.resume()
    await accepting.value
    XCTAssertEqual(owner.state, next)
    owner.dismiss()
  }

  func testRetiringStandbyChannelReleasesItsCapacityWaitWithoutRetainingOwner() async throws {
    var owner: MacTransferModel? = MacTransferModel()
    weak var releasedOwner = owner
    let lan = MockSecuredChannel(instance: "lan")
    let ble = MockSecuredChannel(instance: "ble", transport: "ble", peer: lan.descriptor.peer)
    var blocked = false
    ble.onSendData = { _ in blocked = true; throw SessionBackpressure() }
    owner?.available(lan)
    owner?.available(ble)
    for _ in 0..<50 { if blocked { break }; try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertTrue(blocked)
    owner?.retired(ble.descriptor)
    XCTAssertEqual(owner?.activeChannel?.descriptor, lan.descriptor)
    owner = nil
    for _ in 0..<50 { if releasedOwner == nil { break }; try await Task.sleep(for: .milliseconds(10)) }
    XCTAssertNil(releasedOwner)
  }

  func testOfferAssemblyPreservesOrderingAndRejectsConflictingDuplicates() async throws {
    let owner = MacTransferModel(), channel = MockSecuredChannel()
    owner.available(channel)
    let batch = UUID().uuidString.lowercased()
    let rows: [SessionCBOR] = (0...1).map { index in
      .array([.text(UUID().uuidString.lowercased()), .text("\(index).bin"), .integer(0), .bytes(Data(SHA256.hash(data: Data())))])
    }
    func slice(_ index: Int64, row: SessionCBOR? = nil) throws -> Data {
      try TransferMessage.offer(batch: batch, sliceIndex: index, totalSlices: 2, totalFiles: 2,
        totalBytes: 0, files: [row ?? rows[Int(index)]]).encode()
    }
    _ = await owner.handle(try slice(1), on: channel.descriptor)
    _ = await owner.handle(try slice(1), on: channel.descriptor)
    XCTAssertEqual(owner.state, .idle)
    _ = await owner.handle(try slice(0), on: MockSecuredChannel(instance: "other").descriptor)
    XCTAssertEqual(owner.state, .idle)
    _ = await owner.handle(try slice(0, row: rows[1]), on: channel.descriptor)
    XCTAssertEqual(owner.state, .idle)
    _ = await owner.handle(try slice(1), on: channel.descriptor)
    _ = await owner.handle(try slice(1, row: rows[0]), on: channel.descriptor)
    _ = await owner.handle(try slice(0), on: channel.descriptor)
    XCTAssertEqual(owner.state, .idle)
    _ = await owner.handle(try slice(1), on: channel.descriptor)
    guard case .incomingOffer(let offer) = owner.state else { return XCTFail("Missing complete offer") }
    XCTAssertEqual(offer.files.map(\.name), ["0.bin", "1.bin"])
    owner.dismiss()
  }

  private func offer(_ owner: MacTransferModel, _ channel: MockSecuredChannel, size: Int64 = 0) async throws {
    let digest = Data(SHA256.hash(data: Data(repeating: 0, count: Int(size))))
    let message = TransferMessage.offer(batch: UUID().uuidString.lowercased(), sliceIndex: 0,
      totalSlices: 1, totalFiles: 1, totalBytes: size,
      files: [.array([.text(UUID().uuidString.lowercased()), .text("empty.bin"), .integer(size), .bytes(digest)])])
    _ = await owner.handle(try message.encode(), on: channel.descriptor)
  }

  private func statuses(_ channel: MockSecuredChannel) -> [TransferMessage] {
    channel.sentData.compactMap { try? TransferMessage.decode($0) }.filter { $0.kind == 11 }
  }

  private func partialNames(in folder: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(".anice-") }
  }

  func testDelayedBatchCompletionCannotCleanUpReplacementOffer() async throws {
    let owner = MacTransferModel(), channel = MockSecuredChannel()
    owner.available(channel)
    defer { owner.dismiss() }
    _ = await owner.handle(try TransferMessage.capability().encode(), on: channel.descriptor)
    let source = tempDir.appendingPathComponent("source-empty.bin")
    try Data().write(to: source)
    await owner.sendFiles(urls: [source])
    guard case .waitingForPeerApproval(let batch) = owner.state else { return XCTFail("Missing offer") }
    var release: CheckedContinuation<Void, Never>?
    channel.onSendData = { bytes in
      if try TransferMessage.decode(bytes)?.kind == 8 {
        await withCheckedContinuation { release = $0 }
      }
    }
    _ = await owner.handle(try TransferMessage.accept(batch: batch.idString, files: []).encode(), on: channel.descriptor)
    for _ in 0..<100 {
      if case .transferring = owner.state { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    let file = batch.files[0]
    _ = await owner.handle(try TransferMessage.fileResult(batch: batch.idString, file: file.idString,
      result: 0, hash: file.sha256).encode(), on: channel.descriptor)
    for _ in 0..<100 { if release != nil { break }; try await Task.sleep(for: .milliseconds(5)) }
    let pending = try XCTUnwrap(release)
    owner.cancelTransfer(local: false)
    try await offer(owner, channel, size: 1)
    let replacement = owner.state
    pending.resume()
    try await Task.sleep(for: .milliseconds(60))
    XCTAssertEqual(owner.state, replacement)
    XCTAssertNotNil(owner.pendingOffer)
  }

  func testFailedAckWaitsForExternalCapacityInsteadOfRetryingItself() async throws {
    let owner = MacTransferModel(), channel = MockSecuredChannel()
    owner.available(channel)
    defer { owner.dismiss() }
    try await offer(owner, channel, size: 100_000)
    guard case .incomingOffer(let batch) = owner.state else { return XCTFail("Missing offer") }
    var release: CheckedContinuation<Void, Never>?
    var attempts = 0
    var failed = true
    channel.onSendData = { bytes in
      if try TransferMessage.decode(bytes)?.kind == 6 {
        attempts += 1
        if attempts == 1 { await withCheckedContinuation { release = $0 } }
        // Bound the broken retry loop so a regression fails instead of hanging.
        if failed && attempts < 8 { throw CocoaError(.fileWriteUnknown) }
      }
    }
    await owner.acceptIncomingOffer(destination: tempDir)
    for index in 0..<8 {
      _ = await owner.handle(try TransferMessage.chunk(batch: batch.idString, file: batch.files[0].idString,
        offset: Int64(index * 3072), data: Data(repeating: 0, count: 3072)).encode(), on: channel.descriptor)
    }
    for _ in 0..<100 { if release != nil { break }; try await Task.sleep(for: .milliseconds(5)) }
    let pending = try XCTUnwrap(release)
    // Let the earlier ACK deadline fire while submission is still held.
    try await Task.sleep(for: .milliseconds(30))
    pending.resume()
    try await Task.sleep(for: .milliseconds(60))
    XCTAssertEqual(attempts, 1)
    failed = false
    owner.capacityAvailable(channel.descriptor)
    for _ in 0..<100 { if attempts >= 2 { break }; try await Task.sleep(for: .milliseconds(5)) }
    XCTAssertEqual(attempts, 2)
  }

  func testCancellationRemovesUnsealedAckWithoutDamagingNextOffer() async throws {
    let owner = MacTransferModel(), channel = MockSecuredChannel(), admission = SessionDataAdmission()
    let submitted = OSAllocatedUnfairLock(initialState: false)
    let release = OSAllocatedUnfairLock<CheckedContinuation<Void, Never>?>(initialState: nil)
    let active = Task {
      try await admission.run(bulk: true) {
        await withCheckedContinuation { continuation in
          release.withLock { $0 = continuation }
        }
      }
    }
    do {
      for _ in 0..<200 { if release.withLock({ $0 != nil }) { break }; try await Task.sleep(for: .milliseconds(5)) }
      let pending = try XCTUnwrap(release.withLock { $0 })
      owner.available(channel)
      try await offer(owner, channel, size: 100_000)
      guard case .incomingOffer(let batch) = owner.state else { throw SessionFailure.state }
      channel.onSendData = { bytes in
        if try TransferMessage.decode(bytes)?.kind == 6 {
          try await admission.run(bulk: false) { submitted.withLock { $0 = true } }
        }
      }
      await owner.acceptIncomingOffer(destination: tempDir)
      for index in 0..<8 {
        _ = await owner.handle(try TransferMessage.chunk(batch: batch.idString, file: batch.files[0].idString,
          offset: Int64(index * 3072), data: Data(repeating: 0, count: 3072)).encode(), on: channel.descriptor)
      }
      for _ in 0..<200 { if await admission.pendingCount == 1 { break }; try await Task.sleep(for: .milliseconds(5)) }
      let waiting = await admission.pendingCount
      XCTAssertEqual(waiting, 1)
      owner.cancelTransfer(local: false)
      for _ in 0..<200 { if await admission.pendingCount == 0 { break }; try await Task.sleep(for: .milliseconds(5)) }
      let remaining = await admission.pendingCount
      XCTAssertEqual(remaining, 0)
      XCTAssertEqual(owner.state, .cancelled)
      try await offer(owner, channel, size: 1)
      let next = owner.state
      release.withLock { $0 = nil }; pending.resume(); try await active.value
      XCTAssertFalse(submitted.withLock { $0 }, "Cancelled transfer ACK must not acquire a nonce later")
      XCTAssertEqual(owner.state, next)
    } catch {
      let pending = release.withLock { value in let pending = value; value = nil; return pending }
      pending?.resume()
      active.cancel(); _ = try? await active.value
      owner.dismiss(); throw error
    }
    owner.dismiss()
  }

  func testFailedFinalizationCannotReportSuccess() async throws {
    let owner = MacTransferModel(), channel = MockSecuredChannel()
    owner.available(channel)
    try await offer(owner, channel, size: 1)
    guard case .incomingOffer(let batch) = owner.state else { return XCTFail("Missing offer") }
    await owner.acceptIncomingOffer(destination: tempDir)
    let partial = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil).first { $0.lastPathComponent.hasPrefix(".anice-") })
    try FileManager.default.removeItem(at: partial)
    _ = await owner.handle(try TransferMessage.chunk(batch: batch.idString, file: batch.files[0].idString, offset: 0, data: Data([0])).encode(), on: channel.descriptor)
    guard case .failed = owner.state else { return XCTFail("Finalization error ignored") }
    XCTAssertFalse(FileManager.default.fileExists(atPath: tempDir.appendingPathComponent("empty.bin").path))
    XCTAssertFalse(channel.sentData.compactMap { try? TransferMessage.decode($0) }.contains { $0.kind == 7 && $0.number(2) == 0 })
  }

  func testInconsistentTotalsAndRetiredChannelCannotPresentOffer() async throws {
    let owner = MacTransferModel(), channel = MockSecuredChannel()
    owner.available(channel)
    let message = TransferMessage.offer(batch: UUID().uuidString.lowercased(), sliceIndex: 0, totalSlices: 1,
      totalFiles: 1, totalBytes: 2, files: [.array([.text(UUID().uuidString.lowercased()), .text("a"), .integer(1), .bytes(Data(repeating: 0, count: 32))])])
    _ = await owner.handle(try message.encode(), on: channel.descriptor)
    XCTAssertEqual(owner.state, .idle)
    let handlingResult3 = await owner.handle(try message.encode(), on: MockSecuredChannel(instance: "retired").descriptor)
    XCTAssertEqual(handlingResult3, .discarded)
    XCTAssertEqual(owner.state, .idle)
  }

  func testLegacyPeerCannotStartTransferWithoutCapability() async throws {
    let owner = MacTransferModel(), channel = MockSecuredChannel()
    owner.available(channel)
    let source = tempDir.appendingPathComponent("a")
    try Data([1]).write(to: source)
    await owner.sendFiles(urls: [source])
    guard case .failed = owner.state else { return XCTFail("Legacy peer accepted") }
    XCTAssertFalse(channel.sentData.compactMap { try? TransferMessage.decode($0) }.contains { $0.kind == 2 })
  }

  func testEmptyFileCompletesAndPreservesUnrelatedPartial() async throws {
    let owner = MacTransferModel(), channel = MockSecuredChannel()
    owner.available(channel)
    _ = await owner.handle(try TransferMessage.capability().encode(), on: channel.descriptor)
    try await offer(owner, channel)
    let unrelated = tempDir.appendingPathComponent("empty.bin.anice-part")
    try Data("keep".utf8).write(to: unrelated)
    await owner.acceptIncomingOffer(destination: tempDir)
    for _ in 0..<50 { if case .completed = owner.state { break }; try await Task.sleep(for: .milliseconds(10)) }
    guard case .completed = owner.state else { return XCTFail("Empty file did not complete") }
    XCTAssertEqual(try Data(contentsOf: tempDir.appendingPathComponent("empty.bin")), Data())
    XCTAssertEqual(try Data(contentsOf: unrelated), Data("keep".utf8))
  }

  func testFailedDestinationLeavesOfferPendingForRecovery() async throws {
    let owner = MacTransferModel(), channel = MockSecuredChannel()
    owner.available(channel)
    _ = await owner.handle(try TransferMessage.capability().encode(), on: channel.descriptor)
    try await offer(owner, channel)
    let blocked = tempDir.appendingPathComponent("not-a-folder")
    try Data("keep".utf8).write(to: blocked)
    await owner.acceptIncomingOffer(destination: blocked)
    guard case .incomingOffer = owner.state else { return XCTFail("Offer should remain available while the folder is repaired") }
    XCTAssertNotNil(owner.receiveDestinationError)
    let messages = channel.sentData.compactMap { try? TransferMessage.decode($0) }
    XCTAssertFalse(messages.contains { $0.kind == 3 || $0.kind == 7 && $0.number(2) == 0 })
    XCTAssertEqual(try Data(contentsOf: blocked), Data("keep".utf8))
  }

  func testUnrelatedCancelAndBatchResultCannotCompleteCurrentOffer() async throws {
    let owner = MacTransferModel(), channel = MockSecuredChannel()
    owner.available(channel)
    _ = await owner.handle(try TransferMessage.capability().encode(), on: channel.descriptor)
    try await offer(owner, channel, size: 1)
    let before = owner.state
    _ = await owner.handle(try TransferMessage.batchResult(batch: UUID().uuidString.lowercased(), result: 0).encode(), on: channel.descriptor)
    _ = await owner.handle(try TransferMessage.cancel(batch: UUID().uuidString.lowercased()).encode(), on: channel.descriptor)
    XCTAssertEqual(owner.state, before)
  }

  func testOfferAcceptStreamAndVerifyBatch() async throws { try await verifyBatch(transport: "lan") }

  func testBLEFallbackStreamsAndVerifiesBatch() async throws { try await verifyBatch(transport: "ble") }



  func testSlowLanCreditBoundsSubmittedBytesAndRejectsInvalidAcknowledgements() async throws {
    let owner = MacTransferModel(), channel = MockSecuredChannel(maximumDataBytes: 262144)
    owner.available(channel)
    defer { owner.dismiss() }
    _ = await owner.handle(try TransferMessage.capability(version: 3, maxChunkBytes: 262016, maxWindow: 8).encode(maximumChunkBytes: 262016), on: channel.descriptor)
    let source = tempDir.appendingPathComponent("credit.bin")
    try Data(repeating: 0, count: 8 * 262016 + 7).write(to: source)
    func chunks() -> [TransferMessage] {
      channel.sentData.compactMap { try? TransferMessage.decode($0, maximumChunkBytes: 262016) }.filter { $0.kind == 5 }
    }
    await owner.sendFiles(urls: [source])
    guard case .waitingForPeerApproval(let batch) = owner.state else { return XCTFail("Missing offer") }
    _ = await owner.handle(try TransferMessage.accept(batch: batch.idString, files: []).encode(), on: channel.descriptor)
    for _ in 0..<300 { if !chunks().isEmpty { break }; try await Task.sleep(for: .milliseconds(10)) }
    try await Task.sleep(for: .milliseconds(150))
    XCTAssertEqual(chunks().count, 1, "Only one small record precedes confirmed progress")
    XCTAssertEqual(chunks().first?.bytes(3).count, 4096)
    _ = await owner.handle(try TransferMessage.ack(batch: batch.idString, file: batch.files[0].idString, written: 4096).encode(), on: channel.descriptor)
    for _ in 0..<300 { if chunks().count >= 3 { break }; try await Task.sleep(for: .milliseconds(10)) }
    _ = await owner.handle(try TransferMessage.ack(batch: batch.idString, file: batch.files[0].idString, written: 4097).encode(), on: channel.descriptor)
    try await Task.sleep(for: .milliseconds(60))
    XCTAssertEqual(chunks().count, 3, "Partial ACK cannot admit a whole chunk beyond the byte budget")
    _ = await owner.handle(try TransferMessage.ack(batch: batch.idString, file: batch.files[0].idString, written: 9 * 262016 + 1).encode(), on: channel.descriptor)
    try await Task.sleep(for: .milliseconds(60))
    XCTAssertEqual(chunks().count, 3, "Unsubmitted bytes cannot grant credit")
    _ = await owner.handle(try TransferMessage.ack(batch: batch.idString, file: batch.files[0].idString, written: 69632).encode(), on: channel.descriptor)
    for _ in 0..<300 { if chunks().count >= 4 { break }; try await Task.sleep(for: .milliseconds(10)) }
    try await Task.sleep(for: .milliseconds(60))
    XCTAssertEqual(chunks().count, 4)
    XCTAssertEqual(chunks().map { $0.bytes(3).count }, [4096, 65536, 65536, 65536])
    XCTAssertEqual(chunks().map { $0.number(2) }, [0, 4096, 69632, 135168])
    XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
  }

  func testRequestedLanWaitsAndReceivesTheOffer() async throws {
    let owner = MacTransferModel()
    let ble = MockSecuredChannel(instance: "ble-token", transport: "ble")
    let lan = MockSecuredChannel(instance: "lan-token", transport: "lan", maximumDataBytes: 262144,
      peer: ble.descriptor.peer)
    owner.available(ble)
    defer { owner.dismiss() }
    _ = await owner.handle(try TransferMessage.capability().encode(), on: ble.descriptor)
    let source = tempDir.appendingPathComponent("lan-wait.bin")
    try Data(repeating: 0, count: 4096).write(to: source)
    let lanCapability = try TransferMessage.capability(version: 3, maxChunkBytes: 262016, maxWindow: 8)
      .encode(maximumChunkBytes: 262016)
    var demands = 0
    owner.onLanRequired = {
      demands += 1
      Task { @MainActor in
        try? await Task.sleep(for: .milliseconds(20))
        owner.available(lan)
        _ = await owner.handle(lanCapability, on: lan.descriptor)
      }
      return true
    }
    await owner.sendFiles(urls: [source])
    guard case .waitingForPeerApproval = owner.state else { return XCTFail("Missing offer after LAN rendezvous") }
    XCTAssertEqual(demands, 1)
    XCTAssertEqual(owner.activeChannel?.descriptor.transport, "lan")
    XCTAssertTrue(lan.sentData.contains { (try? TransferMessage.decode($0))?.kind == 2 })
    XCTAssertFalse(ble.sentData.contains { (try? TransferMessage.decode($0))?.kind == 2 })
  }

  func testRendezvousDismissalCannotStartAnOffer() async throws {
    let owner = MacTransferModel()
    let ble = MockSecuredChannel(instance: "ble-token", transport: "ble")
    owner.available(ble)
    _ = await owner.handle(try TransferMessage.capability().encode(), on: ble.descriptor)
    owner.onLanRequired = { true }
    let source = tempDir.appendingPathComponent("cancel-wait.bin")
    try Data([1]).write(to: source)
    let send = Task { await owner.sendFiles(urls: [source]) }
    await Task.yield()
    owner.dismiss()
    await send.value
    XCTAssertFalse(ble.sentData.contains { (try? TransferMessage.decode($0))?.kind == 2 })
    guard case .idle = owner.state else { return XCTFail("Dismissed send restarted") }
  }
  func testFreshSendUsesTheUserDemandPathWithoutGivingRecoveryTheSameOverride() async throws {
    let owner = MacTransferModel(), ble = MockSecuredChannel(transport: "ble")
    owner.available(ble)
    _ = await owner.handle(try TransferMessage.capability().encode(), on: ble.descriptor)
    var sends = 0, recovery = 0
    owner.onDemandLanConnection = { sends += 1; return false }
    owner.onLanRequired = { recovery += 1; return false }
    let source = tempDir.appendingPathComponent("demand-notice.bin")
    try Data([1]).write(to: source)
    defer { owner.dismiss() }
    await owner.sendFiles(urls: [source])
    XCTAssertEqual(sends, 1)
    XCTAssertEqual(recovery, 0)
    XCTAssertEqual(owner.activeChannel?.descriptor, ble.descriptor)
    XCTAssertTrue(owner.routeNotice?.contains("slower") == true)
    guard case .waitingForPeerApproval = owner.state else { return XCTFail("Bluetooth offer did not start") }
    owner.connectLanForTransfer()
    XCTAssertEqual(sends, 2)
    XCTAssertEqual(recovery, 0)
    XCTAssertTrue(owner.routeNotice?.contains("Pause") == true)
  }

  func testCancelledRendezvousAndConcurrentSendCannotOffer() async throws {
    let owner = MacTransferModel()
    let ble = MockSecuredChannel(instance: "ble-token", transport: "ble")
    owner.available(ble)
    defer { owner.dismiss() }
    _ = await owner.handle(try TransferMessage.capability().encode(), on: ble.descriptor)
    var demands = 0
    owner.onLanRequired = { demands += 1; return true }
    let source = tempDir.appendingPathComponent("concurrent-wait.bin")
    try Data([1]).write(to: source)
    let send = Task { await owner.sendFiles(urls: [source]) }
    await Task.yield()
    await owner.sendFiles(urls: [source])
    send.cancel()
    await send.value
    XCTAssertEqual(demands, 1)
    XCTAssertFalse(ble.sentData.contains { (try? TransferMessage.decode($0))?.kind == 2 })
  }

  func testIncomingOfferCannotReplaceRendezvousPreparation() async throws {
    let owner = MacTransferModel(), ble = MockSecuredChannel(transport: "ble")
    owner.available(ble)
    defer { owner.dismiss() }
    _ = await owner.handle(try TransferMessage.capability().encode(), on: ble.descriptor)
    owner.onLanRequired = { true }
    let source = tempDir.appendingPathComponent("reserved.bin")
    try Data([1]).write(to: source)
    let send = Task { await owner.sendFiles(urls: [source]) }
    await Task.yield()
    let batch = UUID().uuidString.lowercased()
    let offer = try TransferMessage.offer(batch: batch, sliceIndex: 0, totalSlices: 1,
      totalFiles: 1, totalBytes: 0, files: [.array([.text(UUID().uuidString.lowercased()),
        .text("empty.txt"), .integer(0), .bytes(Data(SHA256.hash(data: Data())))])]).encode()
    _ = await owner.handle(offer, on: ble.descriptor)
    XCTAssertNil(owner.pendingOffer)
    send.cancel()
    await send.value
    let lan = MockSecuredChannel(transport: "lan", peer: ble.descriptor.peer)
    owner.available(lan)
    _ = await owner.handle(try TransferMessage.capability().encode(), on: lan.descriptor)
    XCTAssertFalse(lan.sentData.contains { (try? TransferMessage.decode($0))?.kind == 2 })
    XCTAssertFalse(ble.sentData.contains { (try? TransferMessage.decode($0))?.kind == 2 })
  }

  func testRendezvousRouteLossCannotRedirectPreparationToAnotherPeer() async throws {
    let owner = MacTransferModel(), ble = MockSecuredChannel(transport: "ble")
    let other = MockSecuredChannel(transport: "lan")
    owner.available(ble)
    defer { owner.dismiss() }
    _ = await owner.handle(try TransferMessage.capability().encode(), on: ble.descriptor)
    let entered = expectation(description: "Preparation owns rendezvous")
    owner.onLanRequired = { entered.fulfill(); return true }
    let source = tempDir.appendingPathComponent("peer-bound.bin")
    try Data([1]).write(to: source)
    let send = Task { await owner.sendFiles(urls: [source]) }
    await fulfillment(of: [entered], timeout: 1)
    owner.retired(ble.descriptor)
    owner.available(other)
    _ = await owner.handle(try TransferMessage.capability().encode(), on: other.descriptor)
    await send.value
    XCTAssertFalse(other.sentData.contains { (try? TransferMessage.decode($0))?.kind == 2 })
    XCTAssertFalse(ble.sentData.contains { (try? TransferMessage.decode($0))?.kind == 2 })
    XCTAssertFalse(owner.preparing)
    guard case .failed = owner.state else { return XCTFail("Lost route did not release preparation") }
    owner.onLanRequired = { false }
    owner.available(ble)
    _ = await owner.handle(try TransferMessage.capability().encode(), on: ble.descriptor)
    await owner.sendFiles(urls: [source])
    XCTAssertTrue(ble.sentData.contains { (try? TransferMessage.decode($0))?.kind == 2 })
  }

  func testIncapableLanDoesNotHideBluetooth() async throws {
    let owner = MacTransferModel()
    let ble = MockSecuredChannel(instance: "ble-token", transport: "ble")
    let lan = MockSecuredChannel(instance: "lan-token", transport: "lan", peer: ble.descriptor.peer)
    owner.available(ble)
    _ = await owner.handle(try TransferMessage.capability().encode(), on: ble.descriptor)
    owner.available(lan)
    defer { owner.dismiss() }
    let source = tempDir.appendingPathComponent("ble-fallback.bin")
    try Data([1]).write(to: source)
    await owner.sendFiles(urls: [source])
    XCTAssertTrue(ble.sentData.contains { (try? TransferMessage.decode($0))?.kind == 2 })
    XCTAssertFalse(lan.sentData.contains { (try? TransferMessage.decode($0))?.kind == 2 })
  }

  func testLargerLanChunksStreamAcrossCreditWindows() async throws { try await verifyBatch(transport: "lan", maximumChunkBytes: 262016) }

  func testDirectionAndFinalizationAreObservableAcrossAFullRoundTrip() async throws {
    let capability = try TransferMessage.capability().encode(maximumChunkBytes: 3072)
    let sender = MacTransferModel()
    let receiver = MacTransferModel()

    let senderChannel = MockSecuredChannel(transport: "lan", deviceName: "MacBook", maximumDataBytes: 4000)
    let receiverChannel = MockSecuredChannel(transport: "lan", deviceName: "Phone", maximumDataBytes: 4000)

    sender.available(senderChannel)
    _ = await sender.handle(capability, on: senderChannel.descriptor)
    receiver.available(receiverChannel)
    _ = await receiver.handle(capability, on: receiverChannel.descriptor)

    senderChannel.onSendData = { data in _ = await receiver.handle(data, on: receiverChannel.descriptor) }
    receiverChannel.onSendData = { data in _ = await sender.handle(data, on: senderChannel.descriptor) }

    // No batch exists yet, so neither side may claim a direction.
    XCTAssertFalse(sender.receiving)
    XCTAssertFalse(receiver.receiving)

    let testData = Data((0..<12288).map { UInt8($0 % 251) })
    let testFileURL = tempDir.appendingPathComponent("direction.bin")
    try testData.write(to: testFileURL)

    await sender.sendFiles(urls: [testFileURL])

    guard case .incomingOffer = receiver.state else {
      XCTFail("Expected incomingOffer on receiver, got \(receiver.state)")
      return
    }
    XCTAssertFalse(receiver.receiving, "An unapproved offer must not claim the receiving direction")

    let destFolder = tempDir.appendingPathComponent("downloads")
    try FileManager.default.createDirectory(at: destFolder, withIntermediateDirectories: true)
    await receiver.acceptIncomingOffer(destination: destFolder)
    XCTAssertTrue(receiver.receiving, "Receiver must report the receiving direction")

    var completed = false
    for _ in 0..<50 {
      if case .completed = receiver.state, case .completed = sender.state {
        completed = true
        break
      }
      try await Task.sleep(nanoseconds: 20_000_000)
    }
    XCTAssertTrue(completed, "Transfer did not complete in time")

    // The completed panel still reports which way the files moved, so the direction has to outlive
    // the cleanup that runs immediately after the completed state is published.
    XCTAssertTrue(receiver.receiving, "Receiver lost its direction at completion")
    XCTAssertFalse(sender.receiving, "Sender claimed the receiving direction")
    XCTAssertFalse(receiver.finalizing, "Finalization outlived the batch")
    XCTAssertFalse(sender.finalizing)

    receiver.dismiss()
    XCTAssertFalse(receiver.receiving, "Dismiss must clear the recorded direction")
  }

  private func verifyBatch(transport: String, maximumChunkBytes: Int = 3072) async throws {
    let maximumDataBytes = maximumChunkBytes > 3072 ? 262144 : 4000
    let capabilityVersion: Int64 = maximumChunkBytes > 131072 ? 3 : maximumChunkBytes > 3072 ? 2 : 1
    let capability = try TransferMessage.capability(version: capabilityVersion, maxChunkBytes: Int64(maximumChunkBytes), maxWindow: maximumChunkBytes > 3072 ? 8 : 64).encode(maximumChunkBytes: maximumChunkBytes)
    let sender = MacTransferModel()
    let receiver = MacTransferModel()

    let senderChannel = MockSecuredChannel(transport: transport, deviceName: "MacBook", maximumDataBytes: maximumDataBytes)
    let receiverChannel = MockSecuredChannel(transport: transport, deviceName: "Phone", maximumDataBytes: maximumDataBytes)

    sender.available(senderChannel)

    _ = await sender.handle(capability, on: senderChannel.descriptor)
    receiver.available(receiverChannel)
    _ = await receiver.handle(capability, on: receiverChannel.descriptor)

    // Route messages between sender and receiver
    senderChannel.onSendData = { data in
      _ = await receiver.handle(data, on: receiverChannel.descriptor)
    }
    receiverChannel.onSendData = { data in
      _ = await sender.handle(data, on: senderChannel.descriptor)
    }

    // Create a 10 KiB test file
    let testData = Data((0..<(maximumChunkBytes > 3072 ? 2097169 : 10240)).map { UInt8($0 % 251) })
    let testFileURL = tempDir.appendingPathComponent("sample.bin")
    try testData.write(to: testFileURL)

    // Send file
    await sender.sendFiles(urls: [testFileURL])

    // Receiver should have incoming offer
    guard case .incomingOffer(let batch) = receiver.state else {
      XCTFail("Expected incomingOffer on receiver, got \(receiver.state)")
      return
    }
    XCTAssertEqual(batch.files.count, 1)
    XCTAssertEqual(batch.files[0].name, "sample.bin")
    XCTAssertEqual(batch.files[0].size, Int64(testData.count))

    // Accept offer on receiver
    let destFolder = tempDir.appendingPathComponent("downloads")
    try FileManager.default.createDirectory(at: destFolder, withIntermediateDirectories: true)

    await receiver.acceptIncomingOffer(destination: destFolder)

    // Wait briefly for transfer task to stream and complete
    var completed = false
    for _ in 0..<500 {
      if case .completed = receiver.state, case .completed = sender.state {
        completed = true
        break
      }
      try await Task.sleep(nanoseconds: 20_000_000)
    }

    XCTAssertTrue(completed, "Transfer did not complete in time")

    // Verify received file on disk
    let receivedFileURL = destFolder.appendingPathComponent("sample.bin")
    XCTAssertTrue(FileManager.default.fileExists(atPath: receivedFileURL.path))
    let receivedData = try Data(contentsOf: receivedFileURL)
    XCTAssertEqual(receivedData, testData)

    // Ensure .anice-part file was cleaned up
    let partURL = destFolder.appendingPathComponent("sample.bin.anice-part")
    XCTAssertFalse(FileManager.default.fileExists(atPath: partURL.path))
  }

  func testAdversarialHashMismatchFailsAndDeletesPartialFile() async throws {
    let receiver = MacTransferModel()
    let receiverChannel = MockSecuredChannel(deviceName: "Phone")
    receiver.available(receiverChannel)
    _ = await receiver.handle(try TransferMessage.capability().encode(), on: receiverChannel.descriptor)

    let batchId = UUID().uuidString.lowercased()
    let fileId = UUID().uuidString.lowercased()
    let correctHash = Data(SHA256.hash(data: Data([1, 2, 3, 4])))

    // Send offer
    let offer = TransferMessage.offer(
      batch: batchId,
      sliceIndex: 0,
      totalSlices: 1,
      totalFiles: 1,
      totalBytes: 4,
      files: [
        SessionCBOR.array([
          .text(fileId),
          .text("corrupted.bin"),
          .integer(4),
          .bytes(correctHash)
        ])
      ]
    )
    _ = await receiver.handle(try offer.encode(), on: receiverChannel.descriptor)

    guard case .incomingOffer = receiver.state else {
      XCTFail("Receiver did not enter incomingOffer")
      return
    }

    let destFolder = tempDir.appendingPathComponent("downloads")
    try FileManager.default.createDirectory(at: destFolder, withIntermediateDirectories: true)
    await receiver.acceptIncomingOffer(destination: destFolder)

    // Corrupted chunk data: [1, 2, 3, 99] instead of [1, 2, 3, 4]
    let corruptedChunk = TransferMessage.chunk(
      batch: batchId,
      file: fileId,
      offset: 0,
      data: Data([1, 2, 3, 99])
    )
    _ = await receiver.handle(try corruptedChunk.encode(), on: receiverChannel.descriptor)

    // Wait for failure
    guard case .failed(let reason) = receiver.state else {
      XCTFail("Expected failure on corrupted chunk, got \(receiver.state)")
      return
    }
    XCTAssertTrue(reason.contains("Hash mismatch") || reason.contains("mismatch"))

    // Destination file should NOT exist
    let targetURL = destFolder.appendingPathComponent("corrupted.bin")
    XCTAssertFalse(FileManager.default.fileExists(atPath: targetURL.path))

    // Part file should have been deleted
    let partURL = destFolder.appendingPathComponent("corrupted.bin.anice-part")
    XCTAssertFalse(FileManager.default.fileExists(atPath: partURL.path))
  }

  func testRejectOfferReturnsToIdle() async throws {
    let receiver = MacTransferModel()
    let receiverChannel = MockSecuredChannel(deviceName: "Phone")
    receiver.available(receiverChannel)
    _ = await receiver.handle(try TransferMessage.capability().encode(), on: receiverChannel.descriptor)

    let batchId = UUID().uuidString.lowercased()
    let fileId = UUID().uuidString.lowercased()

    let offer = TransferMessage.offer(
      batch: batchId,
      sliceIndex: 0,
      totalSlices: 1,
      totalFiles: 1,
      totalBytes: 100,
      files: [
        SessionCBOR.array([
          .text(fileId),
          .text("declined.bin"),
          .integer(100),
          .bytes(Data(repeating: 0xaa, count: 32))
        ])
      ]
    )
    _ = await receiver.handle(try offer.encode(), on: receiverChannel.descriptor)

    XCTAssertTrue(receiver.state != .idle)
    await receiver.rejectIncomingOffer(reason: 0)
    XCTAssertEqual(receiver.state, .idle)
  }

  func testLocalCancellationCleansUp() async throws {
    let receiver = MacTransferModel()
    let receiverChannel = MockSecuredChannel(deviceName: "Phone")
    receiver.available(receiverChannel)
    _ = await receiver.handle(try TransferMessage.capability().encode(), on: receiverChannel.descriptor)

    let batchId = UUID().uuidString.lowercased()
    let fileId = UUID().uuidString.lowercased()

    let offer = TransferMessage.offer(
      batch: batchId,
      sliceIndex: 0,
      totalSlices: 1,
      totalFiles: 1,
      totalBytes: 100,
      files: [
        SessionCBOR.array([
          .text(fileId),
          .text("cancelled.bin"),
          .integer(100),
          .bytes(Data(repeating: 0xaa, count: 32))
        ])
      ]
    )
    _ = await receiver.handle(try offer.encode(), on: receiverChannel.descriptor)

    let destFolder = tempDir.appendingPathComponent("downloads")
    try FileManager.default.createDirectory(at: destFolder, withIntermediateDirectories: true)
    await receiver.acceptIncomingOffer(destination: destFolder)

    // Send partial chunk
    let chunk = TransferMessage.chunk(batch: batchId, file: fileId, offset: 0, data: Data([1, 2, 3]))
    _ = await receiver.handle(try chunk.encode(), on: receiverChannel.descriptor)

    // Now cancel
    receiver.cancelTransfer(local: true)
    XCTAssertEqual(receiver.state, .cancelled)

    // Part file should be deleted
    let partURL = destFolder.appendingPathComponent("cancelled.bin.anice-part")
    XCTAssertFalse(FileManager.default.fileExists(atPath: partURL.path))
  }

  func testCumulativeCreditFlowControlWindow() async throws {
    let sender = MacTransferModel()
    let senderChannel = MockSecuredChannel(deviceName: "MacBook")
    sender.available(senderChannel)
    _ = await sender.handle(try TransferMessage.capability().encode(), on: senderChannel.descriptor)

    // Create 250,000 byte file (requires > 64 chunks of 3072 bytes)
    let totalSize: Int64 = 250_000
    let testData = Data((0..<Int(totalSize)).map { UInt8($0 % 241) })
    let testFileURL = tempDir.appendingPathComponent("large.bin")
    try testData.write(to: testFileURL)

    var sentChunkCount = 0
    var sentPayloadBytes: Int64 = 0
    let windowReached = expectation(description: "Sender reaches the 64-chunk credit boundary")
    let payloadSent = expectation(description: "Sender submits the complete file after credit is granted")
    var batchIdStr = ""
    var fileIdStr = ""

    senderChannel.onSendData = { data in
      guard let msg = try? TransferMessage.decode(data) else { return }
      if msg.kind == 2 {
        batchIdStr = msg.string(0)
        if case .array(let files) = msg.fields[5], let first = files.first, case .array(let row) = first {
          if case .text(let fid) = row[0] { fileIdStr = fid }
        }
      } else if msg.kind == 5 {
        sentChunkCount += 1
        sentPayloadBytes += Int64(msg.bytes(3).count)
        if sentChunkCount == 64 { windowReached.fulfill() }
        if sentPayloadBytes == totalSize { payloadSent.fulfill() }
      }
    }

    await sender.sendFiles(urls: [testFileURL])
    XCTAssertFalse(batchIdStr.isEmpty)

    // Peer accepts
    let acceptMsg = TransferMessage.accept(batch: batchIdStr, files: [])
    _ = await sender.handle(try acceptMsg.encode(), on: senderChannel.descriptor)

    // Wait for actual submission, not a scheduler-dependent polling iteration.
    await fulfillment(of: [windowReached], timeout: 0.5)

    XCTAssertEqual(sentChunkCount, 64, "Sender should pause at exactly 64 chunks before receiving ack")

    _ = await sender.handle(try TransferMessage.ack(batch: UUID().uuidString.lowercased(), file: fileIdStr, written: Int64.max).encode(), on: senderChannel.descriptor)
    _ = await sender.handle(try TransferMessage.ack(batch: batchIdStr, file: fileIdStr, written: totalSize + 1).encode(), on: senderChannel.descriptor)
    _ = await sender.handle(try TransferMessage.batchResult(batch: batchIdStr, result: 0).encode(), on: senderChannel.descriptor)
    let fileRes = TransferMessage.fileResult(batch: batchIdStr, file: fileIdStr, result: 0, hash: Data(SHA256.hash(data: testData)))
    _ = await sender.handle(try fileRes.encode(), on: senderChannel.descriptor)
    try await Task.sleep(for: .milliseconds(30))
    XCTAssertEqual(sentChunkCount, 64, "Wrong/future ACK cannot release credit")
    if case .completed = sender.state { XCTFail("A premature receipt must not complete an unsent file") }

    // Send ack for 64 chunks
    let ack = TransferMessage.ack(batch: batchIdStr, file: fileIdStr, written: 64 * 3072)
    _ = await sender.handle(try ack.encode(), on: senderChannel.descriptor)

    // A successful receipt is valid only after every byte was submitted.
    await fulfillment(of: [payloadSent], timeout: 0.5)

    XCTAssertGreaterThan(sentChunkCount, 64, "Sender should have resumed sending after receiving ack")
    XCTAssertEqual(sentChunkCount, 82, "The full 250,000-byte file requires 82 chunks")
    XCTAssertEqual(sentPayloadBytes, totalSize)

    // Send file-result and batch-result to finish
    _ = await sender.handle(try fileRes.encode(), on: senderChannel.descriptor)
    let batchRes = TransferMessage.batchResult(batch: batchIdStr, result: 0)
    _ = await sender.handle(try batchRes.encode(), on: senderChannel.descriptor)

    for _ in 0..<50 {
      if case .completed = sender.state { break }
      try await Task.sleep(for: .milliseconds(10))
    }
    XCTAssertEqual(sender.state, .completed(batchId: UUID(uuidString: batchIdStr)!, fileCount: 1, totalBytes: totalSize))
  }

  func testMultiWindowTransferWithBackpressure() async throws {
    let sender = MacTransferModel()
    let receiver = MacTransferModel()

    let senderChannel = MockSecuredChannel(deviceName: "MacBook")
    let receiverChannel = MockSecuredChannel(deviceName: "Phone")

    sender.available(senderChannel)

    _ = await sender.handle(try TransferMessage.capability().encode(), on: senderChannel.descriptor)
    receiver.available(receiverChannel)
    _ = await receiver.handle(try TransferMessage.capability().encode(), on: receiverChannel.descriptor)

    var senderAttempts = 0
    senderChannel.onSendData = { data in
      senderAttempts += 1
      if senderAttempts % 17 == 3 {
        Task { @MainActor in
          try? await Task.sleep(nanoseconds: 5_000_000)
          sender.capacityAvailable(senderChannel.descriptor)
        }
        throw SessionBackpressure()
      }
      _ = await receiver.handle(data, on: receiverChannel.descriptor)
    }

    var receiverAttempts = 0
    receiverChannel.onSendData = { data in
      receiverAttempts += 1
      if receiverAttempts % 5 == 2 {
        Task { @MainActor in
          try? await Task.sleep(nanoseconds: 5_000_000)
          receiver.capacityAvailable(receiverChannel.descriptor)
        }
        throw SessionBackpressure()
      }
      _ = await sender.handle(data, on: senderChannel.descriptor)
    }

    // 307,200 bytes = exactly 100 chunks of 3072 bytes (exceeds 64 chunk limit)
    let testData = Data((0..<307_200).map { UInt8($0 % 251) })
    let testFileURL = tempDir.appendingPathComponent("multiwindow.bin")
    try testData.write(to: testFileURL)

    await sender.sendFiles(urls: [testFileURL])

    guard case .incomingOffer(let batch) = receiver.state else {
      XCTFail("Expected incomingOffer on receiver, got \(receiver.state)")
      return
    }
    XCTAssertEqual(batch.totalBytes, 307_200)

    let destFolder = tempDir.appendingPathComponent("downloads")
    try FileManager.default.createDirectory(at: destFolder, withIntermediateDirectories: true)
    await receiver.acceptIncomingOffer(destination: destFolder)

    // Wait for transfer to complete across flow control windows
    var completed = false
    for _ in 0..<150 {
      if case .completed = receiver.state, case .completed = sender.state {
        completed = true
        break
      }
      try await Task.sleep(nanoseconds: 20_000_000)
    }

    XCTAssertTrue(completed, "Multi-window transfer did not complete in time; sender state: \(sender.state), receiver state: \(receiver.state)")

    let receivedFileURL = destFolder.appendingPathComponent("multiwindow.bin")
    XCTAssertTrue(FileManager.default.fileExists(atPath: receivedFileURL.path))
    let receivedData = try Data(contentsOf: receivedFileURL)
    XCTAssertEqual(receivedData, testData)
  }

  func testReceiverAccurateCumulativeProgressAcrossThrottleBoundaries() async throws {
    let receiver = MacTransferModel()
    let receiverChannel = MockSecuredChannel(deviceName: "Phone")
    receiver.available(receiverChannel)
    _ = await receiver.handle(try TransferMessage.capability().encode(), on: receiverChannel.descriptor)

    let batchId = UUID().uuidString.lowercased()
    let fileId = UUID().uuidString.lowercased()
    let chunkSize = 3072
    let chunkCount = 4
    let totalBytes = chunkSize * chunkCount
    let fileBytes = Data((0..<totalBytes).map { UInt8($0 % 251) })
    let fileHash = Data(SHA256.hash(data: fileBytes))

    let offer = TransferMessage.offer(
      batch: batchId,
      sliceIndex: 0,
      totalSlices: 1,
      totalFiles: 1,
      totalBytes: Int64(totalBytes),
      files: [
        SessionCBOR.array([
          .text(fileId),
          .text("rapid.bin"),
          .integer(Int64(totalBytes)),
          .bytes(fileHash)
        ])
      ]
    )
    _ = await receiver.handle(try offer.encode(), on: receiverChannel.descriptor)

    let destFolder = tempDir.appendingPathComponent("downloads")
    try FileManager.default.createDirectory(at: destFolder, withIntermediateDirectories: true)
    await receiver.acceptIncomingOffer(destination: destFolder)

    for i in 0..<chunkCount {
      let offset = i * chunkSize
      let chunkData = fileBytes.subdata(in: offset..<(offset + chunkSize))
      let chunkMsg = TransferMessage.chunk(
        batch: batchId,
        file: fileId,
        offset: Int64(offset),
        data: chunkData
      )
      _ = await receiver.handle(try chunkMsg.encode(), on: receiverChannel.descriptor)
    }

    if case .completed(_, let count, let bytes) = receiver.state {
      XCTAssertEqual(count, 1)
      XCTAssertEqual(bytes, Int64(totalBytes))
    } else if case .transferring(_, _, _, _, _, let bytes, let speed) = receiver.state {
      XCTAssertEqual(bytes, Int64(totalBytes))
      // A rate needs two observations separated in time. This burst completes inside one 100 ms UI
      // interval, so there is genuinely no rate to report, and reporting a lifetime average here is
      // exactly the drift the rolling window replaced.
      XCTAssertEqual(speed, 0)
    } else {
      XCTFail("Unexpected receiver state: \(receiver.state)")
    }

    let receivedFileURL = destFolder.appendingPathComponent("rapid.bin")
    XCTAssertTrue(FileManager.default.fileExists(atPath: receivedFileURL.path))
    XCTAssertEqual(try Data(contentsOf: receivedFileURL), fileBytes)
  }
}

final class TransferRateTests: XCTestCase {
  func testRecentSliceDecidesTheRateNotTheLifetimeAverage() {
    var rate = TransferRate(samples: 3)
    XCTAssertEqual(rate.add(0, at: 0), 0)
    XCTAssertEqual(rate.add(1048576, at: 0.1), 10485760, accuracy: 1)
    // The origin is still in the window, so this covers the whole 0.2 s observed so far.
    XCTAssertEqual(rate.add(1179648, at: 0.2), 5898240, accuracy: 1)
    // 1 MiB at t=0 has aged out: only 128 KiB across the window's 0.2 s remains, so the rate must
    // drop 16x. A lifetime average would still report 3932160 B/s here, which is the drift this
    // replaced.
    XCTAssertEqual(rate.add(1179648, at: 0.3), 655360, accuracy: 1)
    XCTAssertEqual(rate.add(1179648, at: 0.4), 0)
  }

  func testDefaultWindowKeepsBurstyConfirmationsButStillExpiresARealStall() {
    var rate = TransferRate()
    _ = rate.add(0, at: 0)
    for sample in 1...12 {
      XCTAssertEqual(rate.add(262144, at: Double(sample) * 0.25), 262144 / (Double(sample) * 0.25), accuracy: 0.001)
    }
    for sample in 13...20 { _ = rate.add(262144, at: Double(sample) * 0.25) }
    XCTAssertEqual(rate.add(262144, at: 5.25), 0)
  }

  func testAnIncompleteWindowMeasuresFromItsOldestSample() {
    var rate = TransferRate()
    XCTAssertEqual(rate.add(4096, at: 0), 0)
    // Two observations at one instant span no time and cannot yield a rate.
    XCTAssertEqual(rate.add(8192, at: 0), 0)
    XCTAssertEqual(rate.add(8192, at: 0), 0)
    // 4096 B arrived across the window's single elapsed second; the lifetime average is 8192 B/s.
    XCTAssertEqual(rate.add(8192, at: 1), 4096, accuracy: 0.001)
  }
}

final class TransferPublisherTests: XCTestCase {
  private var tempDir: URL!

  override func setUpWithError() throws {
    tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    if let tempDir { try? FileManager.default.removeItem(at: tempDir) }
  }

  private func name(_ suffix: Int) -> String { TransferPublisher.suffixed("sample.bin", suffix) }

  func testSuffixZeroIsTheNameItselfAndTheRestIsPlacedBeforeTheExtension() {
    XCTAssertEqual(TransferPublisher.suffixed("sample.bin", 0), "sample.bin")
    XCTAssertEqual(TransferPublisher.suffixed("sample.bin", 1), "sample (1).bin")
    XCTAssertEqual(TransferPublisher.suffixed("sample.bin", 12), "sample (12).bin")
    // Only the last dot separates an extension, so a compound suffix keeps its own dots.
    XCTAssertEqual(TransferPublisher.suffixed("archive.tar.gz", 4), "archive.tar (4).gz")
    XCTAssertEqual(TransferPublisher.suffixed("README", 3), "README (3)")
    // A leading dot names the file; it is not an extension separator.
    XCTAssertEqual(TransferPublisher.suffixed(".gitignore", 2), ".gitignore (2)")
  }

  func testATakenNameIsNeverOverwrittenAndPublicationStillSucceeds() throws {
    let folder = try makeFolder()
    let partial = try makePartial(in: folder)
    let taken = ["sample.bin", "sample (1).bin"]
    for takenName in taken { try Data([9, 9, 9]).write(to: folder.appendingPathComponent(takenName)) }

    try TransferPublisher.publish(partial, as: "sample.bin", in: folder)

    for takenName in taken {
      XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(takenName)), Data([9, 9, 9]))
    }
    XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(name(2))), payload)
    XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(),
                   [name(2), "sample (1).bin", "sample.bin"].sorted())
  }

  func testAVolumeWithoutHardLinksPublishesByCopying() throws {
    let folder = try makeFolder()
    let partial = try makePartial(in: folder)
    try Data([9, 9, 9]).write(to: folder.appendingPathComponent("sample.bin"))

    try TransferPublisher.publish(partial, as: "sample.bin", in: folder) { _, _ in
      errno = ENOTSUP
      return -1
    }

    XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("sample.bin")), Data([9, 9, 9]))
    XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(name(1))), payload)
    XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path),
                   "The staging partial must not survive publication")
  }

  func testARealFailureKeepsItsPosixReasonInsteadOfAnUnknownSaveError() throws {
    let folder = try makeFolder()
    let partial = try makePartial(in: folder)

    XCTAssertThrowsError(try TransferPublisher.publish(partial, as: "sample.bin", in: folder) { _, _ in
      errno = EACCES
      return -1
    }) { error in
      let failure = error as NSError
      XCTAssertEqual(failure.domain, NSPOSIXErrorDomain)
      XCTAssertEqual(failure.code, Int(EACCES))
      XCTAssertTrue(failure.localizedDescription.contains(String(cString: strerror(EACCES))))
      XCTAssertTrue(failure.localizedDescription.contains("sample.bin"))
    }
    // The verified partial survives a failed publication for recovery.
    XCTAssertEqual(try Data(contentsOf: partial), payload)
  }

  func testAFailureInsideTheCopyFallbackIsNotSwallowedAndLeavesNoTarget() throws {
    let folder = try makeFolder()
    let partial = try makePartial(in: folder)

    XCTAssertThrowsError(try TransferPublisher.publish(partial, as: "sample.bin", in: folder) { _, _ in
      // The link is refused and the staging partial vanishes before the copy can read it.
      try? FileManager.default.removeItem(at: partial)
      errno = ENOTSUP
      return -1
    })
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
  }

  /// A symlink occupying the destination name is a taken name, not a failed publication. It is
  /// reported as EEXIST or, under `O_NOFOLLOW`, as ELOOP; treating either as fatal would discard a
  /// completed, already verified transfer on exactly the volumes that take the copy path.
  func testASymlinkAtTheDestinationIsATakenNameRatherThanAFailedPublication() throws {
    let folder = try makeFolder()
    let partial = try makePartial(in: folder)
    let link = folder.appendingPathComponent("sample.bin")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "nowhere"))

    try TransferPublisher.publish(partial, as: "sample.bin", in: folder) { _, _ in
      errno = ENOTSUP
      return -1
    }

    XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(name(1))), payload)
    XCTAssertEqual(try link.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink, true)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(),
                   [name(1), "sample.bin"].sorted())
    XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path),
                   "The staging partial must not survive publication")
  }

  private let payload = Data((0..<4096).map { UInt8($0 % 251) })

  private func makeFolder() throws -> URL {
    let folder = tempDir.appendingPathComponent("downloads")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
  }

  private func makePartial(in folder: URL) throws -> URL {
    let partial = folder.appendingPathComponent(".anice-\(UUID().uuidString).part")
    try payload.write(to: partial)
    return partial
  }
}
