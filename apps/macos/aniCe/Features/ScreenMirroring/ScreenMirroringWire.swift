// SPDX-License-Identifier: GPL-3.0-or-later
// Validates bounded screen-mirroring envelopes and H.264 access-unit payloads inside authenticated LAN DATA.
import Foundation

enum ScreenMirroringWireError: Error { case malformed }

struct ScreenMirroringMessage: Equatable, Sendable {
  let kind: Int64
  let fields: [SessionCBOR]

  static let tag = "aniCe screen mirroring"
  static let version: Int64 = 1

  static let kindCapability: Int64 = 0
  static let kindInvite: Int64 = 1
  static let kindStart: Int64 = 2
  static let kindStartResult: Int64 = 3
  static let kindCodecConfig: Int64 = 4
  static let kindFrame: Int64 = 5
  static let kindFeedback: Int64 = 6
  static let kindStop: Int64 = 7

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
  private static let envelopePrefix = Data([0x84, 0x76]) + Data(tag.utf8)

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
      .text(Self.tag), .integer(Self.version), .integer(kind), .array(fields),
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
      guard fields.indices.contains(index), case .text(let value) = fields[index],
        value.utf8.count == 36, UUID(uuidString: value)?.uuidString.lowercased() == value else { return false }
      return value[value.index(value.startIndex, offsetBy: 14)] == "4" &&
        "89ab".contains(value[value.index(value.startIndex, offsetBy: 19)])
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
    default:
      throw ScreenMirroringWireError.malformed
    }
  }

  static func hasEnvelopePrefix(_ bytes: Data) -> Bool {
    bytes.count >= envelopePrefix.count && bytes.starts(with: envelopePrefix)
  }

  static func decode(_ bytes: Data) throws -> Self? {
    // Avoid materializing large unrelated LAN DATA payloads (e.g., 512 KiB file transfer chunks).
    let ours = hasEnvelopePrefix(bytes)
    let fitsMirroring = bytes.count <= maximumFrameRecordBytes
    guard case .array(let row) = try SessionCbor.decode(
      bytes,
      maximumBytes: (ours && fitsMirroring) ? maximumFrameRecordBytes : 524416,
      materializeBytes: ours && fitsMirroring),
      row.first == .text(tag) else { return nil }
    guard fitsMirroring, row.count == 4, row[1] == .integer(version),
      case .integer(let kind) = row[2], case .array(let fields) = row[3] else {
      throw ScreenMirroringWireError.malformed
    }
    if kind != kindFrame && bytes.count > maximumControlBytes {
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
}
