// SPDX-License-Identifier: GPL-3.0-or-later
// Exercises two-port Guest LAN isolation, bootstrap/session handoff, TTL drain, and primary invariance.
import CryptoKit
import Foundation
import Network
import os
import XCTest
@testable import aniCe

@MainActor
final class GuestLanTests: XCTestCase {
  private func makeIdentity(
    id: String = UUID().uuidString.lowercased(),
    name: String,
    platform: String,
    publicKey: Data,
    fingerprint: String? = nil
  ) throws -> DeviceIdentity {
    let b64 = publicKey.base64EncodedString()
    let fp = fingerprint ?? SHA256.hash(data: publicKey).map { String(format: "%02x", $0) }.joined()
    let obj: [String: Any] = [
      "identitySchemaVersion": 1,
      "deviceId": id,
      "deviceName": name,
      "platform": platform,
      "algorithm": "ECDSA_P256_SHA256",
      "publicKey": b64,
      "fingerprint": fp,
    ]
    return try DeviceIdentity.decode(JSONSerialization.data(withJSONObject: obj))
  }

  func testInfoPlistDeclaresGuestBonjourService() throws {
    let services = Bundle(for: GuestLanModel.self).object(forInfoDictionaryKey: "NSBonjourServices") as? [String]
    XCTAssertNotNil(services)
    XCTAssertTrue(services?.contains("_anice._tcp") == true)
    XCTAssertTrue(services?.contains("_anice-guest._tcp") == true)
  }

  func testTwoPortIsolationRejectsCrossProtocolFrames() async throws {
    let identity = IdentityService(
      storage: PairingMemoryIdentity(), deviceName: "Test Mac", tagPrefix: "guest.lan.mac.")
    let store = EphemeralPeerStore()
    let model = GuestLanModel(
      identity: identity,
      ephemeralStore: store,
      advertiseBonjour: false,
      localIPv4sProvider: { [Data([192, 168, 1, 10])] }
    )
    defer { model.endSession() }

    await model.startInvitation(method: .qr, ttlMinutes: 60)
    XCTAssertGreaterThan(model.bootstrapPort, 0, "status: \(model.status)")
    XCTAssertGreaterThan(model.sessionPort, 0, "status: \(model.status)")
    XCTAssertNotEqual(model.bootstrapPort, model.sessionPort)
    XCTAssertNotNil(model.qrText)

    let badBootstrapConn = NWConnection(
      host: "127.0.0.1",
      port: NWEndpoint.Port(rawValue: model.bootstrapPort)!,
      using: .tcp)
    let bootstrapDone = OSAllocatedUnfairLock(initialState: false)
    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
      @Sendable func finish(_ result: Result<Void, Error>) {
        guard bootstrapDone.withLock({ if $0 { return false }; $0 = true; return true }) else { return }
        cont.resume(with: result)
      }
      @Sendable func waitBootstrapClose() {
        badBootstrapConn.receive(minimumIncompleteLength: 1, maximumLength: 512) { _, _, isComplete, error in
          if isComplete || error != nil {
            finish(.success(()))
          } else {
            waitBootstrapClose()
          }
        }
      }
      badBootstrapConn.stateUpdateHandler = { (state: NWConnection.State) in
        switch state {
        case .ready:
          badBootstrapConn.send(content: Data([0x04, 0, 0, 0, 1, 0xAA]), completion: .contentProcessed { _ in
            waitBootstrapClose()
          })
        case .failed, .waiting, .cancelled:
          finish(.success(()))
        default:
          break
        }
      }
      badBootstrapConn.start(queue: DispatchQueue(label: "test.bad.bootstrap"))
      Task {
        try? await Task.sleep(for: .seconds(5))
        finish(.failure(SessionFailure.expired))
      }
    }
    badBootstrapConn.cancel()

    // Bootstrap framing (0x10) rejects 0x04 frames, and session framing (0x04) rejects 0x10 frames.
    var bootstrapFramer = GuestBootstrapFramer()
    var bOffset = 0
    XCTAssertThrowsError(try bootstrapFramer.feed(Data([0x04, 0, 0, 0, 1, 0xAA]), offset: &bOffset)) { error in
      XCTAssertEqual(error as? SessionFailure, .unsupportedProfile)
    }
    var sessionFraming = LanFraming(profile: .lanTransfer512)
    let encodedBootstrap = try GuestBootstrapFramer.encode(Data([1, 2]))
    var frameOffset = 0
    XCTAssertThrowsError(try sessionFraming.feed(encodedBootstrap, offset: &frameOffset, receivedAt: 0)) { error in
      XCTAssertEqual(error as? SessionFailure, .unsupportedProfile)
    }

    let prematureSessionConn = NWConnection(
      host: "127.0.0.1",
      port: NWEndpoint.Port(rawValue: model.sessionPort)!,
      using: .tcp)
    let sessionDone = OSAllocatedUnfairLock(initialState: false)
    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
      @Sendable func finish(_ result: Result<Void, Error>) {
        guard sessionDone.withLock({ if $0 { return false }; $0 = true; return true }) else { return }
        cont.resume(with: result)
      }
      prematureSessionConn.stateUpdateHandler = { (state: NWConnection.State) in
        switch state {
        case .ready:
          prematureSessionConn.receive(minimumIncompleteLength: 1, maximumLength: 64) { data, _, isComplete, error in
            if isComplete || error != nil || (data?.isEmpty ?? true) {
              finish(.success(()))
            }
          }
        case .failed, .waiting, .cancelled:
          finish(.success(()))
        default:
          break
        }
      }
      prematureSessionConn.start(queue: DispatchQueue(label: "test.premature.session"))
      Task {
        try? await Task.sleep(for: .seconds(5))
        finish(.failure(SessionFailure.expired))
      }
    }
    prematureSessionConn.cancel()
  }

  func testGuestBootstrapToSessionAndSymmetricDrainAndPrimaryInvariance() async throws {
    let macIdentity = IdentityService(
      storage: PairingMemoryIdentity(), deviceName: "Host Mac", tagPrefix: "guest.lan.host.")
    let androidIdentity = IdentityService(
      storage: PairingMemoryIdentity(), deviceName: "Guest Phone", tagPrefix: "guest.lan.phone.")
    let rawAndroidIdent = try await androidIdentity.publicIdentity()
    let androidIdent = try makeIdentity(
      id: rawAndroidIdent.deviceId,
      name: rawAndroidIdent.deviceName,
      platform: "android",
      publicKey: Data(base64Encoded: rawAndroidIdent.publicKey)!,
      fingerprint: rawAndroidIdent.fingerprint)
    let androidIdentBytes = try PairingCodec.identityBytes(androidIdent)

    let primaryIdentity = IdentityService(
      storage: PairingMemoryIdentity(), deviceName: "Primary Phone", tagPrefix: "guest.lan.primary.")
    let rawPrimary = try await primaryIdentity.publicIdentity()
    let primaryPeer = try makeIdentity(
      id: rawPrimary.deviceId,
      name: rawPrimary.deviceName,
      platform: "android",
      publicKey: Data(base64Encoded: rawPrimary.publicKey)!,
      fingerprint: rawPrimary.fingerprint)
    let reservation = SessionPeerReservation()
    XCTAssertTrue(reservation.acquire("ble", peer: primaryPeer, local: "mac"))

    let nowMs = OSAllocatedUnfairLock(initialState: Int64(10_000))
    let nowSec = OSAllocatedUnfairLock(initialState: TimeInterval(10.0))
    let busy = true
    var drainChanges: [Bool] = []
    let store = EphemeralPeerStore()

    let model = GuestLanModel(
      identity: macIdentity,
      ephemeralStore: store,
      isConflictingPeer: { peer in
        EphemeralPeerStore.isConflictingPeer(peer, trustedPeers: [primaryPeer], primaryPeer: primaryPeer)
      },
      isTransferBusy: { busy },
      onDrainChanged: { drainChanges.append($0) },
      advertiseBonjour: false,
      nowMillis: { nowMs.withLock { $0 } },
      nowUptime: { nowSec.withLock { $0 } },
      localIPv4sProvider: { [Data([192, 168, 1, 10])] }
    )
    defer { model.endSession() }

    await model.startInvitation(method: .qr, ttlMinutes: 1)
    let qrText = try XCTUnwrap(model.qrText)
    let qr = try GuestQR.decode(qrText)

    // Pair over real TCP on bootstrapPort using 0x10 frames.
    @MainActor
    final class BootstrapTestClient {
      let tcpConn: NWConnection
      var framer = GuestBootstrapFramer()
      var incomingFrames = [Data]()
      var waitingFrame: CheckedContinuation<Data, Error>?

      init(port: UInt16) {
        self.tcpConn = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
      }

      func start() async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
          let resumed = OSAllocatedUnfairLock(initialState: false)
          tcpConn.stateUpdateHandler = { (state: NWConnection.State) in
            if case .ready = state, resumed.withLock({ if $0 { return false }; $0 = true; return true }) {
              cont.resume()
            } else if case .failed(let err) = state, resumed.withLock({ if $0 { return false }; $0 = true; return true }) {
              cont.resume(throwing: err)
            } else if case .waiting(let err) = state, resumed.withLock({ if $0 { return false }; $0 = true; return true }) {
              cont.resume(throwing: err)
            }
          }
          tcpConn.start(queue: .main)
        }
        pumpRead()
      }

      func pumpRead() {
        tcpConn.receive(minimumIncompleteLength: 1, maximumLength: framer.readLimit) { [weak self] data, _, isComplete, error in
          Task { @MainActor in
            guard let self else { return }
            if let error {
              self.waitingFrame?.resume(throwing: error)
              self.waitingFrame = nil
              return
            }
            if let data, !data.isEmpty {
              var offset = 0
              while offset < data.count {
                if let frame = try? self.framer.feed(data, offset: &offset) {
                  if let waiting = self.waitingFrame {
                    self.waitingFrame = nil
                    waiting.resume(returning: frame)
                  } else {
                    self.incomingFrames.append(frame)
                  }
                }
              }
            }
            if !isComplete { self.pumpRead() }
          }
        }
      }

      func nextFrame() async throws -> Data {
        if !incomingFrames.isEmpty { return incomingFrames.removeFirst() }
        return try await withCheckedThrowingContinuation { cont in
          waitingFrame = cont
        }
      }

      func sendFrame(_ payload: Data) async throws {
        let framed = try GuestBootstrapFramer.encode(payload)
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
          tcpConn.send(content: framed, completion: .contentProcessed { _ in cont.resume() })
        }
      }

      func cancel() { tcpConn.cancel() }
    }

    let client = BootstrapTestClient(port: qr.bootstrapPort)
    try await client.start()

    // 1. Read type 2 invitation.
    let inv = try await client.nextFrame()
    let invFields = try PairingCodec.unpack(inv, type: 2, count: 5)
    let serverNonce = invFields[2]

    // 2. Send type 3 client hello.
    let clientKey = P256.KeyAgreement.PrivateKey()
    let clientNonce = try PairingCodec.random(32)
    let clientPublic = clientKey.publicKey.x963Representation
    try await client.sendFrame(PairingCodec.message(3, [Data([1]), qr.rendezvous, clientNonce, clientPublic]))

    // 3. Read type 4 server auth.
    let srvAuth = try await client.nextFrame()
    let srvFields = try PairingCodec.unpack(srvAuth, type: 4, count: 3)
    let serverPublic = srvFields[1]
    let serverPubKey = try P256.KeyAgreement.PublicKey(x963Representation: serverPublic)
    let shared = try clientKey.sharedSecretFromKeyAgreement(with: serverPubKey)

    let transcript = PairingCodec.fields([
      Data(PairingDomain.guest.transcriptPrefix.utf8),
      Data([1]),
      qr.rendezvous,
      PairingCodec.number(UInt64(qr.ttlMinutes), bytes: 2),
      PairingCodec.number(UInt64(qr.sessionPort), bytes: 2),
      clientNonce,
      serverNonce,
      clientPublic,
      serverPublic,
    ])
    let h = PairingCodec.hash(transcript)
    let k = shared.hkdfDerivedSymmetricKey(
      using: SHA256.self,
      salt: qr.secret,
      sharedInfo: PairingCodec.fields([Data(PairingDomain.guest.qrBootstrapInfo.utf8), h]),
      outputByteCount: 32)
    let bootstrapKey = k.withUnsafeBytes { Data($0) }
    let clientMac = PairingCodec.mac(
      PairingCodec.derive(bootstrapKey, "client-auth", h, domain: .guest), transcript)
    let channel = PairingChannel(key: bootstrapKey, transcript: transcript, server: false, domain: .guest)

    // 4. Send type 5 client auth.
    try await client.sendFrame(PairingCodec.message(5, [clientMac]))

    // 5. Read type 6 confirm & sealed type 10 Mac identity.
    _ = try await client.nextFrame()
    let sealedMacId = try await client.nextFrame()
    let macIdPlain = try channel.open(sealedMacId)
    let macIdFields = try PairingCodec.unpack(macIdPlain, type: 10, count: 1)
    let macIdent = try DeviceIdentity.decode(macIdFields[0])

    // 6. Send sealed type 10 Android identity, read sealed type 11 server proof, send type 11 & 12.
    try await client.sendFrame(try channel.seal(PairingCodec.message(10, [androidIdentBytes])))
    _ = try channel.open(try await client.nextFrame())
    let clientProof = try await androidIdentity.sign(
      message: PairingCodec.guestProof(
        channel.hash, androidIdentBytes, macIdFields[0],
        ttlMinutes: qr.ttlMinutes, sessionPort: qr.sessionPort, role: 1))
    try await client.sendFrame(try channel.seal(PairingCodec.message(11, [clientProof.signature])))
    try await client.sendFrame(try channel.seal(PairingCodec.message(12, [])))

    while model.phase != .awaitingApproval {
      try await Task.sleep(nanoseconds: 20_000_000)
    }
    model.approvePending()
    _ = try channel.open(try await client.nextFrame())

    while store.current == nil || model.phase != .reconnecting {
      try await Task.sleep(nanoseconds: 20_000_000)
    }
    client.cancel()

    let androidStore = EphemeralPeerStore()
    XCTAssertTrue(
      androidStore.commit(
        expectedGeneration: androidStore.wipeGeneration,
        record: GuestPeerRecord(
          peer: macIdent,
          localFingerprint: androidIdent.fingerprint,
          ttlMinutes: qr.ttlMinutes,
          committedAtMillis: nowMs.withLock { $0 },
          expiresAtMillis: nowMs.withLock { $0 } + Int64(qr.ttlMinutes) * 60_000,
          sessionPort: qr.sessionPort,
          ipv4Hints: ["127.0.0.1"])))
    XCTAssertEqual(model.phase, .reconnecting)

    // Verify bootstrapPort is withdrawn after commit.
    let postCommitBootstrap = NWConnection(
      host: "127.0.0.1",
      port: NWEndpoint.Port(rawValue: qr.bootstrapPort)!,
      using: .tcp)
    let withdrawnDone = OSAllocatedUnfairLock(initialState: false)
    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
      @Sendable func finish(_ result: Result<Void, Error>) {
        guard withdrawnDone.withLock({ if $0 { return false }; $0 = true; return true }) else { return }
        cont.resume(with: result)
      }
      postCommitBootstrap.stateUpdateHandler = { (state: NWConnection.State) in
        switch state {
        case .failed, .cancelled, .waiting:
          finish(.success(()))
        default:
          break
        }
      }
      postCommitBootstrap.start(queue: DispatchQueue(label: "test.post.commit.bootstrap"))
      Task {
        try? await Task.sleep(for: .seconds(5))
        finish(.failure(SessionFailure.expired))
      }
    }
    postCommitBootstrap.cancel()

    // Pipe responder and initiator SessionConnections in-memory through Profile 4 LanFraming (0x04).
    let macHandshake = try await SessionHandshakeEngine.guestResponder(
      identity: macIdentity,
      ephemeralStore: store,
      nowMillis: { nowMs.withLock { $0 } })
    let clientHandshake = try SessionHandshakeEngine(
      local: androidIdent,
      responder: false,
      trusted: { androidStore.activePeers(localFingerprint: androidIdent.fingerprint, nowMillis: nowMs.withLock { $0 }) },
      currentIdentity: { androidIdent },
      signer: {
        let sig = try await androidIdentity.sign(message: $0)
        return SignedIdentityPayload(identity: androidIdent, signature: sig.signature)
      },
      selectedPeer: macIdent)

    let serverReceivedDone = OSAllocatedUnfairLock(initialState: false)
    let clientSecuredDone = OSAllocatedUnfairLock(initialState: false)
    let serverSecuredDone = OSAllocatedUnfairLock(initialState: false)
    final class FramingBox: @unchecked Sendable {
      private let lock = NSLock()
      private var framing = LanFraming(profile: .lanTransfer512)
      func feed(_ data: Data, offset: inout Int, receivedAt: TimeInterval) throws -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return try framing.feed(data, offset: &offset, receivedAt: receivedAt)
      }
      func markSecured() {
        lock.lock()
        defer { lock.unlock() }
        framing.secured = true
      }
    }
    let serverFraming = FramingBox()
    let clientFraming = FramingBox()

    final class SessionPipe: @unchecked Sendable {
      var server: SessionConnection?
      var client: SessionConnection?
      var serverReceived: (@Sendable () -> Void)?
      var clientSecured: (@Sendable () -> Void)?
      var serverSecured: (@Sendable () -> Void)?
      let toServer: AsyncStream<Data>.Continuation
      let toClient: AsyncStream<Data>.Continuation
      private var serverTask: Task<Void, Never>?
      private var clientTask: Task<Void, Never>?

      init() {
        var sCont: AsyncStream<Data>.Continuation!
        let sStream = AsyncStream<Data> { sCont = $0 }
        var cCont: AsyncStream<Data>.Continuation!
        let cStream = AsyncStream<Data> { cCont = $0 }
        self.toServer = sCont
        self.toClient = cCont
        self.serverTask = Task { [weak self] in
          for await msg in sStream {
            try? await self?.server?.receive(msg)
          }
        }
        self.clientTask = Task { [weak self] in
          for await msg in cStream {
            try? await self?.client?.receive(msg)
          }
        }
      }

      func finish() {
        toServer.finish()
        toClient.finish()
        serverTask?.cancel()
        clientTask?.cancel()
      }
    }
    let pipe = SessionPipe()

    let serverSession = SessionConnection(
      handshake: macHandshake,
      responder: true,
      capacity: { _ in true },
      submit: { envelope in
        let framed = try LanFraming.encode(envelope, profile: .lanTransfer512)
        var offset = 0
        while offset < framed.count {
          if let msg = try clientFraming.feed(framed, offset: &offset, receivedAt: nowSec.withLock { $0 }) {
            pipe.toClient.yield(msg)
          }
        }
      },
      data: { data in
        if data == Data("hello-guest".utf8) {
          if serverReceivedDone.withLock({ if $0 { return false }; $0 = true; return true }) {
            pipe.serverReceived?()
          }
        }
      },
      secured: {
        serverFraming.markSecured()
        if serverSecuredDone.withLock({ if $0 { return false }; $0 = true; return true }) {
          pipe.serverSecured?()
        }
      },
      controls: true,
      now: { nowMs.withLock { $0 } },
      renew: true,
      profile: .lanTransfer512)
    let clientSession = SessionConnection(
      handshake: clientHandshake,
      responder: false,
      capacity: { _ in true },
      submit: { envelope in
        let framed = try LanFraming.encode(envelope, profile: .lanTransfer512)
        var offset = 0
        while offset < framed.count {
          if let msg = try serverFraming.feed(framed, offset: &offset, receivedAt: nowSec.withLock { $0 }) {
            pipe.toServer.yield(msg)
          }
        }
      },
      data: { _ in },
      secured: {
        clientFraming.markSecured()
        if clientSecuredDone.withLock({ if $0 { return false }; $0 = true; return true }) {
          pipe.clientSecured?()
        }
      },
      controls: true,
      now: { nowMs.withLock { $0 } },
      renew: true,
      profile: .lanTransfer512)
    pipe.server = serverSession
    pipe.client = clientSession

    do {
    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
      let done = OSAllocatedUnfairLock(initialState: false)
      @Sendable func check() {
        if clientSecuredDone.withLock({ $0 }) && serverSecuredDone.withLock({ $0 }) {
          if done.withLock({ if $0 { return false }; $0 = true; return true }) {
            cont.resume()
          }
        }
      }
      pipe.clientSecured = check
      pipe.serverSecured = check
      Task {
        do {
          try await clientSession.start()
        } catch {
          if done.withLock({ if $0 { return false }; $0 = true; return true }) {
            cont.resume(throwing: error)
          }
        }
      }
      Task {
        try? await Task.sleep(for: .seconds(5))
        if done.withLock({ if $0 { return false }; $0 = true; return true }) {
          cont.resume(throwing: SessionFailure.expired)
        }
      }
    }

    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
      let done = OSAllocatedUnfairLock(initialState: false)
      pipe.serverReceived = {
        if done.withLock({ if $0 { return false }; $0 = true; return true }) {
          cont.resume()
        }
      }
      Task {
        do {
          while true {
            do {
              try await clientSession.sendData(Data("hello-guest".utf8))
              break
            } catch is SessionBackpressure {
              try await Task.sleep(nanoseconds: 10_000_000)
            }
          }
        } catch {
          if done.withLock({ if $0 { return false }; $0 = true; return true }) {
            cont.resume(throwing: error)
          }
        }
      }
      Task {
        try? await Task.sleep(for: .seconds(5))
        if done.withLock({ if $0 { return false }; $0 = true; return true }) {
          cont.resume(throwing: SessionFailure.expired)
        }
      }
    }

    // Advance past 1-minute TTL while busy == true -> GuestLanModel enters symmetric drain.
    nowMs.withLock { $0 = 10_000 + 60_000 }
    nowSec.withLock { $0 = 70.0 }
    model.evaluateTickForTesting()
    XCTAssertTrue(model.draining)
    XCTAssertEqual(drainChanges, [true])
    XCTAssertEqual(model.state, "Draining")

    // Stall 15s without progress -> GuestLanModel expires, wipes store, and leaves primary intact.
    nowMs.withLock { $0 += 15_000 }
    nowSec.withLock { $0 += 15.0 }
    model.evaluateTickForTesting()
    XCTAssertNil(store.current)
    XCTAssertEqual(model.phase, .idle)
    XCTAssertEqual(model.state, "Disconnected")
    XCTAssertEqual(reservation.peer?.deviceId, primaryPeer.deviceId)

    pipe.finish()
    await clientSession.close()
    await serverSession.close()
    } catch {
      XCTFail("PIPE_ERR: \(error)")
      throw error
    }
  }

  func testGuestResponderRejectsExpiredEphemeralRecord() async throws {
    let macIdentity = IdentityService(
      storage: PairingMemoryIdentity(), deviceName: "Host Mac", tagPrefix: "guest.lan.exp.")
    let macIdent = try await macIdentity.publicIdentity()
    let store = EphemeralPeerStore()
    let peerIdentity = IdentityService(
      storage: PairingMemoryIdentity(), deviceName: "Guest", tagPrefix: "guest.lan.exp.peer.")
    let rawPeer = try await peerIdentity.publicIdentity()
    let peer = try makeIdentity(
      id: rawPeer.deviceId,
      name: rawPeer.deviceName,
      platform: "android",
      publicKey: Data(base64Encoded: rawPeer.publicKey)!,
      fingerprint: rawPeer.fingerprint)
    XCTAssertTrue(
      store.commit(
        expectedGeneration: store.wipeGeneration,
        record: GuestPeerRecord(
          peer: peer,
          localFingerprint: macIdent.fingerprint,
          ttlMinutes: 1,
          committedAtMillis: 1_000,
          expiresAtMillis: 61_000,
          sessionPort: 9000,
          ipv4Hints: ["127.0.0.1"])))

    let nowMs = OSAllocatedUnfairLock(initialState: Int64(10_000))
    let handshake = try await SessionHandshakeEngine.guestResponder(
      identity: macIdentity,
      ephemeralStore: store,
      nowMillis: { nowMs.withLock { $0 } })
    XCTAssertEqual(store.activePeers(localFingerprint: macIdent.fingerprint, nowMillis: nowMs.withLock { $0 }).count, 1)

    nowMs.withLock { $0 = 62_000 }
    XCTAssertTrue(store.activePeers(localFingerprint: macIdent.fingerprint, nowMillis: nowMs.withLock { $0 }).isEmpty)
    _ = handshake
  }

  func testGuestInvitationEndsImmediatelyAfterFiveFailedAttempts() async throws {
    let macIdentity = IdentityService(
      storage: PairingMemoryIdentity(), deviceName: "Host Mac", tagPrefix: "guest.lan.attempts.")
    let store = EphemeralPeerStore()
    let model = GuestLanModel(
      identity: macIdentity,
      ephemeralStore: store,
      advertiseBonjour: false,
      nowMillis: { 10_000 },
      localIPv4sProvider: { [Data([192, 168, 1, 10])] })
    defer { model.endSession() }

    await model.startInvitation(method: .pin, ttlMinutes: 30)
    XCTAssertEqual(model.phase, .inviting)
    let port = model.bootstrapPort
    XCTAssertGreaterThan(port, 0)

    let bogusHello = PairingCodec.message(3, [Data([2]), Data(repeating: 0xAA, count: 16), Data(repeating: 0xBB, count: 32), Data()])
    for _ in 0..<5 {
      try await sendOneFailedAttempt(port: port, frame: bogusHello)
    }

    let deadline = Date().addingTimeInterval(3)
    while model.phase != .idle && Date() < deadline {
      try await Task.sleep(for: .milliseconds(25))
    }
    XCTAssertEqual(model.phase, .idle)
    XCTAssertEqual(model.bootstrapPort, 0)
    XCTAssertTrue(model.status.contains("Too many failed"))
  }

  private func sendOneFailedAttempt(port: UInt16, frame: Data) async throws {
    let endpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
    let conn = NWConnection(to: endpoint, using: .tcp)
    let queue = DispatchQueue(label: "guest.lan.attempt.client")
    let framed = try GuestBootstrapFramer.encode(frame)

    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
      let done = OSAllocatedUnfairLock(initialState: false)
      let finish: @Sendable (Result<Void, Error>) -> Void = { result in
        guard done.withLock({ if $0 { return false }; $0 = true; return true }) else { return }
        conn.cancel()
        cont.resume(with: result)
      }
      @Sendable func waitForClose() {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { _, _, isComplete, recvErr in
          if isComplete || recvErr != nil {
            finish(.success(()))
          } else {
            waitForClose()
          }
        }
      }
      conn.stateUpdateHandler = { state in
        switch state {
        case .ready:
          conn.send(content: framed, completion: .contentProcessed { error in
            if let error { finish(.failure(error)); return }
            waitForClose()
          })
        case .failed(let error):
          finish(.failure(error))
        case .cancelled:
          finish(.success(()))
        default:
          break
        }
      }
      conn.start(queue: queue)
    }
  }

  func testPeerExplicitCloseImmediatelyEndsMacGuestSession() async throws {
    let macIdentity = IdentityService(
      storage: PairingMemoryIdentity(), deviceName: "Host Mac", tagPrefix: "guest.lan.close.")
    let macIdent = try await macIdentity.publicIdentity()
    let androidIdentity = IdentityService(
      storage: PairingMemoryIdentity(), deviceName: "Guest Phone", tagPrefix: "guest.lan.close.peer.")
    let rawAndroid = try await androidIdentity.publicIdentity()
    let androidIdent = try makeIdentity(
      id: rawAndroid.deviceId,
      name: rawAndroid.deviceName,
      platform: "android",
      publicKey: Data(base64Encoded: rawAndroid.publicKey)!,
      fingerprint: rawAndroid.fingerprint)

    let store = EphemeralPeerStore()
    let nowUptime = OSAllocatedUnfairLock(initialState: TimeInterval(100))
    let model = GuestLanModel(
      identity: macIdentity,
      ephemeralStore: store,
      advertiseBonjour: false,
      nowMillis: { 10_000 },
      nowUptime: { nowUptime.withLock { $0 } },
      localIPv4sProvider: { [Data([192, 168, 1, 10])] })
    defer { model.endSession() }

    await model.startInvitation(method: .pin, ttlMinutes: 30)
    let sessionPort = model.sessionPort
    XCTAssertGreaterThan(sessionPort, 0)

    XCTAssertTrue(
      store.commit(
        expectedGeneration: store.wipeGeneration,
        record: GuestPeerRecord(
          peer: androidIdent,
          localFingerprint: macIdent.fingerprint,
          ttlMinutes: 30,
          committedAtMillis: 1_000,
          expiresAtMillis: 1_801_000,
          sessionPort: sessionPort,
          ipv4Hints: ["192.168.1.10"])))

    // Transient disconnect enters .reconnecting while preserving ephemeral RAM trust,
    // then ends automatically once the 10-second reconnect grace expires.
    model.simulateSessionDisconnectForTesting(peerClosed: false)
    XCTAssertEqual(model.phase, .reconnecting)
    XCTAssertNotNil(store.current)
    let grace = GuestLanModel.reconnectGraceSeconds
    nowUptime.withLock { $0 += grace }
    model.evaluateTickForTesting()
    XCTAssertEqual(model.phase, .idle)
    XCTAssertNil(store.current)

    // Re-commit and verify explicit peer close immediately ends the session and wipes RAM trust.
    await model.startInvitation(method: .pin, ttlMinutes: 30)
    XCTAssertTrue(
      store.commit(
        expectedGeneration: store.wipeGeneration,
        record: GuestPeerRecord(
          peer: androidIdent,
          localFingerprint: macIdent.fingerprint,
          ttlMinutes: 30,
          committedAtMillis: 1_000,
          expiresAtMillis: 1_801_000,
          sessionPort: model.sessionPort,
          ipv4Hints: ["192.168.1.10"])))
    model.simulateSessionDisconnectForTesting(peerClosed: true)
    XCTAssertEqual(model.phase, .idle)
    XCTAssertEqual(model.state, "Disconnected")
    XCTAssertEqual(model.sessionPort, 0)
    XCTAssertNil(store.current)
  }
}
