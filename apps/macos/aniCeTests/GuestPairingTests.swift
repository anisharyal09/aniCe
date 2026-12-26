// SPDX-License-Identifier: GPL-3.0-or-later
// Verifies Guest LAN QR, 0x10 framing, domain separation, EphemeralPeerStore, and bootstrap security bounds.
import CryptoKit
import Foundation
import XCTest

@testable import aniCe

private final class CaptureBox<T>: @unchecked Sendable {
  private let lock = NSLock()
  private var items = [T]()
  func append(_ item: T) {
    lock.lock()
    defer { lock.unlock() }
    items.append(item)
  }
  var last: T? {
    lock.lock()
    defer { lock.unlock() }
    return items.last
  }
  func removeAll() {
    lock.lock()
    defer { lock.unlock() }
    items.removeAll()
  }
}

final class GuestPairingTests: XCTestCase, @unchecked Sendable {
  private func makeAndroidIdentity(
    deviceId: String = UUID().uuidString.lowercased(),
    name: String = "Guest Phone",
    publicKey: String,
    fingerprint: String
  ) throws -> DeviceIdentity {
    let obj: [String: Any] = [
      "identitySchemaVersion": 1,
      "deviceId": deviceId,
      "deviceName": name,
      "platform": "android",
      "algorithm": "ECDSA_P256_SHA256",
      "publicKey": publicKey,
      "fingerprint": fingerprint,
    ]
    return try DeviceIdentity.decode(JSONSerialization.data(withJSONObject: obj))
  }
  private func loadVectors() throws -> [String: Any] {
    let url = try XCTUnwrap(
      Bundle(for: Self.self).url(forResource: "guest-lan-vectors", withExtension: "json"))
    return try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
  }

  private func hex(_ value: String) -> Data {
    Data(
      stride(from: 0, to: value.count, by: 2).map {
        let a = value.index(value.startIndex, offsetBy: $0)
        return UInt8(value[a..<value.index(a, offsetBy: 2)], radix: 16)!
      })
  }

  func testGuestQRAndBootstrapFrameVectors() throws {
    let root = try loadVectors()
    XCTAssertEqual(root["fixtureVersion"] as? Int, 1)

    let validQR = try XCTUnwrap(root["validQR"] as? [[String: Any]])
    XCTAssertGreaterThanOrEqual(validQR.count, 5)
    for row in validQR {
      let text = try XCTUnwrap(row["text"] as? String)
      let qr = try GuestQR.decode(text)
      XCTAssertEqual(qr.text, text)
      XCTAssertEqual(Int(qr.ttlMinutes), row["ttlMinutes"] as? Int)
      XCTAssertEqual(Int(qr.bootstrapPort), row["bootstrapPort"] as? Int)
      XCTAssertEqual(Int(qr.sessionPort), row["sessionPort"] as? Int)
      XCTAssertEqual(qr.ipv4s.count, row["ipv4Count"] as? Int)
    }

    let invalidQR = try XCTUnwrap(root["invalidQR"] as? [[String: Any]])
    XCTAssertGreaterThanOrEqual(invalidQR.count, 15)
    for row in invalidQR {
      let text = try XCTUnwrap(row["text"] as? String)
      XCTAssertThrowsError(try GuestQR.decode(text), row["name"] as? String ?? "invalidQR")
    }

    let validFrames = try XCTUnwrap(root["validFrames"] as? [[String: Any]])
    XCTAssertGreaterThanOrEqual(validFrames.count, 4)
    for row in validFrames {
      let frame = hex(try XCTUnwrap(row["frameHex"] as? String))
      var framer = GuestBootstrapFramer()
      var offset = 0
      let decoded = try framer.feed(frame, offset: &offset)
      XCTAssertEqual(offset, frame.count)
      XCTAssertEqual(decoded, hex(try XCTUnwrap(row["payloadHex"] as? String)))
      try framer.end()
    }

    let invalidFrames = try XCTUnwrap(root["invalidFrames"] as? [[String: Any]])
    XCTAssertGreaterThanOrEqual(invalidFrames.count, 12)
    for row in invalidFrames {
      let frame = hex(try XCTUnwrap(row["frameHex"] as? String))
      XCTAssertThrowsError(try {
        var framer = GuestBootstrapFramer()
        var offset = 0
        while offset < frame.count {
          _ = try framer.feed(frame, offset: &offset)
        }
        try framer.end()
      }(), row["name"] as? String ?? "invalidFrame")
    }
  }

  func testGuestCryptoTraceAndCrossDomainRejection() throws {
    let root = try loadVectors()
    let qrCrypto = try XCTUnwrap(root["qrCrypto"] as? [String: Any])
    let transcript = hex(try XCTUnwrap(qrCrypto["transcriptHex"] as? String))
    let h = hex(try XCTUnwrap(qrCrypto["transcriptHashHex"] as? String))
    let bootstrapKey = hex(try XCTUnwrap(qrCrypto["bootstrapKeyHex"] as? String))
    XCTAssertEqual(PairingCodec.hash(transcript), h)

    let clientKey = try P256.KeyAgreement.PrivateKey(
      rawRepresentation: Data(repeating: 0, count: 31) + Data([1]))
    let serverKey = try P256.KeyAgreement.PrivateKey(
      rawRepresentation: Data(repeating: 0, count: 31) + Data([2]))
    let shared = try clientKey.sharedSecretFromKeyAgreement(with: serverKey.publicKey)
    let derivedBootstrap = shared.hkdfDerivedSymmetricKey(
      using: SHA256.self,
      salt: hex(try XCTUnwrap(qrCrypto["secretHex"] as? String)),
      sharedInfo: PairingCodec.fields([Data(PairingDomain.guest.qrBootstrapInfo.utf8), h]),
      outputByteCount: 32
    ).withUnsafeBytes { Data($0) }
    XCTAssertEqual(derivedBootstrap, bootstrapKey)
    XCTAssertEqual(
      PairingCodec.mac(
        PairingCodec.derive(bootstrapKey, "server-auth", h, domain: .guest), transcript),
      hex(try XCTUnwrap(qrCrypto["serverMacHex"] as? String)))
    XCTAssertEqual(
      PairingCodec.mac(
        PairingCodec.derive(bootstrapKey, "client-auth", h, domain: .guest), transcript),
      hex(try XCTUnwrap(qrCrypto["clientMacHex"] as? String)))

    let guestClient = PairingChannel(
      key: bootstrapKey, transcript: transcript, server: false, domain: .guest)
    let guestServer = PairingChannel(
      key: bootstrapKey, transcript: transcript, server: true, domain: .guest)
    let standardServer = PairingChannel(
      key: bootstrapKey, transcript: transcript, server: true, domain: .standard)

    XCTAssertEqual(guestClient.confirm(), hex(try XCTUnwrap(qrCrypto["confirmationHex"] as? String)))
    let wire = try guestClient.seal(PairingCodec.message(12))
    XCTAssertEqual(wire, hex(try XCTUnwrap(qrCrypto["encryptedApprovalHex"] as? String)))
    XCTAssertThrowsError(try standardServer.open(wire))
    XCTAssertEqual(try guestServer.open(wire), PairingCodec.message(12))

    let stdFromClient = PairingChannel(
      key: bootstrapKey, transcript: transcript, server: false, domain: .standard)
    let stdWire = try stdFromClient.seal(PairingCodec.message(12))
    XCTAssertThrowsError(
      try PairingChannel(key: bootstrapKey, transcript: transcript, server: true, domain: .guest)
        .open(stdWire))

    let clientId = Data((try XCTUnwrap(qrCrypto["clientIdentityJson"] as? String)).utf8)
    let serverId = Data((try XCTUnwrap(qrCrypto["serverIdentityJson"] as? String)).utf8)
    let ttl = UInt16(try XCTUnwrap(qrCrypto["ttlMinutes"] as? Int))
    let sessionPort = UInt16(try XCTUnwrap(qrCrypto["sessionPort"] as? Int))
    XCTAssertEqual(
      PairingCodec.guestProof(
        h, clientId, serverId, ttlMinutes: ttl, sessionPort: sessionPort, role: 1),
      hex(try XCTUnwrap(qrCrypto["clientProofInputHex"] as? String)))
    XCTAssertEqual(
      PairingCodec.guestProof(
        h, clientId, serverId, ttlMinutes: ttl, sessionPort: sessionPort, role: 2),
      hex(try XCTUnwrap(qrCrypto["serverProofInputHex"] as? String)))
    XCTAssertNotEqual(
      PairingCodec.guestProof(
        h, clientId, serverId, ttlMinutes: ttl, sessionPort: sessionPort, role: 1),
      PairingCodec.guestProof(
        h, clientId, serverId, ttlMinutes: ttl + 1, sessionPort: sessionPort, role: 1))
    XCTAssertNotEqual(
      PairingCodec.guestProof(
        h, clientId, serverId, ttlMinutes: ttl, sessionPort: sessionPort, role: 1),
      PairingCodec.guestProof(
        h, clientId, serverId, ttlMinutes: ttl, sessionPort: sessionPort + 1, role: 1))

    let pinCrypto = try XCTUnwrap(root["pinCrypto"] as? [String: Any])
    let pinHash = hex(try XCTUnwrap(pinCrypto["transcriptHashHex"] as? String))
    let pinKey = hex(try XCTUnwrap(pinCrypto["bootstrapKeyHex"] as? String))
    XCTAssertEqual(
      PairingCodec.derive(pinKey, "channel-confirm", pinHash, domain: .guest)
        .withUnsafeBytes { Data($0) },
      hex(try XCTUnwrap(pinCrypto["confirmKeyHex"] as? String)))
  }

  func testBootstrapFramerRejectsOverBudgetAndTimeout() throws {
    var time: TimeInterval = 100
    var framer = GuestBootstrapFramer(now: { time })
    var offset = 0
    XCTAssertNil(try framer.feed(Data([0x10, 0x00, 0x00]), offset: &offset))
    time += 10
    XCTAssertThrowsError(try framer.tick())

    var budgetFramer = GuestBootstrapFramer()
    let maxFrame = try GuestBootstrapFramer.encode(Data(repeating: 7, count: 4096))
    for _ in 0..<8 {
      var off = 0
      XCTAssertNotNil(try budgetFramer.feed(maxFrame, offset: &off))
    }
    var off = 0
    let ninth = try GuestBootstrapFramer.encode(Data([1, 2]))
    XCTAssertThrowsError(try budgetFramer.feed(ninth, offset: &off))
  }

  func testEphemeralStoreTTLDrainStallCapAndWipeFencing() async throws {
    let idService = IdentityService(
      storage: PairingMemoryIdentity(), deviceName: "Test Mac", tagPrefix: "guest.test.")
    let local = try await idService.publicIdentity()
    let store = EphemeralPeerStore()
    let gen0 = store.wipeGeneration
    let peer = try makeAndroidIdentity(
      name: "Guest Phone",
      publicKey: local.publicKey,
      fingerprint: local.fingerprint
    )

    store.wipe()
    let staleRecord = GuestPeerRecord(
      peer: peer, localFingerprint: local.fingerprint, ttlMinutes: 15,
      committedAtMillis: 1_000, expiresAtMillis: 901_000, sessionPort: 45124, ipv4Hints: []
    )
    XCTAssertFalse(store.commit(expectedGeneration: gen0, record: staleRecord))
    XCTAssertNil(store.current)

    let gen1 = store.wipeGeneration
    XCTAssertTrue(store.commit(expectedGeneration: gen1, record: staleRecord))
    XCTAssertEqual(store.activePeers(localFingerprint: local.fingerprint, nowMillis: 500_000).count, 1)
    XCTAssertEqual(store.evaluateExpiry(nowMillis: 900_999, transferBusy: true), .active)
    XCTAssertEqual(store.evaluateExpiry(nowMillis: 901_000, transferBusy: false), .expired)

    XCTAssertEqual(store.evaluateExpiry(nowMillis: 901_000, transferBusy: true), .enterDrain)
    XCTAssertEqual(store.evaluateExpiry(nowMillis: 910_000, transferBusy: true), .draining)
    XCTAssertEqual(store.activePeers(localFingerprint: local.fingerprint, nowMillis: 910_000).count, 1)
    // Stall at +15s expires even before +300s cap.
    XCTAssertEqual(store.evaluateExpiry(nowMillis: 916_000, transferBusy: true), .expired)
    XCTAssertTrue(store.activePeers(localFingerprint: local.fingerprint, nowMillis: 916_000).isEmpty)

    // Authenticated progress extends up to +300s cap, never past it.
    store.wipe()
    XCTAssertTrue(store.commit(expectedGeneration: store.wipeGeneration, record: staleRecord))
    XCTAssertEqual(store.evaluateExpiry(nowMillis: 901_000, transferBusy: true), .enterDrain)
    store.noteTransferProgress(nowMillis: 1_195_000)
    XCTAssertEqual(store.evaluateExpiry(nowMillis: 1_200_000, transferBusy: true), .draining)
    XCTAssertEqual(store.evaluateExpiry(nowMillis: 1_201_000, transferBusy: true), .expired)

    // Unlimited TTL (0) never expires on clock alone.
    store.wipe()
    let unlimited = GuestPeerRecord(
      peer: peer, localFingerprint: local.fingerprint, ttlMinutes: 0,
      committedAtMillis: 1_000, expiresAtMillis: nil, sessionPort: 45124, ipv4Hints: []
    )
    XCTAssertTrue(store.commit(expectedGeneration: store.wipeGeneration, record: unlimited))
    XCTAssertEqual(store.evaluateExpiry(nowMillis: 99_999_999, transferBusy: false), .active)
  }

  func testGuestPairingEngineRejectsReceiptAttemptsAndConflicts() async throws {
    let macIdentity = IdentityService(
      storage: PairingMemoryIdentity(), deviceName: "Host Mac", tagPrefix: "guest.mac.")
    let phoneIdentity = IdentityService(
      storage: PairingMemoryIdentity(), deviceName: "Guest Phone", tagPrefix: "guest.phone.")
    let macPublic = try await macIdentity.publicIdentity()
    let phoneRaw = try await phoneIdentity.publicIdentity()
    let phonePublic = try makeAndroidIdentity(
      deviceId: phoneRaw.deviceId,
      name: phoneRaw.deviceName,
      publicKey: phoneRaw.publicKey,
      fingerprint: phoneRaw.fingerprint
    )
    let store = EphemeralPeerStore()

    let sent = CaptureBox<Data>()
    let events = CaptureBox<(String, DeviceIdentity?)>()
    let engine = try await GuestPairingEngine(
      method: .qr,
      ttlMinutes: 30,
      bootstrapPort: 45123,
      sessionPort: 45124,
      ipv4s: [Data([192, 168, 1, 10])],
      identity: macIdentity,
      ephemeralStore: store,
      isConflictingPeer: { EphemeralPeerStore.isConflictingPeer($0, trustedPeers: [phonePublic], primaryPeer: nil) },
      send: { sent.append($0) },
      event: { events.append(($0, $1)) }
    )
    let maybeQR = await engine.qr
    let qr = try XCTUnwrap(maybeQR)
    XCTAssertEqual(qr.ttlMinutes, 30)

    // 5-attempt cap invalidates further hellos.
    let badHello = PairingCodec.message(3, [Data([1]), Data(repeating: 9, count: 16), Data(repeating: 0, count: 32), Data()])
    for _ in 0..<5 {
      do {
        try await engine.receive(badHello)
        XCTFail("Expected authentication failure")
      } catch PairingFailure.authentication {}
    }
    let validClientKey = P256.KeyAgreement.PrivateKey()
    let validHello = PairingCodec.message(
      3,
      [
        Data([1]),
        qr.rendezvous,
        Data(repeating: 2, count: 32),
        validClientKey.publicKey.x963Representation,
      ])
    do {
      try await engine.receive(validHello)
      XCTFail("Expected 5-attempt exhaustion")
    } catch PairingFailure.authentication {}

    // Conflicting primary/trusted peer is rejected on identity disclosure.
    let conflictEngine = try await GuestPairingEngine(
      method: .qr,
      ttlMinutes: 15,
      bootstrapPort: 45125,
      sessionPort: 45126,
      identity: macIdentity,
      ephemeralStore: store,
      isConflictingPeer: { EphemeralPeerStore.isConflictingPeer($0, trustedPeers: [], primaryPeer: phonePublic) },
      send: { sent.append($0) },
      event: { events.append(($0, $1)) }
    )
    XCTAssertTrue(EphemeralPeerStore.isConflictingFingerprint(macPublic.fingerprint, trustedPeers: [macPublic], primaryPeer: nil))
    let conflictMaybeQR = await conflictEngine.qr
    let conflictQR = try XCTUnwrap(conflictMaybeQR)
    let clientNonce = Data(repeating: 3, count: 32)
    let cKey = P256.KeyAgreement.PrivateKey()
    try await conflictEngine.receive(
      PairingCodec.message(3, [Data([1]), conflictQR.rendezvous, clientNonce, cKey.publicKey.x963Representation]))
    let serverHello = try PairingCodec.unpack(sent.last!, type: 4, count: 3)
    let serverPub = try P256.KeyAgreement.PublicKey(x963Representation: serverHello[1])
    let shared = try cKey.sharedSecretFromKeyAgreement(with: serverPub)
    let t = PairingCodec.fields([
      Data(PairingDomain.guest.transcriptPrefix.utf8),
      Data([1]),
      conflictQR.rendezvous,
      PairingCodec.number(15, bytes: 2),
      PairingCodec.number(45126, bytes: 2),
      clientNonce,
      serverHello[0],
      cKey.publicKey.x963Representation,
      serverHello[1],
    ])
    let h = PairingCodec.hash(t)
    let k = shared.hkdfDerivedSymmetricKey(
      using: SHA256.self,
      salt: conflictQR.secret,
      sharedInfo: PairingCodec.fields([Data(PairingDomain.guest.qrBootstrapInfo.utf8), h]),
      outputByteCount: 32
    ).withUnsafeBytes { Data($0) }
    try await conflictEngine.receive(
      PairingCodec.message(5, [PairingCodec.mac(PairingCodec.derive(k, "client-auth", h, domain: .guest), t)]))
    let clientChannel = PairingChannel(key: k, transcript: t, server: false, domain: .guest)
    let phoneBytes = try PairingCodec.identityBytes(phonePublic)
    do {
      try await conflictEngine.receive(try clientChannel.seal(PairingCodec.message(10, [phoneBytes])))
      XCTFail("Expected conflict rejection")
    } catch PairingFailure.authentication {}
    await conflictEngine.close()

    // Full QR handshake succeeds into EphemeralPeerStore and rejects type 13 receipt.
    sent.removeAll()
    let okEngine = try await GuestPairingEngine(
      method: .qr,
      ttlMinutes: 15,
      bootstrapPort: 45127,
      sessionPort: 45128,
      ipv4s: [Data([192, 168, 1, 20])],
      identity: macIdentity,
      ephemeralStore: store,
      send: { sent.append($0) },
      event: { events.append(($0, $1)) }
    )
    let okMaybeQR = await okEngine.qr
    let okQR = try XCTUnwrap(okMaybeQR)
    let okKey = P256.KeyAgreement.PrivateKey()
    let okClientNonce = Data(repeating: 4, count: 32)
    try await okEngine.receive(
      PairingCodec.message(3, [Data([1]), okQR.rendezvous, okClientNonce, okKey.publicKey.x963Representation]))
    let okSH = try PairingCodec.unpack(sent.last!, type: 4, count: 3)
    let okT = PairingCodec.fields([
      Data(PairingDomain.guest.transcriptPrefix.utf8),
      Data([1]),
      okQR.rendezvous,
      PairingCodec.number(15, bytes: 2),
      PairingCodec.number(45128, bytes: 2),
      okClientNonce,
      okSH[0],
      okKey.publicKey.x963Representation,
      okSH[1],
    ])
    let okH = PairingCodec.hash(okT)
    let okShared = try okKey.sharedSecretFromKeyAgreement(
      with: P256.KeyAgreement.PublicKey(x963Representation: okSH[1]))
    let okBootstrap = okShared.hkdfDerivedSymmetricKey(
      using: SHA256.self,
      salt: okQR.secret,
      sharedInfo: PairingCodec.fields([Data(PairingDomain.guest.qrBootstrapInfo.utf8), okH]),
      outputByteCount: 32
    ).withUnsafeBytes { Data($0) }
    let okChan = PairingChannel(key: okBootstrap, transcript: okT, server: false, domain: .guest)
    try await okEngine.receive(
      PairingCodec.message(5, [PairingCodec.mac(PairingCodec.derive(okBootstrap, "client-auth", okH, domain: .guest), okT)]))
    let okMacBytes = try PairingCodec.unpack(try okChan.open(sent.last!), type: 10, count: 1)[0]
    try await okEngine.receive(try okChan.seal(PairingCodec.message(10, [phoneBytes])))
    let phoneSig = try await phoneIdentity.sign(
      message: PairingCodec.guestProof(
        okChan.hash, phoneBytes, okMacBytes, ttlMinutes: 15, sessionPort: 45128, role: 1))
    try await okEngine.receive(try okChan.seal(PairingCodec.message(11, [phoneSig.signature])))

    // Type 13 receipt must fail closed as malformed.
    let receiptEngine = try await GuestPairingEngine(
      method: .qr,
      ttlMinutes: 15,
      bootstrapPort: 45129,
      sessionPort: 45130,
      identity: macIdentity,
      ephemeralStore: store,
      send: { _ in },
      event: { _, _ in }
    )
    do {
      try await okEngine.receive(try okChan.seal(PairingCodec.message(13, [Data(repeating: 1, count: 64)])))
      XCTFail("Expected type 13 receipt rejection")
    } catch PairingFailure.malformed {}
    await receiptEngine.close()

    // Re-run clean handshake to completion.
    sent.removeAll()
    let finalEngine = try await GuestPairingEngine(
      method: .qr,
      ttlMinutes: 15,
      bootstrapPort: 45131,
      sessionPort: 45132,
      ipv4s: [Data([192, 168, 1, 20])],
      identity: macIdentity,
      ephemeralStore: store,
      send: { sent.append($0) },
      event: { events.append(($0, $1)) }
    )
    let fMaybeQR = await finalEngine.qr
    let fQR = try XCTUnwrap(fMaybeQR)
    let fKey = P256.KeyAgreement.PrivateKey()
    let fNonce = Data(repeating: 5, count: 32)
    try await finalEngine.receive(
      PairingCodec.message(3, [Data([1]), fQR.rendezvous, fNonce, fKey.publicKey.x963Representation]))
    let fSH = try PairingCodec.unpack(sent.last!, type: 4, count: 3)
    let fT = PairingCodec.fields([
      Data(PairingDomain.guest.transcriptPrefix.utf8),
      Data([1]),
      fQR.rendezvous,
      PairingCodec.number(15, bytes: 2),
      PairingCodec.number(45132, bytes: 2),
      fNonce,
      fSH[0],
      fKey.publicKey.x963Representation,
      fSH[1],
    ])
    let fH = PairingCodec.hash(fT)
    let fShared = try fKey.sharedSecretFromKeyAgreement(
      with: P256.KeyAgreement.PublicKey(x963Representation: fSH[1]))
    let fBootstrap = fShared.hkdfDerivedSymmetricKey(
      using: SHA256.self,
      salt: fQR.secret,
      sharedInfo: PairingCodec.fields([Data(PairingDomain.guest.qrBootstrapInfo.utf8), fH]),
      outputByteCount: 32
    ).withUnsafeBytes { Data($0) }
    let fChan = PairingChannel(key: fBootstrap, transcript: fT, server: false, domain: .guest)
    try await finalEngine.receive(
      PairingCodec.message(5, [PairingCodec.mac(PairingCodec.derive(fBootstrap, "client-auth", fH, domain: .guest), fT)]))
    let finalMacBytes = try PairingCodec.unpack(try fChan.open(sent.last!), type: 10, count: 1)[0]
    try await finalEngine.receive(try fChan.seal(PairingCodec.message(10, [phoneBytes])))
    let fSig = try await phoneIdentity.sign(
      message: PairingCodec.guestProof(
        fChan.hash, phoneBytes, finalMacBytes, ttlMinutes: 15, sessionPort: 45132, role: 1))
    try await finalEngine.receive(try fChan.seal(PairingCodec.message(11, [fSig.signature])))
    try await finalEngine.approve()
    try await finalEngine.receive(try fChan.seal(PairingCodec.message(12)))
    XCTAssertEqual(store.current?.peer, phonePublic)
    XCTAssertEqual(store.current?.ttlMinutes, 15)
    XCTAssertEqual(store.current?.sessionPort, 45132)
  }
}
