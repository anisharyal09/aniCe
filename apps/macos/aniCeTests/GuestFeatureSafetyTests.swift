// SPDX-License-Identifier: GPL-3.0-or-later
// Exercises guest-session safety hooks across Transfer and Clipboard models without touching primary state.
import CryptoKit
import Foundation
import XCTest
@testable import aniCe

@MainActor
final class GuestFeatureSafetyTests: XCTestCase {
  private final class FakeChannel: SecuredChannel {
    let descriptor: ChannelDescriptor
    var sent: [Data] = []

    init(peer: DeviceIdentity, transport: String = "lan") {
      self.descriptor = ChannelDescriptor(instance: UUID().uuidString, transport: transport, peer: peer, maximumDataBytes: 524416)
    }

    func sendData(_ bytes: Data) async throws {
      sent.append(bytes)
    }
  }

  private final class FakeClipboardNative: NativeClipboard {
    var automaticAccessAllowed = true
    var sample: ClipboardSample? = ClipboardSample(text: "initial", token: "t1")
    var writes: [(String, Bool)] = []
    var observeCalls: [Bool] = []
    var observer: (@MainActor () -> Void)?

    func read() -> ClipboardSample? { sample }
    func token() -> String? { sample?.token }
    func write(_ text: String, sensitive: Bool) -> Bool {
      writes.append((text, sensitive))
      sample = ClipboardSample(text: text, sensitive: sensitive, excluded: true, token: "w-\(writes.count)")
      return true
    }
    func observe(_ enabled: Bool, changed: @escaping @MainActor () -> Void) {
      observeCalls.append(enabled)
      observer = enabled ? changed : nil
    }
  }

  private func makePeer(platform: String = "android", name: String = "Guest Device") throws -> DeviceIdentity {
    let key = P256.Signing.PrivateKey()
    let pub = key.publicKey.x963Representation
    let fp = SHA256.hash(data: pub).map { String(format: "%02x", $0) }.joined()
    let obj: [String: Any] = [
      "identitySchemaVersion": 1,
      "deviceId": UUID().uuidString.lowercased(),
      "deviceName": name,
      "platform": platform,
      "algorithm": "ECDSA_P256_SHA256",
      "publicKey": pub.base64EncodedString(),
      "fingerprint": fp,
    ]
    return try DeviceIdentity.decode(JSONSerialization.data(withJSONObject: obj))
  }

  func testGuestTransferDisablesAutoReceiveBlocksDrainOffersAndTracksAuthenticatedProgress() async throws {
    let peer = try makePeer(platform: "android", name: "Guest Phone")
    let channel = FakeChannel(peer: peer)
    let autoPrefs = TransferAutoReceivePreferences(storage: nil)
    autoPrefs.setEnabled(true, for: peer)
    XCTAssertTrue(autoPrefs.enabled(for: peer))

    var accepting = true
    var progressCount = 0
    let model = MacTransferModel(
      recoveryURL: nil,
      autoReceivePreferences: autoPrefs,
      receiveDestinationPreferences: TransferReceiveDestinationPreferences(storage: nil),
      allowAutoReceive: false,
      acceptingNewOffers: { accepting },
      onAuthenticatedProgress: { progressCount += 1 })

    model.available(channel)
    _ = await model.handle(try TransferMessage.capability(version: 4, maxChunkBytes: 524288, maxWindow: 8).encode(maximumChunkBytes: 524288), on: channel.descriptor)

    let batchId = UUID()
    let fileId = UUID()
    let offer = TransferMessage.offer(
      batch: batchId.uuidString.lowercased(),
      sliceIndex: 0,
      totalSlices: 1,
      totalFiles: 1,
      totalBytes: 5,
      files: [.array([.text(fileId.uuidString.lowercased()), .text("note.txt"), .integer(5), .bytes(Data(SHA256.hash(data: Data("hello".utf8))))])])
    _ = await model.handle(try offer.encode(), on: channel.descriptor)

    if case .incomingOffer(let batch) = model.state {
      XCTAssertEqual(batch.id, batchId)
    } else {
      XCTFail("Expected incomingOffer requiring manual accept, got \(model.state)")
    }
    XCTAssertNil(model.pendingAutomaticReceive)

    // Draining: reject new incoming offer with reason 3 and block new outgoing sends.
    accepting = false
    let secondBatch = UUID()
    let secondOffer = TransferMessage.offer(
      batch: secondBatch.uuidString.lowercased(),
      sliceIndex: 0,
      totalSlices: 1,
      totalFiles: 1,
      totalBytes: 3,
      files: [.array([.text(UUID().uuidString.lowercased()), .text("other.txt"), .integer(3), .bytes(Data(SHA256.hash(data: Data("hey".utf8))))])])
    _ = await model.handle(try secondOffer.encode(), on: channel.descriptor)
    try await Task.sleep(nanoseconds: 30_000_000)

    let rejected = try channel.sent.compactMap { try TransferMessage.decode($0, maximumChunkBytes: 524288) }
      .first { $0.kind == 4 && $0.string(0) == secondBatch.uuidString.lowercased() }
    XCTAssertEqual(rejected?.number(1), 3)

    // Authenticated progress hook fires on receiver chunk write.
    let dest = FileManager.default.temporaryDirectory.appendingPathComponent("guest-recv-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dest) }
    await model.acceptIncomingOffer(destination: dest)
    try await Task.sleep(nanoseconds: 30_000_000)
    let chunk = TransferMessage.chunk(batch: batchId.uuidString.lowercased(), file: fileId.uuidString.lowercased(), offset: 0, data: Data("hello".utf8))
    _ = await model.handle(try chunk.encode(), on: channel.descriptor)
    XCTAssertEqual(progressCount, 1)

    model.cancelTransfer(local: true)

    // With no active transfer, draining still blocks new outgoing sends.
    let tmpFile = FileManager.default.temporaryDirectory.appendingPathComponent("guest-drain-\(UUID().uuidString).txt")
    try Data("abc".utf8).write(to: tmpFile)
    defer { try? FileManager.default.removeItem(at: tmpFile) }

    await model.sendFiles(urls: [tmpFile])
    if case .failed(let reason) = model.state {
      XCTAssertTrue(reason.contains("ending"))
    } else {
      XCTFail("Expected outgoing send blocked during drain, got \(model.state)")
    }
  }

  func testGuestClipboardDisablesAutomaticOpenLinkHistoryAndDrainSends() async throws {
    let peer = try makePeer(platform: "android", name: "Guest Phone")
    let channel = FakeChannel(peer: peer)
    let native = FakeClipboardNative()
    let prefs = ClipboardPreferences(storage: nil)
    prefs.set(peer, true)
    let history = ClipboardHistory(storage: nil, preferences: nil)
    var accepting = true
    var openedUrls: [URL] = []

    let model = MacClipboardModel(
      native: native,
      history: history,
      preferences: prefs,
      openURL: { url in openedUrls.append(url); return true },
      allowAutomatic: false,
      allowOpenLink: false,
      acceptingNewSends: { accepting })

    model.available(channel)
    try await Task.sleep(nanoseconds: 20_000_000)
    let initMsgs = try channel.sent.compactMap { try ClipboardMessage.decode($0) }
    XCTAssertFalse(initMsgs.contains { $0.kind == 8 })
    let settingsMsg = initMsgs.first { $0.kind == 2 }
    XCTAssertEqual(settingsMsg?.flag(1), false)

    model.setAutomatic(true)
    XCTAssertFalse(model.automatic)
    XCTAssertFalse(native.observeCalls.contains(true))
    XCTAssertNil(native.observer)

    // Incoming automatic (mode 1) and open-link (mode 2) are rejected without side effects.
    let peerEpoch = UUID().uuidString.lowercased()
    _ = await model.handle(try ClipboardMessage(kind: 1, fields: [.text(peerEpoch), .integer(65536), .integer(3072)]).encode(), on: channel.descriptor)

    let autoPayload = Data("auto-secret".utf8)
    let autoId = UUID().uuidString.lowercased()
    _ = await model.handle(try ClipboardMessage(kind: 3, fields: [
      .text(peerEpoch), .integer(1), .text(autoId), .integer(1), .bool(false),
      .integer(Int64(autoPayload.count)), .integer(1), .bytes(Data(SHA256.hash(data: autoPayload))),
    ]).encode(), on: channel.descriptor)
    XCTAssertTrue(native.writes.isEmpty)

    let linkPayload = Data("https://example.com".utf8)
    let linkId = UUID().uuidString.lowercased()
    _ = await model.handle(try ClipboardMessage(kind: 3, fields: [
      .text(peerEpoch), .integer(2), .text(linkId), .integer(2), .bool(false),
      .integer(Int64(linkPayload.count)), .integer(1), .bytes(Data(SHA256.hash(data: linkPayload))),
    ]).encode(), on: channel.descriptor)
    XCTAssertTrue(openedUrls.isEmpty)

    // Incoming manual text (mode 0) applies to pasteboard, replies result 0, and writes zero history.
    let manualPayload = Data("manual-guest-text".utf8)
    let manualId = UUID().uuidString.lowercased()
    _ = await model.handle(try ClipboardMessage(kind: 3, fields: [
      .text(peerEpoch), .integer(3), .text(manualId), .integer(0), .bool(false),
      .integer(Int64(manualPayload.count)), .integer(1), .bytes(Data(SHA256.hash(data: manualPayload))),
    ]).encode(), on: channel.descriptor)
    _ = await model.handle(try ClipboardMessage(kind: 4, fields: [.text(manualId), .integer(0), .bytes(manualPayload)]).encode(), on: channel.descriptor)
    _ = await model.handle(try ClipboardMessage(kind: 5, fields: [.text(manualId)]).encode(), on: channel.descriptor)
    try await Task.sleep(nanoseconds: 30_000_000)

    XCTAssertEqual(native.writes.last?.0, "manual-guest-text")
    XCTAssertTrue(history.entries.isEmpty)
    let ack = try channel.sent.compactMap { try ClipboardMessage.decode($0) }.first { $0.kind == 6 && $0.text(0) == manualId }
    XCTAssertEqual(ack?.number(1), 0)

    // Draining blocks new manual sends.
    accepting = false
    let sentCountBefore = channel.sent.count
    model.send(pasted: "blocked-during-drain")
    try await Task.sleep(nanoseconds: 20_000_000)
    XCTAssertEqual(channel.sent.count, sentCountBefore)
    XCTAssertTrue(model.status.contains("ending"))
  }
}
