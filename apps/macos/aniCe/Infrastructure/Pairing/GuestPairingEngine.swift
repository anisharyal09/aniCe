// SPDX-License-Identifier: GPL-3.0-or-later
// Owns Mac-side domain-separated guest pairing over 0x10 bootstrap and commits ephemeral RAM trust.
import CryptoKit
import Foundation

actor GuestPairingEngine {
  let method: PairingMethod
  let ttlMinutes: UInt16
  let bootstrapPort: UInt16
  let sessionPort: UInt16
  let ipv4s: [Data]
  let rendezvous: Data
  let serverNonce: Data
  private(set) var qr: GuestQR?
  private(set) var pin: String?
  let local: DeviceIdentity

  private let identity: IdentityService
  private let ephemeralStore: EphemeralPeerStore
  private let expectedWipeGeneration: UInt64
  private let isConflictingPeer: @Sendable (DeviceIdentity) async -> Bool
  private let send: @Sendable (Data) async -> Void
  private let event: @Sendable (String, DeviceIdentity?) async -> Void
  private let isCurrent: @Sendable () -> Bool
  private let nowMillis: @Sendable () -> Int64

  private var pake: Data?
  private var stage = 0
  private var attempts = 0
  var isExhausted: Bool { attempts >= 5 }
  private var generation = 0
  private var ephemeral: P256.KeyAgreement.PrivateKey?
  private var clientPublic = Data()
  private var clientNonce = Data()
  private var serverPublic = Data()
  private var bootstrap = Data()
  private var channel: PairingChannel?
  private var peer: DeviceIdentity?
  private var peerBytes: Data?
  private var proofVerified = false
  private var localApproved = false
  private var peerApproved = false
  private var committed = false
  private let localBytes: Data

  init(
    method: PairingMethod,
    ttlMinutes: UInt16,
    bootstrapPort: UInt16,
    sessionPort: UInt16,
    ipv4s: [Data] = [],
    identity: IdentityService,
    ephemeralStore: EphemeralPeerStore,
    isConflictingPeer: @escaping @Sendable (DeviceIdentity) async -> Bool = { _ in false },
    send: @escaping @Sendable (Data) async -> Void,
    event: @escaping @Sendable (String, DeviceIdentity?) async -> Void,
    isCurrent: @escaping @Sendable () -> Bool = { true },
    nowMillis: @escaping @Sendable () -> Int64 = { Int64(ProcessInfo.processInfo.systemUptime * 1000) }
  ) async throws {
    guard method == .qr || method == .pin,
      ttlMinutes <= GuestQR.maxTTLMinutes,
      bootstrapPort != 0,
      sessionPort != 0,
      bootstrapPort != sessionPort
    else { throw PairingFailure.malformed }
    self.method = method
    self.ttlMinutes = ttlMinutes
    self.bootstrapPort = bootstrapPort
    self.sessionPort = sessionPort
    self.ipv4s = ipv4s
    self.identity = identity
    self.ephemeralStore = ephemeralStore
    self.expectedWipeGeneration = ephemeralStore.wipeGeneration
    self.isConflictingPeer = isConflictingPeer
    self.send = send
    self.event = event
    self.isCurrent = isCurrent
    self.nowMillis = nowMillis

    local = try await identity.publicIdentity()
    localBytes = try PairingCodec.identityBytes(local)
    rendezvous = try PairingCodec.random(16)
    serverNonce = try PairingCodec.random(32)
    if method == .qr {
      let fpHex = local.fingerprint
      let fp = Data(
        stride(from: 0, to: 64, by: 2).map { offset in
          let a = fpHex.index(fpHex.startIndex, offsetBy: offset)
          let b = fpHex.index(a, offsetBy: 2)
          return UInt8(fpHex[a..<b], radix: 16)!
        })
      qr = try GuestQR(
        ttlMinutes: ttlMinutes,
        bootstrapPort: bootstrapPort,
        sessionPort: sessionPort,
        rendezvous: rendezvous,
        secret: try PairingCodec.random(32),
        macFingerprint: fp,
        ipv4s: ipv4s
      )
      pin = nil
    } else {
      qr = nil
      pin = try PairingCodec.pin()
      pake = try NativePake.call(1, [Data(pin!.utf8), rendezvous])
    }
  }

  func invitation() -> Data {
    PairingCodec.message(
      2,
      [
        Data([method.rawValue]),
        rendezvous,
        serverNonce,
        PairingCodec.number(UInt64(ttlMinutes), bytes: 2),
        PairingCodec.number(UInt64(sessionPort), bytes: 2),
      ])
  }

  func receive(_ data: Data) async throws {
    guard stage >= 0, isCurrent(), ephemeralStore.current == nil else {
      throw PairingFailure.cancelled
    }
    if data == PairingCodec.message(1) {
      await send(invitation())
      return
    }
    if stage == 0 {
      let f = try PairingCodec.unpack(data, type: 3, count: 4)
      guard attempts < 5 else { throw PairingFailure.authentication }
      attempts += 1
      guard f[0] == Data([method.rawValue]), f[1] == rendezvous, f[2].count == 32
      else { throw PairingFailure.authentication }
      clientNonce = f[2]
      clientPublic = f[3]
      stage = 1
      await event("authenticating", nil)
      if method == .qr {
        guard clientPublic.count == 65, let qr else { throw PairingFailure.authentication }
        let publicKey = try P256.KeyAgreement.PublicKey(x963Representation: clientPublic)
        let key = P256.KeyAgreement.PrivateKey()
        ephemeral = key
        serverPublic = key.publicKey.x963Representation
        let shared = try key.sharedSecretFromKeyAgreement(with: publicKey)
        let t = transcript()
        let h = PairingCodec.hash(t)
        let k = shared.hkdfDerivedSymmetricKey(
          using: SHA256.self,
          salt: qr.secret,
          sharedInfo: PairingCodec.fields([Data(PairingDomain.guest.qrBootstrapInfo.utf8), h]),
          outputByteCount: 32
        )
        bootstrap = k.withUnsafeBytes { Data($0) }
        let mac = PairingCodec.mac(
          PairingCodec.derive(bootstrap, "server-auth", h, domain: .guest), t)
        await send(PairingCodec.message(4, [serverNonce, serverPublic, mac]))
      } else {
        guard let pake else { throw PairingFailure.authentication }
        serverPublic = try NativePake.call(3, [pake, clientPublic, context()])
        await send(PairingCodec.message(4, [serverNonce, serverPublic, Data()]))
      }
    } else if stage == 1 {
      let f = try PairingCodec.unpack(data, type: 5, count: 1)
      let t = transcript()
      let h = PairingCodec.hash(t)
      if method == .qr {
        guard
          PairingCodec.equal(
            f[0],
            PairingCodec.mac(
              PairingCodec.derive(bootstrap, "client-auth", h, domain: .guest), t))
        else { throw PairingFailure.authentication }
      } else {
        guard let pake else { throw PairingFailure.authentication }
        var key = try NativePake.call(5, [pake, f[0]])
        self.pake = nil
        defer { key.resetBytes(in: 0..<key.count) }
        let k = HKDF<SHA256>.deriveKey(
          inputKeyMaterial: SymmetricKey(data: key),
          salt: h,
          info: Data(PairingDomain.guest.pinBootstrapContext.utf8),
          outputByteCount: 32
        )
        bootstrap = k.withUnsafeBytes { Data($0) }
      }
      channel = PairingChannel(key: bootstrap, transcript: t, server: true, domain: .guest)
      bootstrap.resetBytes(in: 0..<bootstrap.count)
      bootstrap.removeAll()
      ephemeral = nil
      stage = 2
      await send(PairingCodec.message(6, [channel!.confirm()]))
      await send(try channel!.seal(PairingCodec.message(10, [localBytes])))
    } else {
      guard let channel else { throw PairingFailure.authentication }
      let plain = try channel.open(data)
      switch plain.first {
      case 10:
        guard peer == nil else { throw PairingFailure.malformed }
        let f = try PairingCodec.unpack(plain, type: 10, count: 1)
        guard f[0].count <= 2048 else { throw PairingFailure.malformed }
        let record: DeviceIdentity
        do { record = try DeviceIdentity.decode(f[0]) }
        catch { throw PairingFailure.malformed }
        guard record.platform == "android", record.deviceId != local.deviceId,
          !(await isConflictingPeer(record))
        else { throw PairingFailure.authentication }
        peer = record
        peerBytes = f[0]
        let op = generation
        let signature = try await identity.sign(
          message: PairingCodec.guestProof(
            channel.hash, f[0], localBytes, ttlMinutes: ttlMinutes, sessionPort: sessionPort,
            role: 2))
        guard op == generation, signature.identity == local, isCurrent() else {
          throw PairingFailure.cancelled
        }
        await send(try channel.seal(PairingCodec.message(11, [signature.signature])))

      case 11:
        guard let peer, let peerBytes, !proofVerified else { throw PairingFailure.authentication }
        let f = try PairingCodec.unpack(plain, type: 11, count: 1)
        guard
          peer.verify(
            message: PairingCodec.guestProof(
              channel.hash, peerBytes, localBytes, ttlMinutes: ttlMinutes,
              sessionPort: sessionPort, role: 1),
            signature: f[0])
        else { throw PairingFailure.authentication }
        proofVerified = true
        await event("approval", peer)

      case 12:
        _ = try PairingCodec.unpack(plain, type: 12, count: 0)
        guard proofVerified, !peerApproved else { throw PairingFailure.authentication }
        peerApproved = true
        try await tryCommit()

      case 14:
        _ = try PairingCodec.unpack(plain, type: 14, count: 0)
        throw PairingFailure.cancelled

      default:
        // Type 13 storage receipts and unknown inner messages are strictly rejected.
        throw PairingFailure.malformed
      }
    }
  }

  func approve() async throws {
    guard stage >= 2, proofVerified, !localApproved, let channel, isCurrent() else {
      throw PairingFailure.cancelled
    }
    localApproved = true
    await send(try channel.seal(PairingCodec.message(12)))
    try await tryCommit()
  }

  func cancel() async {
    if let channel, stage >= 2, !committed {
      if let cancelMessage = try? channel.seal(PairingCodec.message(14)) {
        await send(cancelMessage)
      }
    }
    close()
  }

  func close() {
    generation += 1
    stage = -1
    if var qr {
      qr.secret.resetBytes(in: 0..<qr.secret.count)
      self.qr = nil
    }
    if let pake {
      _ = try? NativePake.call(6, [pake])
      self.pake = nil
    }
    ephemeral = nil
    bootstrap.resetBytes(in: 0..<bootstrap.count)
    bootstrap.removeAll()
    channel?.destroy()
    channel = nil
    peer = nil
    peerBytes = nil
    pin = nil
  }

  func abortAttempt() async {
    if stage > 0 {
      generation += 1
      stage = 0
      ephemeral = nil
      bootstrap.resetBytes(in: 0..<bootstrap.count)
      bootstrap.removeAll()
      channel?.destroy()
      channel = nil
      peer = nil
      peerBytes = nil
      proofVerified = false
      localApproved = false
      peerApproved = false
      if method == .pin, let pin {
        if let pake { _ = try? NativePake.call(6, [pake]) }
        self.pake = try? NativePake.call(1, [Data(pin.utf8), rendezvous])
      }
    }
  }

  private func tryCommit() async throws {
    guard localApproved, peerApproved, proofVerified, !committed, let peer else { return }
    guard isCurrent() else { throw PairingFailure.cancelled }
    let now = nowMillis()
    let expiresAt: Int64? = ttlMinutes == 0 ? nil : now + Int64(ttlMinutes) * 60_000
    let record = GuestPeerRecord(
      peer: peer,
      localFingerprint: local.fingerprint,
      ttlMinutes: ttlMinutes,
      committedAtMillis: now,
      expiresAtMillis: expiresAt,
      sessionPort: sessionPort,
      ipv4Hints: ipv4s.compactMap(GuestQR.ipv4String)
    )
    guard ephemeralStore.commit(expectedGeneration: expectedWipeGeneration, record: record) else {
      throw PairingFailure.cancelled
    }
    committed = true
    await event("paired", peer)
    close()
  }

  private func context() -> Data {
    PairingCodec.fields([
      Data(PairingDomain.guest.pinBootstrapContext.utf8),
      Data([2]),
      rendezvous,
      PairingCodec.number(UInt64(ttlMinutes), bytes: 2),
      PairingCodec.number(UInt64(sessionPort), bytes: 2),
      clientNonce,
      serverNonce,
    ])
  }

  private func transcript() -> Data {
    if method == .pin { return context() }
    return PairingCodec.fields([
      Data(PairingDomain.guest.transcriptPrefix.utf8),
      Data([1]),
      rendezvous,
      PairingCodec.number(UInt64(ttlMinutes), bytes: 2),
      PairingCodec.number(UInt64(sessionPort), bytes: 2),
      clientNonce,
      serverNonce,
      clientPublic,
      serverPublic,
    ])
  }
}
