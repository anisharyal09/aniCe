// SPDX-License-Identifier: GPL-3.0-or-later
// Owns Mac-side two-port Guest LAN bootstrap, session lifecycle, and symmetric TTL drain.
import Foundation
import Network
import Observation
import os

@Observable @MainActor final class GuestLanModel {
  enum Phase: Equatable {
    case idle
    case inviting
    case authenticating
    case awaitingApproval
    case connected
    case reconnecting
    case draining
  }

  private static let logger = Logger(subsystem: "io.github.anisharyal09.anice", category: "Guest LAN")
  static let invitationTimeoutSeconds: TimeInterval = 120
  static let bootstrapAuthTimeoutSeconds: TimeInterval = 30
  static let handshakeTimeoutSeconds: TimeInterval = 15
  static let reconnectGraceSeconds: TimeInterval = 10

  var phase: Phase = .idle
  var state: String = "Disconnected" {
    didSet {
      if state != "Secured" && state != "Draining" {
        lastMaintenanceRevision = 0
      }
      channelStateChanged()
    }
  }
  var status: String = "Start a temporary guest invitation to share files or clipboard text."
  var qrText: String?
  var pin: String?
  var pendingPeer: DeviceIdentity?
  var localApproved: Bool = false
  var authenticatedPeer: DeviceIdentity?
  var ttlMinutes: UInt16 = 60
  var remainingSeconds: Int?
  var draining: Bool = false
  private(set) var bootstrapPort: UInt16 = 0
  private(set) var sessionPort: UInt16 = 0
  private(set) var lastMaintenanceRevision: Int64 = 0

  var channelStateChanged: () -> Void = {}
  var channelCapacityChanged: () -> Void = {}
  var channelMaintenanceChanged: (SessionMaintenanceSnapshot) -> Void = { _ in }
  var applicationDataDrained: () async -> Void = {}
  var applicationDataReceived: (Data) async -> Bool = { _ in false }

  var channelToken: String? {
    (state == "Secured" || state == "Draining") && connection != nil
      ? "guest-\(generation)-\(attempt)"
      : nil
  }

  private let identity: IdentityService
  let ephemeralStore: EphemeralPeerStore
  private let isConflictingPeer: @Sendable (DeviceIdentity) async -> Bool
  private let isTransferBusy: @MainActor () -> Bool
  private let onDrainChanged: @MainActor (Bool) -> Void
  private let serviceName: String
  private let advertiseBonjour: Bool
  private let nowMillis: @Sendable () -> Int64
  private let nowUptime: @Sendable () -> TimeInterval
  private let localIPv4sProvider: (() -> [Data])?

  private var generation: UInt64 = 0
  private let activeGeneration = OSAllocatedUnfairLock(initialState: UInt64(0))
  private var attempt: UInt64 = 0
  private var bootstrapListener: NWListener?
  private var sessionListener: NWListener?
  private var bootstrapConnection: NWConnection?
  private var bootstrapFramer: GuestBootstrapFramer?
  private var pairingEngine: GuestPairingEngine?
  private var transport: LanTcpTransport?
  private var connection: SessionConnection?
  private var pathMonitor: NWPathMonitor?
  private var activeInterfaces: [Int] = []
  private var checking = false
  private var invitationDeadline: TimeInterval?
  private var bootstrapDeadline: TimeInterval?
  private var handshakeDeadline: TimeInterval?
  private var reconnectDeadline: TimeInterval?
  private var activeCloseFlush: OSAllocatedUnfairLock<Bool>?
  private let deadlineWait = SessionDeadlineWait()
  private var work: Task<Void, Never>?
  private let listenerQueue = DispatchQueue(label: "io.github.anisharyal09.anice.guestlan")

  init(
    identity: IdentityService,
    ephemeralStore: EphemeralPeerStore = EphemeralPeerStore(),
    isConflictingPeer: @escaping @Sendable (DeviceIdentity) async -> Bool = { _ in false },
    isTransferBusy: @escaping @MainActor () -> Bool = { false },
    onDrainChanged: @escaping @MainActor (Bool) -> Void = { _ in },
    serviceName: String = Host.current().localizedName ?? "Mac",
    advertiseBonjour: Bool = true,
    nowMillis: @escaping @Sendable () -> Int64 = { Int64(ProcessInfo.processInfo.systemUptime * 1000) },
    nowUptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
    localIPv4sProvider: (() -> [Data])? = nil
  ) {
    self.identity = identity
    self.ephemeralStore = ephemeralStore
    self.isConflictingPeer = isConflictingPeer
    self.isTransferBusy = isTransferBusy
    self.onDrainChanged = onDrainChanged
    self.serviceName = serviceName
    self.advertiseBonjour = advertiseBonjour
    self.nowMillis = nowMillis
    self.nowUptime = nowUptime
    self.localIPv4sProvider = localIPv4sProvider
    observeLocalPath()
  }

  func startInvitation(method: PairingMethod, ttlMinutes: UInt16) async {
    endSession(reason: "Starting new guest invitation.")
    guard method == .qr || method == .pin else {
      status = "Unsupported guest pairing method."
      return
    }
    self.ttlMinutes = min(ttlMinutes, GuestQR.maxTTLMinutes)
    localApproved = false
    generation &+= 1
    let op = generation
    activeGeneration.withLock { $0 = op }
    phase = .inviting
    state = "Connecting"
    status = "Preparing guest invitation…"

    do {
      let sPort = try await startSessionListener(op: op)
      guard op == generation else { return }
      sessionPort = sPort

      let bPort = try await startBootstrapListener(op: op)
      guard op == generation else { return }
      bootstrapPort = bPort

      let ipv4s = resolveLocalIPv4s()
      let engine = try await GuestPairingEngine(
        method: method,
        ttlMinutes: self.ttlMinutes,
        bootstrapPort: bPort,
        sessionPort: sPort,
        ipv4s: ipv4s,
        identity: identity,
        ephemeralStore: ephemeralStore,
        isConflictingPeer: isConflictingPeer,
        send: { [weak self] payload in
          await self?.sendBootstrapFrame(payload, op: op)
        },
        event: { [weak self] name, peer in
          await self?.handlePairingEvent(name, peer: peer, op: op)
        },
        isCurrent: { [activeGeneration = self.activeGeneration] in
          activeGeneration.withLock { $0 == op }
        },
        nowMillis: nowMillis
      )
      guard op == generation else { return }
      pairingEngine = engine
      qrText = await engine.qr?.text
      pin = await engine.pin
      invitationDeadline = nowUptime() + Self.invitationTimeoutSeconds
      status = method == .qr
        ? "Scan this guest QR code on Android within 2 minutes."
        : "Enter PIN \(pin ?? "") on Android within 2 minutes."
      maintain()
    } catch {
      guard op == generation else { return }
      endSession(reason: "Could not start guest invitation: \(error.localizedDescription)")
    }
  }

  func approvePending() {
    guard phase == .awaitingApproval, !localApproved, let engine = pairingEngine else { return }
    localApproved = true
    let peerName = pendingPeer?.deviceName ?? "Android"
    status = "Approved on this Mac. Waiting for \(peerName) to approve…"
    Task { [weak self] in
      do {
        try await engine.approve()
      } catch {
        await MainActor.run {
          guard let self, self.phase == .awaitingApproval else { return }
          self.localApproved = false
          self.status = "Could not approve temporary device. Try again."
        }
      }
    }
  }

  func declinePending() {
    guard let engine = pairingEngine else {
      endSession(reason: "Guest invitation declined.")
      return
    }
    Task { await engine.cancel() }
  }

  func noteTransferProgress() {
    ephemeralStore.noteTransferProgress(nowMillis: nowMillis())
  }

  func evaluateTickForTesting() {
    guard phase != .idle else { return }
    tick(op: generation, currentAttempt: attempt)
  }

  func simulateSessionDisconnectForTesting(peerClosed: Bool) {
    handleSessionDisconnect(nil, peerClosed: peerClosed, op: generation, attempt: attempt)
  }

  func handleSleep() {
    if phase != .idle || ephemeralStore.current != nil {
      endSession(reason: "Guest session ended when Mac went to sleep.")
    }
  }

  func handleTermination() {
    if phase != .idle || ephemeralStore.current != nil {
      endSession(reason: "Guest session ended.")
    }
    pathMonitor?.cancel()
    pathMonitor = nil
  }

  func handleIdentityInvalidated() {
    if phase != .idle || ephemeralStore.current != nil {
      endSession(reason: "Guest session ended because identity changed.")
    }
  }

  func endSession(reason: String = "Guest session ended.") {
    let closeFlush = activeCloseFlush
    activeCloseFlush = nil
    closeFlush?.withLock { $0 = true }

    generation &+= 1
    let nextGen = generation
    activeGeneration.withLock { $0 = nextGen }
    attempt &+= 1
    deadlineWait.cancel()
    work?.cancel()
    work = nil
    checking = false

    let oldBootstrapEngine = pairingEngine
    pairingEngine = nil
    if let oldBootstrapEngine {
      Task { await oldBootstrapEngine.cancel() }
    }

    try? bootstrapFramer?.end()
    bootstrapFramer = nil
    bootstrapConnection?.cancel()
    bootstrapConnection = nil
    bootstrapListener?.cancel()
    bootstrapListener = nil
    sessionListener?.cancel()
    sessionListener = nil

    let oldConnection = connection
    connection = nil
    let oldTransport = transport
    transport = nil
    Task {
      await oldConnection?.close()
      try? await Task.sleep(for: .milliseconds(120))
      await oldTransport?.close()
    }

    ephemeralStore.wipe()
    let wasDraining = draining
    draining = false
    if wasDraining { onDrainChanged(false) }

    bootstrapPort = 0
    sessionPort = 0
    invitationDeadline = nil
    bootstrapDeadline = nil
    handshakeDeadline = nil
    reconnectDeadline = nil
    qrText = nil
    pin = nil
    pendingPeer = nil
    localApproved = false
    authenticatedPeer = nil
    remainingSeconds = nil
    phase = .idle
    state = "Disconnected"
    status = reason
  }

  func sendData(_ bytes: Data) async throws {
    let token = channelToken
    guard let connection, state == "Secured" || state == "Draining" else {
      throw SessionBackpressure()
    }
    let ready = await connection.applicationAvailable
    guard token == channelToken, self.connection === connection else { throw SessionFailure.cancelled }
    guard ready else { throw SessionBackpressure() }
    do {
      try await connection.sendData(bytes)
    } catch is SessionBackpressure {
      throw SessionBackpressure()
    } catch {
      if error is CancellationError, await !connection.isClosed { throw error }
      if channelToken == token {
        handleSessionDisconnect(error, op: generation, attempt: attempt)
      }
      throw error
    }
    guard channelToken == token else { throw SessionFailure.cancelled }
  }

  // MARK: - Listeners

  private func startSessionListener(op: UInt64) async throws -> UInt16 {
    let listener = try NWListener(using: LanTcpTransport.parameters(), on: .any)
    sessionListener = listener

    return try await withCheckedThrowingContinuation { continuation in
      let resumed = OSAllocatedUnfairLock(initialState: false)
      let finish: @Sendable (Result<UInt16, Error>) -> Void = { result in
        guard resumed.withLock({ if $0 { return false }; $0 = true; return true }) else { return }
        continuation.resume(with: result)
      }
      listener.stateUpdateHandler = { [weak self] newState in
        Task { @MainActor in
          guard let self, op == self.generation else {
            finish(.failure(SessionFailure.cancelled))
            return
          }
          switch newState {
          case .ready:
            if let port = listener.port?.rawValue, port > 0 {
              finish(.success(port))
            } else {
              finish(.failure(SessionFailure.cancelled))
            }
          case .failed(let error):
            if !resumed.withLock({ $0 }) {
              finish(.failure(error))
            } else {
              self.endSession(reason: "Guest session listener failed.")
            }
          case .cancelled:
            finish(.failure(SessionFailure.cancelled))
          default:
            break
          }
        }
      }
      listener.newConnectionHandler = { [weak self] incoming in
        Task { @MainActor in
          self?.acceptSessionConnection(incoming, op: op)
        }
      }
      listener.start(queue: listenerQueue)
    }
  }

  private func startBootstrapListener(op: UInt64) async throws -> UInt16 {
    let params = NWParameters.tcp
    params.allowLocalEndpointReuse = true
    let listener = try NWListener(using: params, on: .any)
    if advertiseBonjour {
      var txt = NWTXTRecord()
      txt["v"] = "1"
      listener.service = NWListener.Service(name: serviceName, type: "_anice-guest._tcp", txtRecord: txt)
    }
    bootstrapListener = listener

    return try await withCheckedThrowingContinuation { continuation in
      let resumed = OSAllocatedUnfairLock(initialState: false)
      let finish: @Sendable (Result<UInt16, Error>) -> Void = { result in
        guard resumed.withLock({ if $0 { return false }; $0 = true; return true }) else { return }
        continuation.resume(with: result)
      }
      listener.stateUpdateHandler = { [weak self] newState in
        Task { @MainActor in
          guard let self, op == self.generation else {
            finish(.failure(SessionFailure.cancelled))
            return
          }
          switch newState {
          case .ready:
            if let port = listener.port?.rawValue, port > 0 {
              finish(.success(port))
            } else {
              finish(.failure(SessionFailure.cancelled))
            }
          case .failed(let error):
            finish(.failure(error))
          case .cancelled:
            finish(.failure(SessionFailure.cancelled))
          default:
            break
          }
        }
      }
      listener.newConnectionHandler = { [weak self] incoming in
        Task { @MainActor in
          self?.acceptBootstrapConnection(incoming, op: op)
        }
      }
      listener.start(queue: listenerQueue)
    }
  }

  private func finishBootstrapAfterPairing() {
    try? bootstrapFramer?.end()
    bootstrapFramer = nil
    bootstrapDeadline = nil
    invitationDeadline = nil
    bootstrapListener?.service = nil
    bootstrapListener?.cancel()
    bootstrapListener = nil
    let oldConn = bootstrapConnection
    bootstrapConnection = nil
    if let oldConn {
      oldConn.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
        oldConn.cancel()
      })
    }
  }

  // MARK: - Bootstrap Port (0x10)

  private func acceptBootstrapConnection(_ incoming: NWConnection, op: UInt64) {
    guard op == generation,
      ephemeralStore.current == nil,
      bootstrapConnection == nil,
      phase == .inviting
    else {
      incoming.cancel()
      return
    }
    bootstrapConnection = incoming
    let framer = GuestBootstrapFramer(now: nowUptime)
    bootstrapFramer = framer
    bootstrapDeadline = nowUptime() + Self.bootstrapAuthTimeoutSeconds
    phase = .authenticating
    status = "Authenticating guest device…"
    maintain()

    let sentInvitation = OSAllocatedUnfairLock(initialState: false)
    incoming.stateUpdateHandler = { [weak self] connState in
      Task { @MainActor in
        guard let self, op == self.generation, self.bootstrapConnection === incoming else { return }
        switch connState {
        case .ready:
          if sentInvitation.withLock({ if $0 { return false }; $0 = true; return true }) {
            if let inv = await self.pairingEngine?.invitation() {
              await self.sendBootstrapFrame(inv, op: op)
            }
          }
        case .failed:
          self.closeBootstrapAttempt(op: op, reason: "Guest bootstrap connection failed.")
        case .cancelled:
          self.closeBootstrapAttempt(op: op, reason: "Guest bootstrap connection closed.")
        default:
          break
        }
      }
    }
    incoming.start(queue: listenerQueue)
    readBootstrapLoop(incoming, op: op)
  }

  private func readBootstrapLoop(_ conn: NWConnection, op: UInt64) {
    let limit = bootstrapFramer?.readLimit ?? 5
    conn.receive(minimumIncompleteLength: 1, maximumLength: limit) {
      [weak self] data, _, isComplete, error in
      Task { @MainActor in
        guard let self, op == self.generation, self.bootstrapConnection === conn else { return }
        if let error {
          Self.logger.notice("Bootstrap read error: \(error.localizedDescription, privacy: .public)")
          self.closeBootstrapAttempt(op: op, reason: "Guest bootstrap interrupted.")
          return
        }
        if let data, !data.isEmpty, var framer = self.bootstrapFramer {
          do {
            var offset = 0
            while offset < data.count {
              if let frame = try framer.feed(data, offset: &offset) {
                self.bootstrapFramer = framer
                if let engine = self.pairingEngine {
                  try await engine.receive(frame)
                }
                guard op == self.generation, self.bootstrapConnection === conn else { return }
                framer = self.bootstrapFramer ?? framer
              }
            }
            self.bootstrapFramer = framer
          } catch {
            self.closeBootstrapAttempt(op: op, reason: "Invalid guest bootstrap frame.")
            return
          }
        }
        if isComplete {
          self.closeBootstrapAttempt(op: op, reason: "Guest closed bootstrap connection.")
          return
        }
        self.readBootstrapLoop(conn, op: op)
      }
    }
  }

  private func sendBootstrapFrame(_ payload: Data, op: UInt64) async {
    guard op == generation, let conn = bootstrapConnection,
      let framed = try? GuestBootstrapFramer.encode(payload)
    else { return }
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      conn.send(content: framed, completion: .contentProcessed { _ in
        continuation.resume()
      })
    }
  }

  private func handlePairingEvent(_ name: String, peer: DeviceIdentity?, op: UInt64) async {
    guard op == generation else { return }
    switch name {
    case "approval":
      localApproved = false
      pendingPeer = peer
      phase = .awaitingApproval
      bootstrapDeadline = nowUptime() + 90
      status = "Approve temporary guest \(peer?.deviceName ?? "Android")?"
      maintain()
    case "paired":
      finishBootstrapAfterPairing()
      localApproved = false
      pendingPeer = nil
      authenticatedPeer = peer
      qrText = nil
      pin = nil
      phase = .reconnecting
      state = "Connecting"
      status = "Guest paired. Connecting encrypted LAN session…"
      updateRemainingSeconds()
      maintain()
    case "cancelled":
      endSession(reason: "Guest pairing cancelled.")
    case "failed":
      endSession(reason: "Guest pairing failed.")
    default:
      break
    }
  }

  private func closeBootstrapAttempt(op: UInt64, reason: String) {
    guard op == generation, ephemeralStore.current == nil else { return }
    try? bootstrapFramer?.end()
    bootstrapFramer = nil
    bootstrapConnection?.cancel()
    bootstrapConnection = nil
    bootstrapDeadline = nil
    let engine = pairingEngine
    Task { [weak self] in
      if let engine, await engine.isExhausted {
        await MainActor.run {
          guard let self, op == self.generation, self.ephemeralStore.current == nil else { return }
          self.endSession(reason: "Too many failed guest pairing attempts.")
        }
        return
      }
      await engine?.abortAttempt()
    }
    if phase == .authenticating || phase == .awaitingApproval {
      phase = .inviting
      localApproved = false
      pendingPeer = nil
      status = reason
    }
    maintain()
  }

  // MARK: - Session Port (0x04)

  private func acceptSessionConnection(_ incoming: NWConnection, op: UInt64) {
    guard op == generation,
      ephemeralStore.current != nil,
      connection == nil
    else {
      incoming.cancel()
      return
    }
    attempt &+= 1
    let currentAttempt = attempt
    let newTransport = LanTcpTransport(incoming, profile: .lanTransfer512)
    transport = newTransport
    let allowCloseFlush = OSAllocatedUnfairLock(initialState: false)
    activeCloseFlush = allowCloseFlush
    handshakeDeadline = nowUptime() + Self.handshakeTimeoutSeconds
    state = "Connecting"
    maintain()

    work?.cancel()
    work = Task { [weak self] in
      guard let self else { return }
      do {
        let handshake = try await SessionHandshakeEngine.guestResponder(
          identity: self.identity,
          ephemeralStore: self.ephemeralStore,
          nowMillis: self.nowMillis)
        let conn = SessionConnection(
          handshake: handshake,
          responder: true,
          capacity: { [weak self] bytes in
            guard let self else { return false }
            let active = await MainActor.run {
              op == self.generation && currentAttempt == self.attempt
            }
            guard active else { return false }
            return await newTransport.capacity(bytes)
          },
          submit: { [weak self] bytes in
            guard let self else { throw SessionFailure.cancelled }
            let active = await MainActor.run {
              op == self.generation && currentAttempt == self.attempt
            }
            guard active || allowCloseFlush.withLock({ $0 }) else { throw SessionFailure.cancelled }
            try await newTransport.submit(bytes)
          },
          data: { [weak self] bytes in
            await self?.received(bytes, op: op, attempt: currentAttempt)
          },
          secured: { [weak self] in
            await newTransport.markSecured()
            await MainActor.run {
              guard let self, op == self.generation, currentAttempt == self.attempt else { return }
              self.handshakeDeadline = nil
              self.reconnectDeadline = nil
              self.authenticatedPeer = self.ephemeralStore.current?.peer
              self.phase = self.draining ? .draining : .connected
              self.state = self.draining ? "Draining" : "Secured"
              self.status = self.draining
                ? "Guest session expiring; finishing active transfer."
                : "Connected to guest \(self.authenticatedPeer?.deviceName ?? "Android")."
              self.maintain()
            }
          },
          controls: true,
          now: self.nowMillis,
          renew: true,
          changed: { [weak self] in
            Task { @MainActor in
              guard let self, op == self.generation, currentAttempt == self.attempt else { return }
              self.channelCapacityChanged()
              self.maintain()
            }
          },
          profile: .lanTransfer512,
          drain: { [weak self] in
            await self?.drainApplication()
          },
          renewalHandshake: { [identity = self.identity, store = self.ephemeralStore, nowMillis = self.nowMillis] in
            try await SessionHandshakeEngine.guestResponder(
              identity: identity,
              ephemeralStore: store,
              nowMillis: nowMillis)
          },
          pingAfterMillis: 10_000,
          pongWithinMillis: 10_000
        )
        guard op == self.generation, currentAttempt == self.attempt else {
          await conn.close()
          await newTransport.close()
          return
        }
        self.connection = conn
        self.maintain()
        await newTransport.start(
          deliver: { [weak self] bytes in
            try await conn.receive(bytes)
            let peerClosed = await conn.closedByPeer
            let isClosed = await conn.isClosed
            if peerClosed || isClosed {
              await MainActor.run {
                self?.handleSessionDisconnect(nil, peerClosed: peerClosed, op: op, attempt: currentAttempt)
              }
            }
          },
          ended: { [weak self] error in
            Task { @MainActor in
              guard let self, op == self.generation, currentAttempt == self.attempt else { return }
              let peerClosed = await conn.closedByPeer
              self.handleSessionDisconnect(error, peerClosed: peerClosed, op: op, attempt: currentAttempt)
            }
          },
          drained: { [weak self] in
            await self?.drainApplication()
          },
          changed: { [weak self] in
            Task { @MainActor in
              guard let self, op == self.generation, currentAttempt == self.attempt else { return }
              await self.connection?.capacityAvailable()
              self.channelCapacityChanged()
              self.maintain()
            }
          })
      } catch {
        guard op == self.generation, currentAttempt == self.attempt else { return }
        self.handleSessionDisconnect(error, op: op, attempt: currentAttempt)
      }
    }
  }

  private func drainApplication() async {
    await applicationDataDrained()
  }

  private func received(_ bytes: Data, op: UInt64, attempt currentAttempt: UInt64) async {
    guard op == generation, currentAttempt == attempt else { return }
    if let connection, connection.maintenanceRevision.withLock({ $0 }) != lastMaintenanceRevision {
      let snapshot = await connection.maintenanceSnapshot
      guard op == generation, currentAttempt == attempt else { return }
      publishMaintenanceSnapshot(snapshot)
    }
    _ = await applicationDataReceived(bytes)
  }

  private func publishMaintenanceSnapshot(_ snapshot: SessionMaintenanceSnapshot) {
    lastMaintenanceRevision = snapshot.revision
    channelMaintenanceChanged(snapshot)
  }

  private func handleSessionDisconnect(_ error: Error?, peerClosed: Bool = false, op: UInt64, attempt currentAttempt: UInt64) {
    guard op == generation, currentAttempt == attempt else { return }
    attempt &+= 1
    handshakeDeadline = nil
    activeCloseFlush = nil
    checking = false
    let oldConn = connection
    connection = nil
    let oldTransport = transport
    transport = nil
    Task {
      await oldConn?.close()
      await oldTransport?.close()
    }
    if peerClosed || ephemeralStore.current == nil || draining {
      endSession(reason: peerClosed ? "Temporary device disconnected." : "Guest session ended.")
      return
    }
    phase = .reconnecting
    state = "Disconnected"
    reconnectDeadline = nowUptime() + Self.reconnectGraceSeconds
    status = "Reconnecting…"
    maintain()
  }

  // MARK: - Deadlines & TTL Drain

  private func maintain() {
    guard phase != .idle else { return }
    let op = generation
    let currentAttempt = attempt
    deadlineWait.schedule(
      now: nowUptime,
      deadline: { [weak self] in
        guard let self, op == self.generation else { return nil }
        let sessionDeadline = await self.connection?.nextDeadline(includeMaintenance: !self.checking)
        guard op == self.generation, currentAttempt == self.attempt else { return nil }
        let ttlTick: TimeInterval? = self.ephemeralStore.current?.expiresAtMillis != nil
          ? self.nowUptime() + 1.0
          : nil
        return [
          self.invitationDeadline,
          self.bootstrapDeadline,
          self.handshakeDeadline,
          self.reconnectDeadline,
          sessionDeadline.map { Double($0) / 1000.0 },
          ttlTick,
        ].compactMap { $0 }.min()
      },
      fire: { [weak self] in
        guard let self, op == self.generation else { return }
        self.tick(op: op, currentAttempt: currentAttempt)
      })
  }

  private func tick(op: UInt64, currentAttempt: UInt64) {
    defer { if op == generation, phase != .idle { maintain() } }
    let now = nowUptime()

    if let invitationDeadline, now >= invitationDeadline, ephemeralStore.current == nil {
      endSession(reason: "Guest invitation expired.")
      return
    }
    if let bootstrapDeadline, now >= bootstrapDeadline, ephemeralStore.current == nil {
      closeBootstrapAttempt(op: op, reason: "Guest bootstrap timed out.")
      return
    }
    if let handshakeDeadline, now >= handshakeDeadline, currentAttempt == attempt {
      handleSessionDisconnect(SessionFailure.expired, op: op, attempt: currentAttempt)
      return
    }
    if let reconnectDeadline, now >= reconnectDeadline, connection == nil {
      endSession(reason: "Temporary device disconnected.")
      return
    }

    updateRemainingSeconds()
    switch ephemeralStore.evaluateExpiry(nowMillis: nowMillis(), transferBusy: isTransferBusy()) {
    case .enterDrain:
      draining = true
      phase = .draining
      state = "Draining"
      status = "Guest time expired. Finishing active transfer…"
      onDrainChanged(true)
    case .draining:
      break
    case .expired:
      endSession(reason: "Guest session time expired.")
      return
    case .active, .none:
      break
    }

    guard let connection, currentAttempt == attempt else { return }
    let runControls = !checking
    if runControls { checking = true }
    Task { [weak self] in
      do {
        try await connection.checkDeadlines()
        if runControls { try await connection.tick() }
      } catch {
        if let self, op == self.generation, currentAttempt == self.attempt {
          self.handleSessionDisconnect(error, op: op, attempt: currentAttempt)
        }
      }
      if let self, op == self.generation, currentAttempt == self.attempt {
        if runControls { self.checking = false }
        self.maintain()
      }
    }
  }

  private func updateRemainingSeconds() {
    guard let expires = ephemeralStore.current?.expiresAtMillis else {
      remainingSeconds = nil
      return
    }
    let delta = max(0, expires - nowMillis())
    remainingSeconds = Int((delta + 999) / 1000)
  }

  private func resolveLocalIPv4s() -> [Data] {
    if let localIPv4sProvider { return localIPv4sProvider() }
    let ips = LanLocalAddress.ipv4s(interfaceIndices: activeInterfaces, limit: GuestQR.maxIPv4Count)
    return ips.compactMap { GuestQR.ipv4Bytes($0) }
  }

  private func observeLocalPath() {
    guard pathMonitor == nil else { return }
    let monitor = NWPathMonitor()
    pathMonitor = monitor
    monitor.pathUpdateHandler = { [weak self] path in
      let interfaces = path.availableInterfaces
        .filter { $0.type == .wifi || $0.type == .wiredEthernet }
        .sorted { left, right in
          if left.type != right.type { return left.type == .wifi }
          return left.index < right.index
        }
        .map(\.index)
      Task { @MainActor in
        self?.activeInterfaces = interfaces
      }
    }
    monitor.start(queue: .main)
  }
}
