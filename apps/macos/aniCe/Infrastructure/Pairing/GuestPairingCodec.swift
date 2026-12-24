// SPDX-License-Identifier: GPL-3.0-or-later
// Encodes Guest LAN QR invitations and frames bounded 0x10 pre-EDHOC bootstrap messages.
import Foundation

struct GuestQR: Equatable, Sendable {
  static let prefix = "anice:guest:1:"
  static let maxTTLMinutes: UInt16 = 1440
  static let maxIPv4Count = 3

  let ttlMinutes: UInt16
  let bootstrapPort: UInt16
  let sessionPort: UInt16
  let rendezvous: Data
  var secret: Data
  let macFingerprint: Data
  let ipv4s: [Data]

  init(
    ttlMinutes: UInt16,
    bootstrapPort: UInt16,
    sessionPort: UInt16,
    rendezvous: Data,
    secret: Data,
    macFingerprint: Data,
    ipv4s: [Data]
  ) throws {
    guard ttlMinutes <= Self.maxTTLMinutes,
      bootstrapPort != 0,
      sessionPort != 0,
      bootstrapPort != sessionPort,
      rendezvous.count == 16,
      secret.count == 32,
      macFingerprint.count == 32,
      ipv4s.count <= Self.maxIPv4Count
    else { throw PairingFailure.malformed }
    var seen = Set<Data>()
    for ip in ipv4s {
      guard Self.isValidUnicastIPv4(ip), seen.insert(ip).inserted else {
        throw PairingFailure.malformed
      }
    }
    self.ttlMinutes = ttlMinutes
    self.bootstrapPort = bootstrapPort
    self.sessionPort = sessionPort
    self.rendezvous = rendezvous
    self.secret = secret
    self.macFingerprint = macFingerprint
    self.ipv4s = ipv4s
  }

  static func isValidUnicastIPv4(_ ip: Data) -> Bool {
    guard ip.count == 4 else { return false }
    let first = ip[ip.startIndex]
    return first != 0 && first != 127 && first < 224
  }

  static func ipv4String(_ ip: Data) -> String? {
    guard isValidUnicastIPv4(ip) else { return nil }
    return ip.map(String.init).joined(separator: ".")
  }

  static func ipv4Bytes(_ text: String) -> Data? {
    let parts = text.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 4 else { return nil }
    var bytes = Data(capacity: 4)
    for part in parts {
      guard let value = UInt8(part), String(value) == part else { return nil }
      bytes.append(value)
    }
    return isValidUnicastIPv4(bytes) ? bytes : nil
  }

  var text: String {
    var payload = Data(capacity: 88 + 4 * ipv4s.count)
    payload.append(1)
    payload.append(PairingCodec.number(UInt64(ttlMinutes), bytes: 2))
    payload.append(PairingCodec.number(UInt64(bootstrapPort), bytes: 2))
    payload.append(PairingCodec.number(UInt64(sessionPort), bytes: 2))
    payload.append(rendezvous)
    payload.append(secret)
    payload.append(macFingerprint)
    payload.append(UInt8(ipv4s.count))
    for ip in ipv4s { payload.append(ip) }
    return Self.prefix
      + payload.base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
  }

  static func decode(_ text: String) throws -> GuestQR {
    guard text.hasPrefix(Self.prefix) else { throw PairingFailure.malformed }
    let body = String(text.dropFirst(Self.prefix.count))
    guard !body.contains("="), body.count >= 118 else { throw PairingFailure.malformed }
    let rem = body.count % 4
    let padded = rem == 0 ? body : body + String(repeating: "=", count: 4 - rem)
    let standard = padded.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    guard let raw = Data(base64Encoded: standard), raw.count >= 88, raw[0] == 1 else {
      throw PairingFailure.malformed
    }
    let ttl = UInt16(PairingCodec.integer(raw.subdata(in: 1..<3)))
    let bPort = UInt16(PairingCodec.integer(raw.subdata(in: 3..<5)))
    let sPort = UInt16(PairingCodec.integer(raw.subdata(in: 5..<7)))
    let rendezvous = raw.subdata(in: 7..<23)
    let secret = raw.subdata(in: 23..<55)
    let fp = raw.subdata(in: 55..<87)
    let count = Int(raw[87])
    guard count <= Self.maxIPv4Count, raw.count == 88 + 4 * count else {
      throw PairingFailure.malformed
    }
    var ips = [Data]()
    ips.reserveCapacity(count)
    for i in 0..<count {
      let start = 88 + 4 * i
      ips.append(raw.subdata(in: start..<(start + 4)))
    }
    let qr = try GuestQR(
      ttlMinutes: ttl,
      bootstrapPort: bPort,
      sessionPort: sPort,
      rendezvous: rendezvous,
      secret: secret,
      macFingerprint: fp,
      ipv4s: ips
    )
    guard qr.text == text else { throw PairingFailure.malformed }
    return qr
  }
}

struct GuestBootstrapFramer {
  static let version: UInt8 = 0x10
  static let minPayloadBytes = 2
  static let maxPayloadBytes = 4096
  static let maxCumulativeBytes = 32768
  static let assemblyTimeoutSeconds: TimeInterval = 10

  private let now: () -> TimeInterval
  private var header = [UInt8]()
  private var body = Data()
  private var expectedLength = 0
  private var cumulativeBytes = 0
  private var started: TimeInterval = 0
  private var failed = false

  init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
    self.now = now
  }

  var nextDeadline: TimeInterval? {
    guard !failed, !header.isEmpty else { return nil }
    return started + Self.assemblyTimeoutSeconds
  }

  var readLimit: Int {
    header.count < 5 ? 5 - header.count : expectedLength - body.count
  }

  mutating func tick() throws {
    guard !failed else { throw SessionFailure.cancelled }
    if let deadline = nextDeadline, now() >= deadline {
      failed = true
      body = Data()
      throw SessionFailure.expired
    }
  }

  mutating func feed(_ bytes: Data, offset: inout Int) throws -> Data? {
    guard !failed else { throw SessionFailure.cancelled }
    precondition((0...bytes.count).contains(offset))
    try tick()
    while offset < bytes.count {
      if header.isEmpty { started = now() }
      if header.count < 5 {
        let count = min(5 - header.count, bytes.count - offset)
        let start = bytes.index(bytes.startIndex, offsetBy: offset)
        header.append(contentsOf: bytes[start..<bytes.index(start, offsetBy: count)])
        offset += count
        guard header[0] == Self.version else {
          failed = true
          throw SessionFailure.unsupportedProfile
        }
        if header.count < 5 { return nil }
        let size = header.dropFirst().reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard (UInt32(Self.minPayloadBytes)...UInt32(Self.maxPayloadBytes)).contains(size) else {
          failed = true
          throw SessionFailure.malformed
        }
        let nextTotal = cumulativeBytes + Int(size)
        guard nextTotal <= Self.maxCumulativeBytes else {
          failed = true
          throw SessionFailure.malformed
        }
        expectedLength = Int(size)
        body.reserveCapacity(expectedLength)
      }
      let count = min(expectedLength - body.count, bytes.count - offset)
      let start = bytes.index(bytes.startIndex, offsetBy: offset)
      body.append(bytes[start..<bytes.index(start, offsetBy: count)])
      offset += count
      if body.count == expectedLength {
        cumulativeBytes += expectedLength
        let result = body
        header.removeAll(keepingCapacity: true)
        body = Data()
        expectedLength = 0
        return result
      }
    }
    return nil
  }

  mutating func end() throws {
    try tick()
    guard header.isEmpty else {
      failed = true
      throw SessionFailure.malformed
    }
  }

  static func encode(_ payload: Data) throws -> Data {
    guard (minPayloadBytes...maxPayloadBytes).contains(payload.count) else {
      throw SessionFailure.malformed
    }
    var frame = Data(capacity: payload.count + 5)
    frame.append(version)
    frame.append(PairingCodec.number(UInt64(payload.count), bytes: 4))
    frame.append(payload)
    return frame
  }
}
