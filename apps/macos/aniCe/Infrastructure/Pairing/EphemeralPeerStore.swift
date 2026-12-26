// SPDX-License-Identifier: GPL-3.0-or-later
// Retains at most one in-memory guest peer credential, TTL drain state, and same-peer conflict checks.
import Foundation

struct GuestPeerRecord: Equatable, Sendable {
  let peer: DeviceIdentity
  let localFingerprint: String
  let ttlMinutes: UInt16
  let committedAtMillis: Int64
  let expiresAtMillis: Int64?
  let sessionPort: UInt16
  let ipv4Hints: [String]
  var draining: Bool = false
  var drainDeadlineMillis: Int64?
  var lastTransferProgressMillis: Int64?
}

enum GuestExpiryState: Equatable, Sendable {
  case none
  case active
  case enterDrain
  case draining
  case expired
}

final class EphemeralPeerStore: @unchecked Sendable {
  static let maxDrainGraceMillis: Int64 = 300_000
  static let stallTimeoutMillis: Int64 = 15_000

  private let lock = NSRecursiveLock()
  private var record: GuestPeerRecord?
  private var generation: UInt64 = 0

  var wipeGeneration: UInt64 {
    lock.lock()
    defer { lock.unlock() }
    return generation
  }

  var current: GuestPeerRecord? {
    lock.lock()
    defer { lock.unlock() }
    return record
  }

  /// Commits a guest credential only if the store is empty and no wipe/expiry raced this handshake.
  @discardableResult
  func commit(expectedGeneration: UInt64, record candidate: GuestPeerRecord) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard generation == expectedGeneration, self.record == nil else { return false }
    self.record = candidate
    return true
  }

  /// Supplies live trust for SessionHandshakeEngine and per-record SecureSession validation.
  func activePeers(localFingerprint: String, nowMillis: Int64) -> [DeviceIdentity] {
    lock.lock()
    defer { lock.unlock() }
    guard let record, record.localFingerprint == localFingerprint else { return [] }
    if let expires = record.expiresAtMillis, nowMillis >= expires {
      guard record.draining,
        let drainDeadline = record.drainDeadlineMillis,
        let lastProgress = record.lastTransferProgressMillis,
        nowMillis < min(drainDeadline, lastProgress + Self.stallTimeoutMillis)
      else { return [] }
    }
    return [record.peer]
  }

  func noteTransferProgress(nowMillis: Int64) {
    lock.lock()
    defer { lock.unlock() }
    guard var current = record else { return }
    current.lastTransferProgressMillis = nowMillis
    record = current
  }

  func evaluateExpiry(nowMillis: Int64, transferBusy: Bool) -> GuestExpiryState {
    lock.lock()
    defer { lock.unlock() }
    guard var current = record else { return .none }
    guard let expires = current.expiresAtMillis else { return .active }
    if nowMillis < expires { return .active }
    if !transferBusy { return .expired }
    if !current.draining {
      current.draining = true
      current.drainDeadlineMillis = expires + Self.maxDrainGraceMillis
      if current.lastTransferProgressMillis == nil || current.lastTransferProgressMillis! < expires {
        current.lastTransferProgressMillis = expires
      }
      record = current
      return .enterDrain
    }
    let cap = min(
      current.drainDeadlineMillis ?? expires,
      (current.lastTransferProgressMillis ?? expires) + Self.stallTimeoutMillis
    )
    return nowMillis >= cap ? .expired : .draining
  }

  func wipe() {
    lock.lock()
    defer { lock.unlock() }
    generation &+= 1
    record = nil
  }

  static func isConflictingPeer(
    _ candidate: DeviceIdentity,
    trustedPeers: [DeviceIdentity],
    primaryPeer: DeviceIdentity?
  ) -> Bool {
    if let primaryPeer, matchesIdentity(candidate, primaryPeer) { return true }
    return trustedPeers.contains { matchesIdentity(candidate, $0) }
  }

  static func isConflictingFingerprint(
    _ macFingerprintHex: String,
    trustedPeers: [DeviceIdentity],
    primaryPeer: DeviceIdentity?
  ) -> Bool {
    let lower = macFingerprintHex.lowercased()
    if let primaryPeer, primaryPeer.fingerprint.lowercased() == lower { return true }
    return trustedPeers.contains { $0.fingerprint.lowercased() == lower }
  }

  private static func matchesIdentity(_ a: DeviceIdentity, _ b: DeviceIdentity) -> Bool {
    a.deviceId == b.deviceId || a.fingerprint == b.fingerprint || a.publicKey == b.publicKey
  }
}
