// SPDX-License-Identifier: GPL-3.0-or-later
// Owns trusted BLE admission, session lifecycle and automatic availability for both Mac surfaces.
import AppKit
import Foundation
import Observation
import OSLog

enum SessionConnectionCheck {
  static let request = Data("aniCe connection check".utf8)
  static let reply = Data("aniCe connection check reply".utf8)
}

struct SessionStartupRecovery {
  private var failures = 0
  private(set) var stableDeadline: TimeInterval?
  mutating func secured(_ now: TimeInterval) { stableDeadline = now + 15 }
  mutating func retired() { stableDeadline = nil }
  mutating func tick(_ now: TimeInterval) {
    if let stableDeadline, now >= stableDeadline { failures = 0; self.stableDeadline = nil }
  }
  mutating func nextDelay() -> TimeInterval {
    let delays: [TimeInterval] = [2, 5, 15, 30, 60, 90]
    let delay = delays[min(failures, delays.count - 1)]
    failures = min(failures + 1, delays.count)
    stableDeadline = nil
    return delay
  }
}

@Observable @MainActor final class MacSessionModel {
  private static let logger = Logger(subsystem: "io.github.anisharyal09.anice", category: "BLE lifecycle")
  private static let pauseUntilKey = "session.pausedUntil"
  var state = "Disconnected" {
    didSet {
      if state != "Secured" { checkPending = false }
      channelStateChanged()
    }
  }
  var status = "Allow your trusted Android device to connect."
  var selectedPeer: DeviceIdentity?
  var allowing = false
  var remaining: Int { allowing ? Int(ceil(max(0, (windowDeadline ?? now()) - now()))) : 0 }
  var receivedChecks = 0
  private var checkPending = false
  private(set) var automatic = false
  var automaticArmed: Bool { automatic && connectionPauseStatus == nil }
  private var suspended = false
  private var sleeping = false
  private var quitting = false
  private var restart: Task<Void, Never>?
  private var pauseResumeTask: Task<Void, Never>?
  @ObservationIgnored private var pauseNoticeTask: Task<Void, Never>?
  @ObservationIgnored private var pauseNoticeDeadline: Task<Void, Never>?
  @ObservationIgnored private var pendingPause: UUID?
  @ObservationIgnored private var pauseTeardown: (@MainActor () -> Void)?
  private var radioBlocked = false
  private var startupRecovery = SessionStartupRecovery()
  private var cooldownUntil: TimeInterval?
  private let preferences: UserDefaults?
  var beforeAllow: () -> Void = {}
  private let now: () -> TimeInterval
  private let wallNow: () -> Date
  private let wait: (TimeInterval) async throws -> Void
  private let peers: SessionPeerReservation
  private(set) var authenticatedPeer: DeviceIdentity?
  private let identity: IdentityService
  private let adapter: any SessionPeripheralAdapter
  private let store: @MainActor () async throws -> PeerTrustStore
  private var trustLocation: URL?
  var channelStateChanged: () -> Void = {}
  var channelCapacityChanged: () -> Void = {}
  var applicationDataDrained: () async -> Void = {}
  var applicationDataReceived: (Data) async -> Bool = { _ in false }
  var channelToken: String? { state == "Secured" && connection != nil ? "\(generation)-\(attempt)":nil }
  /// Identifies the current session or pending connection attempt so confirmations cannot close a replacement.
  var connectionAttemptToken: String? {
    (allowing || state != "Disconnected" || connection != nil) ? "\(generation)-\(attempt)" : nil
  }
  func sendData(_ bytes: Data) async throws {
    // Freeze ownership before the actor hop so an old send cannot retire a replacement channel.
    let token=channelToken
    guard let connection, state == "Secured", adapter.sessionCapacity(bytes.count + 31) else { throw SessionBackpressure() }
    let ready = await connection.applicationAvailable
    guard token == channelToken, self.connection === connection else { throw SessionFailure.cancelled }
    guard ready else { throw SessionBackpressure() }
    do { try await connection.sendData(bytes) }
    catch is SessionBackpressure { throw SessionBackpressure() }
    catch {
      if error is CancellationError, await !connection.isClosed { throw error }
      if channelToken == token {
        let expiration = await connection.expiration
        let peerClosed = await connection.closedByPeer
        if channelToken == token { finish(error, expiration: expiration, peerClosed: peerClosed) }
      }
      throw error
    }
    guard channelToken==token else { throw SessionFailure.cancelled }
  }
  private var connection: SessionConnection?
  // Generation identifies the allow window; attempt separately identifies its one candidate.
  private var generation = 0
  private var attempt = 0
  private var admission = SessionAdmissionWindow()
  private var failures: Int { admission.failures }
  private var admitted: Bool { admission.admitted }
  private var windowDeadline: TimeInterval? { admission.deadline }
  private var handshakeDeadline: TimeInterval?
  private var startupDeadline: TimeInterval?
  @ObservationIgnored private let deadlineWait = SessionDeadlineWait()
  var maintenanceDeadline: TimeInterval? { deadlineWait.deadline }
  private var checking = false
  private var work: Task<Void, Never>?
  private var inputCount = 0
  private var inputBytes = 0
  private var observers = [NSObjectProtocol]()
  private(set) var connectionPauseStatus: String?
  var automaticPauseEnded: () -> Void = {}
  /// Sends the authenticated pause notice before this model retires an established session.
  var pauseNotice: (@MainActor (Date?) async -> Void)?
  /// Gates linked transport work now and returns generation-scoped teardown for after the notice.
  var prepareLinkedPause: (@MainActor () -> (@MainActor () -> Void))?
  /// Clears a mirrored peer pause after local Resume or explicit Connect.
  var pauseResumed: (@MainActor () -> Void)?
  var connectionClockChanged: () -> Void = {}
  init(
    identity: IdentityService, adapter: any SessionPeripheralAdapter,
    store: @escaping @MainActor () async throws -> PeerTrustStore,
    now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
    preferences: UserDefaults? = nil,
    peers: SessionPeerReservation? = nil,
    wallNow: @escaping () -> Date = Date.init,
    wait: @escaping (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
  ) {
    self.peers = peers ?? SessionPeerReservation()
    self.now = now
    self.wallNow = wallNow
    self.identity = identity
    self.adapter = adapter
    self.store = store
    self.preferences = preferences
    self.wait = wait
    for (name, object) in [(IdentityService.invalidated, identity as AnyObject?),
                           (PeerTrustStore.invalidated, nil)] {
      observers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) {
        [weak self] notification in
        let location = (notification.object as? PeerTrustStore)?.location ?? (notification.object as? URL)
        MainActor.assumeIsolated {
          guard let self else { return }
          if name == PeerTrustStore.invalidated {
            guard let location, location == self.trustLocation else { return }
          }
          self.retireTrust()
        }
      })
    }
    observers.append(
      NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
      ) { [weak self] _ in MainActor.assumeIsolated { self?.sleep() } })
    observers.append(
      NSWorkspace.shared.notificationCenter.addObserver(
        forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
      ) { [weak self] _ in MainActor.assumeIsolated { self?.wake() } })
    observers.append(
      NotificationCenter.default.addObserver(
        forName: NSApplication.willTerminateNotification, object: nil, queue: .main
      ) { [weak self] _ in MainActor.assumeIsolated { self?.quit() } })
    for name in [NSApplication.didBecomeActiveNotification, NSNotification.Name.NSSystemClockDidChange] {
      observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
        [weak self] _ in MainActor.assumeIsolated { self?.reconcileConnectionPause() }
      })
    }
  }
  func restoreAutomatic() {
    guard preferences?.bool(forKey: "session.automatic") == true else { return }
    if preferences?.bool(forKey: "session.paused") == true {
      guard preferences?.object(forKey: Self.pauseUntilKey) != nil else {
        // A missing resume marker means a manual Disconnect or retired trust, not a saved pause.
        automatic = false
        preferences?.set(false, forKey: "session.automatic")
        updateConnectionPauseStatus()
        return
      }
      automatic = true
      updateConnectionPauseStatus()
      if let deadline = automaticPauseDeadline, deadline > wallNow() { schedulePauseResume() }
      else if automaticPauseDeadline != nil { resumeAutomaticPause() }
      return
    }
    automatic = true
    updateConnectionPauseStatus()
    allow()
  }
  func setAutomatic(_ enabled: Bool) {
    invalidatePauseNotice()
    pauseResumeTask?.cancel(); pauseResumeTask = nil
    cooldownUntil = nil
    automatic = enabled
    preferences?.set(enabled, forKey: "session.automatic")
    preferences?.set(false, forKey: "session.paused")
    preferences?.removeObject(forKey: Self.pauseUntilKey)
    updateConnectionPauseStatus()
    if enabled { pauseResumed?() }
    automaticPauseEnded()
    preferences?.set(selectedPeer?.deviceId, forKey: "session.target")
    preferences?.set(selectedPeer?.fingerprint, forKey: "session.fingerprint")
    preferences?.removeObject(forKey: "session.local") // Explicit setup binds the current identity anew.
    if enabled {
      suspended = false
      if allowing {
        let current = connection
        Task { await current?.enableRenewal() }
      } else { allow() }
    } else { cancel() }
  }
  func suspendAutomatic() { suspended = true; cancel() }
  func resumeAutomatic() {
    suspended = false
    if automatic, preferences?.bool(forKey: "session.paused") == true,
      let deadline = automaticPauseDeadline, deadline <= wallNow() {
      resumeAutomaticPause()
      return
    }
    if automatic && isAutomaticPauseActive { schedulePauseResume(); return }
    if automatic && !sleeping && !quitting && !allowing {
      if let until = cooldownUntil, now() < until { reopen(after: until - now()) }
      else { allow() }
    }
  }
  func sleep() { invalidatePauseNotice(); sleeping = true; cancel() }
  func wake() { sleeping = false; resumeAutomatic() }
  func quit() { invalidatePauseNotice(); quitting = true; cancel() }
  func retireTrust() {
    pauseAutomaticUntilConnect()
    cancel()
  }
  private func reopen(after delay: TimeInterval = 0) {
    let old = connection
    cancel()
    guard automatic, !isAutomaticPauseActive, !suspended, !sleeping, !quitting else { return }
    let op = generation
    let wait = wait
    status = delay > 0 ? "Waiting before allowing nearby connections." : "Waiting nearby."
    restart = Task { [weak self] in
      // Close keys before opening the next candidate slot; fresh sessions never overlap.
      await old?.close()
      if delay > 0 { try? await wait(delay) }
      guard let self, !Task.isCancelled, op == self.generation, self.automatic,
        !self.suspended, !self.sleeping, !self.quitting else { return }
      self.allow()
    }
  }
  /// Explicit Connect resumes an active pause and ignores a recovery cooldown.
  func connectDevice(_ peer: DeviceIdentity?, alongside lan: MacLanSessionModel) {
    if let peer, let current = peers.peer,
      current.deviceId != peer.deviceId || current.fingerprint != peer.fingerprint || current.publicKey != peer.publicKey {
      status = "Disconnect the other device before connecting to this phone."
      return
    }
    if let peer { selectedPeer = peer }
    allowExplicit()
    lan.connectAlongside(peer ?? selectedPeer)
  }

  func allowExplicit() {
    invalidatePauseNotice()
    cooldownUntil = nil
    if preferences?.bool(forKey: "session.automatic") == true,
      preferences?.bool(forKey: "session.paused") == true {
      if preferences?.object(forKey: Self.pauseUntilKey) != nil {
        resumeAutomaticPause()
      } else {
        // Resuming after a manual Disconnect restores the saved Auto connect choice.
        pauseResumeTask?.cancel(); pauseResumeTask = nil
        pauseResumed?()
        automatic = true
        preferences?.set(false, forKey: "session.paused")
        updateConnectionPauseStatus()
        automaticPauseEnded()
        if !suspended && !sleeping && !quitting && !allowing { allow() }
      }
    } else {
      pauseResumed?()
      guard !allowing else { return }
      allow()
    }
  }
  func allow() {
    if automatic, preferences?.bool(forKey: "session.paused") == true,
      let deadline = automaticPauseDeadline, deadline <= wallNow() {
      resumeAutomaticPause()
      return
    }
    if automatic && (suspended || sleeping || quitting) { return }
    if automatic && isAutomaticPauseActive { schedulePauseResume(); return }
    if automatic, let until = cooldownUntil, now() < until { return }
    invalidatePauseNotice()
    cancel()
    beforeAllow()
    allowing = true
    status = "Starting Bluetooth…"
    receivedChecks = 0
    // Freeze the target for this window; window and companion share the editable selection.
    // Validate a remembered selection against the live journal before opening the radio.
    // Display-list loading is asynchronous and must not decide whether a window can start.
    let target = selectedPeer
    let op = generation
    // The finite startup task owns the model; stored radio/deadline callbacks remain weak.
    work = Task { [self] in
      do {
        let local = try await identity.publicIdentity()
        let trust = try await store()
        let peers = trust.list(localFingerprint: local.fingerprint).filter { $0.peer.platform == "android" }
        if automatic && peers.isEmpty { throw SessionFailure.untrustedPeer }
        var target = target ?? self.peers.peer ?? (peers.count == 1 ? peers.first?.peer : nil)
        if automatic, let saved = preferences?.string(forKey: "session.target") {
          let matches = peers.filter { $0.peer.deviceId == saved && $0.peer.fingerprint == preferences?.string(forKey: "session.fingerprint") }
          guard matches.count == 1 else { throw SessionFailure.untrustedPeer }
          target = matches[0].peer
          selectedPeer = target
        }
        if automatic, let previous = preferences?.string(forKey: "session.local") {
          guard previous == local.fingerprint else { throw SessionFailure.untrustedPeer }
        }
        if automatic { preferences?.set(local.fingerprint, forKey: "session.local") }
        target = target ?? self.peers.peer
        if let target {
          let matches = trust.list(localFingerprint: local.fingerprint).filter {
            $0.peer.deviceId == target.deviceId && $0.peer.fingerprint == target.fingerprint
              && $0.peer.publicKey == target.publicKey
          }
          guard matches.count == 1 else { throw SessionFailure.untrustedPeer }
        }
        guard op == generation else { return }
        guard self.peers.acquire("ble", peer: target, local: local.fingerprint) else {
          cancel()
          status = "Waiting for the other device connection to end."
          if automatic { reopen(after: 2) }
          return
        }
        trustLocation = trust.location
        installCallbacks(op, target: target)
        adapter.sessionChanged = { [weak self] in
          guard let self, op == self.generation else { return }
          self.channelCapacityChanged()
          self.tick()
        }
        startupDeadline = now() + 10
        adapter.begin(
          event: { [weak self] event in
            guard let self, op == self.generation, self.allowing else { return }
            defer { self.startMaintenance() }
            switch event {
            case .permissionPending:
              if self.connection != nil { self.blocked(event) }
              self.startupDeadline = nil
              self.status = "Allow Bluetooth access to accept connections."
            case .initializing:
              if self.connection != nil { self.blocked(.resetting) }
              if self.startupDeadline == nil { self.startupDeadline = self.now() + 10 }
            case .available:
              if self.radioBlocked {
                // Radio recovery starts a fresh trust/reservation check, not the retired candidate slot.
                self.radioBlocked = false
                if self.automatic { self.reopen() } else { self.allow() }
              } else { self.adapter.publish() }
            case .published: self.adapter.advertise()
            case .advertising:
              self.startupDeadline = nil
              self.admission.open(self.now())
              if !self.admitted && self.failures == 0 {
                self.status = self.automatic ? "Waiting nearby." :
                  target.map { "Waiting for \($0.deviceName). On that phone, tap Connect." }
                  ?? "Waiting for one trusted Android. On your phone, tap Connect."
              }
            case .off, .resetting, .denied, .unsupported:
              self.blocked(event)
            default:
              self.failWindow(
                "Bluetooth startup failed. Waiting to retry.", transient: true)
            }
          },
          read: { matches, offset in
            guard matches else { return .unknownCharacteristic }
            guard offset == 0 else { return .invalidOffset }
            guard let nonce = try? PeripheralDiscoverySession.secureNonce(),
              let data = try? BlePayloadCodec.encode(nonce: nonce)
            else { return .unavailable }
            return .value(data)
          })
        startMaintenance()
      } catch {
        if op == generation {
          automatic = false
          preferences?.set(true, forKey: "session.paused")
          Self.logger.error("Session start failed: \(String(describing: error), privacy: .public)")
          if let identity = error as? IdentityError, let message = identity.errorDescription {
            failWindow(message)
          } else {
            failWindow("Trusted devices or identity access are unavailable. Check access and retry.")
          }
        }
      }
    }
  }
  private func installCallbacks(_ op: Int, target: DeviceIdentity?) {
    // Subscription admits one candidate, not an authenticated identity. EDHOC enforces the target.
    adapter.sessionAdmitted = { [weak self] in
      guard let self, op == self.generation, self.allowing, !self.isAutomaticPauseActive,
        self.admission.claim(self.now()) else {
        return false
      }
      Self.logger.notice("BLE admitted generation=\(op) attempt=\(self.attempt)")
      self.handshakeDeadline = self.now() + 30
      self.startMaintenance()
      self.state = "Connecting"
      self.status = "Authenticating a trusted device…"
      let candidate = self.attempt
      // Retain the attempt owner until construction finishes, not in channel callbacks.
      self.work = Task { [self] in
        do {
          let trust = try await self.store()
          let handshake = try await SessionHandshakeEngine.responder(
            identity: self.identity, trust: trust, selectedPeer: target)
          guard op == self.generation, candidate == self.attempt, self.admitted else {
            await handshake.close()
            return
          }
          self.connection = SessionConnection(
            handshake: handshake, responder: true,
            capacity: { [weak self] bytes in await self?.capacity(bytes, op, candidate) ?? false },
            submit: { [weak self] bytes in
              guard let self else { throw SessionFailure.cancelled }
              try await self.submit(bytes, op, candidate)
            },
            data: { [weak self] bytes in await self?.received(bytes, op, candidate) },
            secured: { [weak self] in await self?.secured(op, candidate) }, controls: true,
            renew: self.automatic,
            changed: { [weak self] in Task { @MainActor in
              guard let self, op == self.generation, candidate == self.attempt else { return }
              self.startMaintenance(); self.channelCapacityChanged()
            } }, drain: { [weak self] in
              guard let self else { return }
              await self.drainApplication(op, candidate)
            })
          self.startMaintenance()
        } catch {
          if op == self.generation, candidate == self.attempt {
            self.failCandidate("Authentication could not start. Retry from Android.")
          }
        }
      }
      return true
    }
    adapter.sessionWrite = { [weak self] bytes in
      guard let self, op == self.generation, self.admitted, self.inputCount < 8,
        self.inputBytes + bytes.count <= 32768
      else { return false }
      let candidate = self.attempt
      if bytes.first != 6 { Self.logger.notice("BLE receive generation=\(op) attempt=\(self.attempt) envelope=\(bytes.first ?? 0) bytes=\(bytes.count)") }
      self.inputCount += 1
      self.inputBytes += bytes.count
      // Chain bounded input work so handshake, readiness and records preserve transport order.
      let previous = self.work
      self.work = Task {
        await previous?.value
        guard op == self.generation, candidate == self.attempt, self.admitted,
          let engine = self.connection
        else { return }
        // One active receive buffer is separate from the eight queued logical envelopes.
        self.inputCount -= 1
        self.inputBytes -= bytes.count
        do {
          try await engine.receive(bytes)
          guard op == self.generation, candidate == self.attempt else { return }
          if bytes.first == 3 { self.handshakeDeadline = self.now() + 10 }
          self.startMaintenance()
          if await engine.isClosed {
            if self.automatic { self.reopen() }
            else { self.cancel(); self.status = "Disconnected by your Android device." }
          }
        } catch {
          if op == self.generation, candidate == self.attempt {
            let expiration = await engine.expiration
            let peerClosed = await engine.closedByPeer
            guard op == self.generation, candidate == self.attempt else { return }
            self.finish(error, expiration: expiration, peerClosed: peerClosed)
          }
        }
      }
      return true
    }
    adapter.sessionDisconnect = { [weak self] in
      guard let self, op == self.generation, self.admitted else { return }
      self.failCandidate("Connection ended. Retry from Android.")
    }
  }
  private func capacity(_ bytes: Int, _ op: Int, _ candidate: Int) -> Bool {
    op == generation && candidate == attempt && adapter.sessionCapacity(bytes)
  }
  private func submit(_ bytes: Data, _ op: Int, _ candidate: Int) async throws {
    guard op == generation, candidate == attempt, admitted else { throw SessionFailure.cancelled }
    try await adapter.sendSession(bytes)
    guard op == generation, candidate == attempt else { throw SessionFailure.cancelled }
  }
  private func secured(_ op: Int, _ candidate: Int) async {
    guard op == generation, candidate == attempt, let connection else { return }
    do {
      let peer = try await connection.authenticatedPeer()
      guard op == generation, candidate == attempt else { return }
      guard peers.authenticate("ble", peer: peer) else { throw SessionFailure.untrustedPeer }
      Self.logger.notice("BLE secured generation=\(op) attempt=\(candidate)")
      authenticatedPeer = peer
      handshakeDeadline = nil
      state = "Secured"
      startupRecovery.secured(now())
      status = "Secured with \(peer.deviceName) · \(peer.fingerprint.prefix(8))."
      // Every authenticated operation validates current identity protection and peer trust.
      startMaintenance()
    } catch {
      if op == generation, candidate == attempt {
        failCandidate("The authenticated device is no longer available. Retry from Android.")
      }
    }
  }
  private func drainApplication(_ op: Int, _ candidate: Int) async {
    guard op == generation, candidate == attempt else { return }
    await applicationDataDrained()
  }
  private func received(_ bytes: Data, _ op: Int, _ candidate: Int) async {
    guard op == generation, candidate == attempt else { return }
    if bytes == SessionConnectionCheck.request {
      receivedChecks += 1
      status = "Bluetooth check received."
      Task { [weak self] in
        guard let self, op == self.generation, candidate == self.attempt else { return }
        do { try await self.sendData(SessionConnectionCheck.reply) }
        catch {
          if op == self.generation, candidate == self.attempt, self.status == "Bluetooth check received." {
            self.status = "Bluetooth check received, but its reply could not be sent."
          }
        }
      }
    } else if bytes == SessionConnectionCheck.reply {
      if checkPending { checkPending = false; status = "Bluetooth check confirmed." }
    } else {
      _ = await applicationDataReceived(bytes)
    }
  }
  private func startMaintenance() {
    guard allowing else { return }
    let op = generation
    let candidate = attempt
    deadlineWait.schedule(now: now, deadline: { [weak self] in
      guard let self, op == self.generation, candidate == self.attempt else { return nil }
      let session: Int64?
      if self.checking { session = nil } else { session = await self.connection?.nextDeadline() }
      guard op == self.generation, candidate == self.attempt else { return nil }
      return [self.startupDeadline, self.startupRecovery.stableDeadline, self.admitted ? self.handshakeDeadline : self.windowDeadline,
        self.adapter.sessionDeadline, session.map { Double($0) / 1000 }].compactMap { $0 }.min()
    }, fire: { [weak self] in
      guard let self, op == self.generation, candidate == self.attempt else { return }
      self.tick()
    })
  }
  func tick() {
    guard allowing else { return }
    defer { startMaintenance() }
    let now = now()
    if state == "Secured" { startupRecovery.tick(now) }
    if let startupDeadline, now >= startupDeadline {
      failWindow("Bluetooth took too long to start. Waiting to retry.", transient: true)
      return
    }
    if admitted, let handshakeDeadline, now >= handshakeDeadline {
      failCandidate("Authentication took too long. Retry from Android.")
      return
    }
    if !admitted, let windowDeadline, now >= windowDeadline {
      if automatic {
        reopen()
        return
      }
      cancel()
      status = "Connection window expired. Choose Connect to reopen it."
      return
    }
    do { try adapter.tickSessionTransport() } catch {
      failCandidate("Fragment assembly timed out. Retry from Android.")
      return
    }
    guard admitted, !checking, let connection else { return }
    checking = true
    let op = generation
    let candidate = attempt
    Task {
      do { try await connection.tick() } catch {
        if op == generation, candidate == attempt {
          let expiration = await connection.expiration
          let peerClosed = await connection.closedByPeer
          guard op == generation, candidate == attempt else { return }
          finish(error, expiration: expiration, peerClosed: peerClosed)
        }
      }
      if op == generation, candidate == attempt { checking = false; startMaintenance() }
    }
  }
  private func finish(_ error: Error, expiration: SessionExpiry?, peerClosed: Bool) {
    Self.logger.notice("BLE ended: \(String(describing: error), privacy: .public) state=\(self.state, privacy: .public) expiry=\(String(describing: expiration), privacy: .public) peerClosed=\(peerClosed)")
    if automatic {
      if state != "Secured" {
        failCandidate("That connection could not authenticate. Waiting for a trusted device.")
      } else if error as? SessionFailure == .untrustedPeer {
        retireTrust()
        status = "Trust changed. Check your paired devices before enabling automatic connections."
      } else { reopen(after: startupRecovery.nextDelay()) }
      return
    }
    if let failure = error as? SessionFailure, failure == .controlTimeout {
      cancel()
      status = "Your Android device stopped responding. Choose Connect to reconnect."
      return
    }
    if peerClosed {
      cancel()
      status = "Your Android device ended the session."
      return
    }
    if let failure = error as? SessionFailure, failure == .expired {
      switch expiration {
      case .idle:
        cancel()
        status = "Idle for 2 minutes. Choose Connect to reconnect."
      case .lifetime:
        cancel()
        status = "The one-hour session ended. Choose Connect to reconnect."
      case .recordLimit:
        cancel()
        status = "Session message limit reached. Choose Connect to reconnect."
      case .readiness, nil:
        failCandidate("Connection confirmation timed out. Retry from Android.")
      }
    } else if let failure = error as? SessionFailure, failure == .untrustedPeer {
      failCandidate(
        "This device is not allowed for this connection. Check your selection and trusted devices.")
    } else if let failure = error as? SessionFailure, failure == .cancelled {
      failCandidate("The secure connection was interrupted. Retry from Android.")
    } else {
      failCandidate("The secure connection was interrupted. Retry from Android.")
    }
  }

  private func failCandidate(_ reason: String) {
    Self.logger.notice("BLE candidate ended: \(reason, privacy: .public) state=\(self.state, privacy: .public) queued=\(self.inputCount)")
    let wasSecured = state == "Secured"
    startupRecovery.retired()
    let canResume = admission.retire(now())
    attempt += 1
    checking = false
    inputBytes = 0
    inputCount = 0
    adapter.retirePairingConnection()
    let old = connection
    work = nil
    state = automatic ? "Disconnected" : "Failed"
    status = automatic ? "Waiting nearby." : reason
    if wasSecured || !canResume {
      if automatic {
        if !wasSecured && failures >= 5 { cooldownUntil = now() + 120 }
        reopen(after: wasSecured ? startupRecovery.nextDelay() : failures >= 5 ? 120 : 0)
      } else { failWindow(reason) }
    } else {
      connection = nil
      startMaintenance()
      let op = generation, candidate = attempt
      work = Task { [weak self] in
        await old?.close()
        guard let self, op == self.generation, candidate == self.attempt, self.allowing else { return }
        self.adapter.resumeSessionAdvertising()
      }
    }
  }
  private func failWindow(_ reason: String, transient: Bool = false) {
    if transient && automatic && !suspended && !sleeping && !quitting {
      let delay = startupRecovery.nextDelay()
      Self.logger.notice("BLE startup recovery generation=\(self.generation) delay=\(delay)")
      reopen(after: delay)
      return
    }
    cancel()
    state = "Failed"
    status = reason
  }
  private func blocked(_ event: PeripheralEvent) {
    // Keep the native observer alive; a radio state change, not a retry timer, resumes availability.
    restart?.cancel(); restart = nil
    radioBlocked = true
    startupRecovery.retired()
    startupDeadline = nil
    handshakeDeadline = nil
    attempt += 1
    admission.clear()
    checking = false
    inputCount = 0; inputBytes = 0
    adapter.retirePairingConnection()
    let old = connection
    connection = nil; work = nil; authenticatedPeer = nil
    peers.release("ble")
    state = "Disconnected"
    switch event {
    case .denied: status = "Allow Bluetooth access in System Settings."
    case .unsupported: status = "Bluetooth is not supported on this Mac."
    default: status = "Waiting for Bluetooth."
    }
    Task { await old?.close() }
  }
  func checkConnection() {
    guard state == "Secured", let connection, !checkPending else { return }
    let op = generation
    let candidate = attempt
    checkPending = true
    status = "Checking Bluetooth connection…"
    Task {
      do {
        try await connection.sendData(SessionConnectionCheck.request)
        guard op == generation, candidate == attempt, checkPending else { return }
        status = "Bluetooth check sent. Waiting for a reply."
        try await Task.sleep(for: .seconds(5))
        guard op == generation, candidate == attempt, checkPending else { return }
        checkPending = false
        status = "No reply to the Bluetooth check. Check the Android connection."
      } catch is SessionBackpressure {
        if op == generation, candidate == attempt { checkPending = false; status = "Bluetooth check could not be sent. Try again." }
      } catch is CancellationError {
        return
      } catch {
        if op == generation, candidate == attempt {
          checkPending = false
          failWindow("Connection check could not be sent. Choose Connect and retry.")
        }
      }
    }
  }
  private func pauseAutomaticUntilConnect() {
    invalidatePauseNotice()
    pauseResumeTask?.cancel(); pauseResumeTask = nil
    automatic = false
    preferences?.set(true, forKey: "session.paused")
    preferences?.removeObject(forKey: Self.pauseUntilKey)
    updateConnectionPauseStatus()
  }

  func disconnect() {
    // Stop outranks renewal/recovery; persist the pause before any suspended close.
    pauseAutomaticUntilConnect()
    disconnectAndCancel()
  }

  /// Cancels the current admission or connection, pausing Auto connect until Connect is chosen.
  func cancelAttempt() {
    guard state != "Secured" else { return }
    if automatic {
      pauseAutomaticUntilConnect()
    } else {
      invalidatePauseNotice()
    }
    cancel()
    status = "Connection canceled."
  }

  func pauseAutomatic(for duration: TimeInterval?) {
    guard automatic || preferences?.bool(forKey: "session.automatic") == true else { return }
    invalidatePauseNotice()
    pauseResumeTask?.cancel(); pauseResumeTask = nil
    automatic = true
    preferences?.set(true, forKey: "session.automatic")
    preferences?.set(true, forKey: "session.paused")
    if let duration {
      preferences?.set(wallNow().addingTimeInterval(duration).timeIntervalSince1970, forKey: Self.pauseUntilKey)
    } else {
      preferences?.set(0.0, forKey: Self.pauseUntilKey)
    }
    updateConnectionPauseStatus()
    let linkedTeardown = prepareLinkedPause?()
    // Only an already-secured link can deliver metadata; retire unfinished admission immediately.
    if state != "Secured" { cancel() }
    let op = generation
    let token = UUID()
    pendingPause = token
    pauseTeardown = { [weak self] in
      linkedTeardown?()
      guard let self, op == self.generation else { return }
      self.disconnectAndCancel()
    }
    let until = automaticPauseDeadline
    if let pauseNotice {
      pauseNoticeTask = Task { [weak self] in
        guard self?.pendingPause == token, !Task.isCancelled else { return }
        await pauseNotice(until)
        guard !Task.isCancelled else { return }
        self?.finishPauseNotice(token)
      }
      // A nonce-owned send may outlive cancellation; teardown must not wait on that producer.
      pauseNoticeDeadline = Task { [weak self] in
        do { try await Task.sleep(for: .seconds(1)) } catch { return }
        self?.finishPauseNotice(token)
      }
    } else {
      finishPauseNotice(token)
    }
    if automaticPauseDeadline != nil { schedulePauseResume() }
  }

  func resumeAutomaticPause() {
    pauseResumeTask?.cancel(); pauseResumeTask = nil
    guard preferences?.bool(forKey: "session.automatic") == true,
      preferences?.object(forKey: Self.pauseUntilKey) != nil else { return }
    invalidatePauseNotice()
    pauseResumed?()
    automatic = true
    preferences?.set(false, forKey: "session.paused")
    preferences?.removeObject(forKey: Self.pauseUntilKey)
    updateConnectionPauseStatus()
    automaticPauseEnded()
    if !suspended && !sleeping && !quitting && !allowing { allow() }
  }

  func reconcileConnectionPause() {
    connectionClockChanged()
    if automatic, preferences?.bool(forKey: "session.paused") == true,
      let deadline = automaticPauseDeadline, deadline <= wallNow() {
      resumeAutomaticPause()
      return
    }
    updateConnectionPauseStatus()
    if automatic && isAutomaticPauseActive { schedulePauseResume() }
  }

  private func finishPauseNotice(_ token: UUID) {
    guard pendingPause == token, isAutomaticPauseActive else { return }
    let teardown = pauseTeardown
    invalidatePauseNotice()
    teardown?()
  }

  private func invalidatePauseNotice() {
    pendingPause = nil
    pauseTeardown = nil
    pauseNoticeTask?.cancel(); pauseNoticeTask = nil
    pauseNoticeDeadline?.cancel(); pauseNoticeDeadline = nil
  }

  private var automaticPauseDeadline: Date? {
    guard let timestamp = preferences?.object(forKey: Self.pauseUntilKey) as? Double, timestamp > 0 else { return nil }
    return Date(timeIntervalSince1970: timestamp)
  }

  private var isAutomaticPauseActive: Bool {
    guard preferences?.bool(forKey: "session.paused") == true,
      preferences?.object(forKey: Self.pauseUntilKey) != nil else { return false }
    return automaticPauseDeadline.map { $0 > wallNow() } ?? true
  }

  private func updateConnectionPauseStatus() {
    guard automatic, preferences?.bool(forKey: "session.paused") == true,
      preferences?.object(forKey: Self.pauseUntilKey) != nil else {
      connectionPauseStatus = nil
      return
    }
    if let deadline = automaticPauseDeadline, deadline > wallNow() {
      connectionPauseStatus = "Paused until \(deadline.formatted(date: .omitted, time: .shortened))"
    } else {
      connectionPauseStatus = "Paused"
    }
  }

  private func schedulePauseResume() {
    guard let deadline = automaticPauseDeadline else { return }
    pauseResumeTask?.cancel()
    let expected = deadline.timeIntervalSince1970
    pauseResumeTask = Task { [weak self] in
      guard let self else { return }
      do { try await self.wait(max(0, deadline.timeIntervalSince(self.wallNow()))) } catch { return }
      guard !Task.isCancelled,
        self.preferences?.bool(forKey: "session.automatic") == true,
        self.preferences?.bool(forKey: "session.paused") == true,
        self.preferences?.double(forKey: Self.pauseUntilKey) == expected else { return }
      if deadline > self.wallNow() { self.schedulePauseResume() }
      else { self.resumeAutomaticPause() }
    }
  }

  private func disconnectAndCancel() {
    guard let connection else {
      cancel()
      return
    }
    // Retire presentation/admission immediately; explicit Connect can replace this bounded close.
    allowing = false
    state = "Disconnected"
    status = "Disconnecting…"
    let op = generation
    Task {
      try? await connection.disconnect()
      if op == generation { cancel() }
    }
    Task {
      try? await Task.sleep(for: .milliseconds(500))
      if op == generation { cancel() }
    }
  }
  func cancel() {
    // Invalidate callbacks and suspended signing before retiring transport/key ownership.
    generation += 1
    radioBlocked = false
    restart?.cancel()
    restart = nil
    attempt += 1
    allowing = false
    admission.clear()
    checking = false
    deadlineWait.cancel()
    startupDeadline = nil
    startupRecovery.retired()
    inputCount = 0
    inputBytes = 0
    handshakeDeadline = nil
    adapter.sessionWrite = nil
    adapter.sessionDisconnect = nil
    adapter.sessionChanged = nil
    adapter.sessionAdmitted = nil
    adapter.stop()
    let old = connection
    connection = nil
    work = nil
    authenticatedPeer = nil
    peers.release("ble")
    Task { await old?.close() }
    state = "Disconnected"
    status = "Disconnected. Choose Connect to reconnect."
  }
}
