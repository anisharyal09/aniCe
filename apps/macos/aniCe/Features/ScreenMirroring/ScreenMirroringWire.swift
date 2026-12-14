// SPDX-License-Identifier: GPL-3.0-or-later
// Validates bounded screen-mirroring envelopes and H.264 access-unit payloads inside authenticated LAN DATA.
import Foundation

enum ScreenMirroringWireError: Error { case malformed }

struct ScreenMirroringMessage: Equatable, Sendable {
  let kind: Int64
  let fields: [SessionCBOR]

  static let tag = "aniCe screen mirroring"
  static let audioTag = "aniCe screen mirroring audio"
  static let version: Int64 = 1

  static let kindCapability: Int64 = 0
  static let kindInvite: Int64 = 1
  static let kindStart: Int64 = 2
  static let kindStartResult: Int64 = 3
  static let kindCodecConfig: Int64 = 4
  static let kindFrame: Int64 = 5
  static let kindFeedback: Int64 = 6
  static let kindStop: Int64 = 7
  static let kindAudioCapability: Int64 = 8
  static let kindAudioState: Int64 = 9
  static let kindAudioPacket: Int64 = 10
  static let audioPCMBytes = 3840

  static let codecH264: Int64 = 1

  static let frameFlagKeyframe: Int64 = 1
  static let frameFlagDiscontinuity: Int64 = 2
  static let maxFrameFlags: Int64 = 3

  static let feedbackFlagRequestIDR: Int64 = 1
  static let feedbackFlagCongested: Int64 = 2
  static let maxFeedbackFlags: Int64 = 3

  static let maximumControlBytes = 4000
  static let maximumFrameRecordBytes = 262144
  static let maximumPayloadBytes = 261888
  static let maximumParameterSetBytes = 1024
  static let minimumMaxFrameBytes: Int64 = 16384
  static let minimumLongEdge: Int64 = 320
  static let minimumDimension: Int64 = 160
  static let maximumDimension: Int64 = 3840
  static let minimumFPS: Int64 = 15
  static let maximumFPS: Int64 = 60
  static let maximumGeneration = Int64(Int32.max)
  static let maximumResultCode: Int64 = 9
  static let maximumStopReason: Int64 = 8

  private static let validRotations: Set<Int64> = [0, 90, 180, 270]
  private static let videoPrefix = envelopePrefix(for: tag)
  private static let audioPrefix = envelopePrefix(for: audioTag)

  private static func envelopePrefix(for tag: String) -> Data {
    // Both tags fit a one-byte CBOR text length following the four-element array header.
    if tag.utf8.count < 24 { return Data([0x84, 0x60 + UInt8(tag.utf8.count)]) + Data(tag.utf8) }
    return Data([0x84, 0x78, UInt8(tag.utf8.count)]) + Data(tag.utf8)
  }

  private static func tag(for kind: Int64) -> String {
    (kindAudioCapability...kindAudioPacket).contains(kind) ? audioTag : tag
  }

  private static func isLowercaseUUIDv4(_ value: String) -> Bool {
    let utf8 = value.utf8
    guard utf8.count == 36 else { return false }
    var index = 0
    for byte in utf8 {
      switch index {
      case 8, 13, 18, 23:
        guard byte == 0x2D else { return false } // '-'
      case 14:
        guard byte == 0x34 else { return false } // '4'
      case 19:
        guard byte == 0x38 || byte == 0x39 || byte == 0x61 || byte == 0x62 else { return false } // 8,9,a,b
      default:
        let isDigit = byte >= 0x30 && byte <= 0x39
        let isLowerHex = byte >= 0x61 && byte <= 0x66
        guard isDigit || isLowerHex else { return false }
      }
      index += 1
    }
    return true
  }

  func text(_ index: Int) -> String {
    guard case .text(let value) = fields[index] else { preconditionFailure() }
    return value
  }

  func number(_ index: Int) -> Int64 {
    guard case .integer(let value) = fields[index] else { preconditionFailure() }
    return value
  }

  func flag(_ index: Int) -> Bool {
    guard case .bool(let value) = fields[index] else { preconditionFailure() }
    return value
  }

  func bytes(_ index: Int) -> Data {
    guard case .bytes(let value) = fields[index] else { preconditionFailure() }
    return value
  }

  func encode() throws -> Data {
    try validate()
    let limit = kind == Self.kindFrame ? Self.maximumFrameRecordBytes : Self.maximumControlBytes
    return try SessionCbor.encode(.array([
      .text(Self.tag(for: kind)), .integer(Self.version), .integer(kind), .array(fields),
    ]), maximumBytes: limit)
  }

  func validate() throws {
    func require(_ valid: Bool) throws {
      guard valid else { throw ScreenMirroringWireError.malformed }
    }
    func integer(_ index: Int, _ range: ClosedRange<Int64>) -> Bool {
      guard fields.indices.contains(index), case .integer(let value) = fields[index] else { return false }
      return range.contains(value)
    }
    func evenInteger(_ index: Int, _ range: ClosedRange<Int64>) -> Bool {
      guard fields.indices.contains(index), case .integer(let value) = fields[index] else { return false }
      return range.contains(value) && value % 2 == 0
    }
    func uuid(_ index: Int) -> Bool {
      guard fields.indices.contains(index), case .text(let value) = fields[index] else { return false }
      return Self.isLowercaseUUIDv4(value)
    }
    func rotation(_ index: Int) -> Bool {
      guard fields.indices.contains(index), case .integer(let value) = fields[index] else { return false }
      return Self.validRotations.contains(value)
    }
    func blob(_ index: Int, _ range: ClosedRange<Int>) -> Bool {
      guard fields.indices.contains(index), case .bytes(let data) = fields[index] else { return false }
      return range.contains(data.count)
    }

    switch kind {
    case Self.kindCapability:
      try require(
        fields.count == 4 &&
          evenInteger(0, Self.minimumLongEdge...Self.maximumDimension) &&
          integer(1, Self.minimumFPS...Self.maximumFPS) &&
          integer(2, Self.minimumMaxFrameBytes...Int64(Self.maximumFrameRecordBytes)))
      guard case .bool = fields[3] else { throw ScreenMirroringWireError.malformed }
    case Self.kindInvite:
      try require(
        fields.count == 3 &&
          uuid(0) &&
          evenInteger(1, Self.minimumLongEdge...Self.maximumDimension) &&
          integer(2, Self.minimumFPS...Self.maximumFPS))
    case Self.kindStart:
      try require(
        fields.count == 6 &&
          uuid(0) &&
          integer(1, Self.codecH264...Self.codecH264) &&
          evenInteger(2, Self.minimumDimension...Self.maximumDimension) &&
          evenInteger(3, Self.minimumDimension...Self.maximumDimension) &&
          rotation(4) &&
          integer(5, Self.minimumFPS...Self.maximumFPS))
    case Self.kindStartResult:
      try require(fields.count == 2 && uuid(0) && integer(1, 0...Self.maximumResultCode))
    case Self.kindCodecConfig:
      try require(
        fields.count == 7 &&
          uuid(0) &&
          integer(1, 1...Self.maximumGeneration) &&
          evenInteger(2, Self.minimumDimension...Self.maximumDimension) &&
          evenInteger(3, Self.minimumDimension...Self.maximumDimension) &&
          rotation(4) &&
          blob(5, 1...Self.maximumParameterSetBytes) &&
          blob(6, 1...Self.maximumParameterSetBytes))
    case Self.kindFrame:
      try require(
        fields.count == 6 &&
          uuid(0) &&
          integer(1, 1...Self.maximumGeneration) &&
          integer(2, 1...Int64.max) &&
          integer(3, 0...Int64.max) &&
          integer(4, 0...Self.maxFrameFlags) &&
          blob(5, 1...Self.maximumPayloadBytes))
    case Self.kindFeedback:
      try require(
        fields.count == 4 &&
          uuid(0) &&
          integer(1, 1...Self.maximumGeneration) &&
          integer(2, 0...Int64.max) &&
          integer(3, 0...Self.maxFeedbackFlags))
    case Self.kindStop:
      try require(fields.count == 2 && uuid(0) && integer(1, 0...Self.maximumStopReason))
    case Self.kindAudioCapability:
      try require(fields.count == 1)
      guard case .bool = fields[0] else { throw ScreenMirroringWireError.malformed }
    case Self.kindAudioState:
      try require(fields.count == 2 && uuid(0))
      guard case .bool = fields[1] else { throw ScreenMirroringWireError.malformed }
    case Self.kindAudioPacket:
      try require(fields.count == 4 && uuid(0) && integer(1, 1...Self.maximumGeneration) &&
        integer(2, 0...Int64.max) && blob(3, Self.audioPCMBytes...Self.audioPCMBytes))
    default:
      throw ScreenMirroringWireError.malformed
    }
  }

  static func hasEnvelopePrefix(_ bytes: Data) -> Bool {
    bytes.starts(with: videoPrefix) || bytes.starts(with: audioPrefix)
  }

  static func decode(_ bytes: Data) throws -> Self? {
    // Avoid materializing large unrelated LAN DATA payloads (e.g., 512 KiB file transfer chunks).
    let maximum = bytes.starts(with: audioPrefix) ? maximumControlBytes
      : bytes.starts(with: videoPrefix) ? maximumFrameRecordBytes : 0
    let fitsMirroring = maximum != 0 && bytes.count <= maximum
    guard case .array(let row) = try SessionCbor.decode(
      bytes,
      maximumBytes: fitsMirroring ? maximum : 524416,
      materializeBytes: fitsMirroring),
      case .text(let receivedTag) = row.first, receivedTag == tag || receivedTag == audioTag else { return nil }
    guard fitsMirroring, row.count == 4, row[1] == .integer(version),
      case .integer(let kind) = row[2], case .array(let fields) = row[3] else {
      throw ScreenMirroringWireError.malformed
    }
    if receivedTag != tag(for: kind) || (kind != kindFrame && bytes.count > maximumControlBytes) {
      throw ScreenMirroringWireError.malformed
    }
    let message = Self(kind: kind, fields: fields)
    try message.validate()
    return message
  }

  static func capability(
    maxLongEdge: Int64,
    maxFPS: Int64,
    maxFrameBytes: Int64,
    enabled: Bool
  ) throws -> Self {
    let message = Self(kind: kindCapability, fields: [
      .integer(maxLongEdge), .integer(maxFPS), .integer(maxFrameBytes), .bool(enabled),
    ])
    try message.validate()
    return message
  }

  static func invite(streamID: String, maxLongEdge: Int64, maxFPS: Int64) throws -> Self {
    let message = Self(kind: kindInvite, fields: [
      .text(streamID), .integer(maxLongEdge), .integer(maxFPS),
    ])
    try message.validate()
    return message
  }

  static func start(
    streamID: String,
    width: Int64,
    height: Int64,
    rotation: Int64,
    maxFPS: Int64
  ) throws -> Self {
    let message = Self(kind: kindStart, fields: [
      .text(streamID), .integer(codecH264), .integer(width), .integer(height),
      .integer(rotation), .integer(maxFPS),
    ])
    try message.validate()
    return message
  }

  static func startResult(streamID: String, result: Int64) throws -> Self {
    let message = Self(kind: kindStartResult, fields: [.text(streamID), .integer(result)])
    try message.validate()
    return message
  }

  static func codecConfig(
    streamID: String,
    generation: Int64,
    width: Int64,
    height: Int64,
    rotation: Int64,
    sps: Data,
    pps: Data
  ) throws -> Self {
    let message = Self(kind: kindCodecConfig, fields: [
      .text(streamID), .integer(generation), .integer(width), .integer(height),
      .integer(rotation), .bytes(sps), .bytes(pps),
    ])
    try message.validate()
    return message
  }

  static func frame(
    streamID: String,
    generation: Int64,
    sequence: Int64,
    ptsUs: Int64,
    flags: Int64,
    payload: Data
  ) throws -> Self {
    let message = Self(kind: kindFrame, fields: [
      .text(streamID), .integer(generation), .integer(sequence),
      .integer(ptsUs), .integer(flags), .bytes(payload),
    ])
    try message.validate()
    return message
  }

  static func feedback(
    streamID: String,
    generation: Int64,
    ackSequence: Int64,
    flags: Int64
  ) throws -> Self {
    let message = Self(kind: kindFeedback, fields: [
      .text(streamID), .integer(generation), .integer(ackSequence), .integer(flags),
    ])
    try message.validate()
    return message
  }

  static func stop(streamID: String, reason: Int64) throws -> Self {
    let message = Self(kind: kindStop, fields: [.text(streamID), .integer(reason)])
    try message.validate()
    return message
  }

  static func audioCapability(enabled: Bool) -> Self {
    Self(kind: kindAudioCapability, fields: [.bool(enabled)])
  }

  static func audioState(streamID: String, available: Bool) throws -> Self {
    let message = Self(kind: kindAudioState, fields: [.text(streamID), .bool(available)])
    try message.validate()
    return message
  }

  static func audioPacket(streamID: String, generation: Int64, ptsUs: Int64, pcm: Data) throws -> Self {
    let message = Self(kind: kindAudioPacket, fields: [.text(streamID), .integer(generation), .integer(ptsUs), .bytes(pcm)])
    try message.validate()
    return message
  }
}
