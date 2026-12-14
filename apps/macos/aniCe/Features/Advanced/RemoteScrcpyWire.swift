// SPDX-License-Identifier: GPL-3.0-or-later
// Defines bounded remote scrcpy control envelopes within authenticated application DATA.
import Foundation

enum RemoteScrcpyState: Int64, Sendable, Equatable {
  case disabled = 0
  case unavailable = 1
  case ready = 2
  case running = 3
  case error = 4
}

enum RemoteScrcpyTransport: Int64, Sendable, Equatable {
  case none = 0
  case usb = 1
  case wireless = 2

  init(_ kind: AdbTransportKind) {
    switch kind {
    case .usb: self = .usb
    case .wireless: self = .wireless
    }
  }
}

enum RemoteScrcpyAction: Int64, Sendable, Equatable {
  case stop = 0
  case start = 1
}

enum RemoteScrcpyWireError: Error {
  case malformed
}

enum RemoteScrcpyMessage: Equatable, Sendable {
  case capability(enabled: Bool)
  case query(deviceModel: String)
  case status(state: RemoteScrcpyState, transport: RemoteScrcpyTransport, detail: String)
  case command(action: RemoteScrcpyAction, deviceModel: String)

  static let tag = "aniCe remote scrcpy"
  static let maxBytes = 1024

  func encode() throws -> Data {
    let kind: Int64
    let fields: [SessionCBOR]
    switch self {
    case .capability(let enabled):
      kind = 0
      fields = [.bool(enabled)]
    case .query(let deviceModel):
      kind = 1
      fields = [.text(Self.truncate(deviceModel, limit: 128))]
    case .status(let state, let transport, let detail):
      kind = 2
      fields = [.integer(state.rawValue), .integer(transport.rawValue), .text(Self.truncate(detail, limit: 256))]
    case .command(let action, let deviceModel):
      kind = 3
      fields = [.integer(action.rawValue), .text(Self.truncate(deviceModel, limit: 128))]
    }
    let bytes = try SessionCbor.encode(
      .array([.text(Self.tag), .integer(1), .integer(kind), .array(fields)]),
      maximumBytes: Self.maxBytes
    )
    guard try Self.decode(bytes) == self else { throw RemoteScrcpyWireError.malformed }
    return bytes
  }

  static func decode(_ bytes: Data) throws -> Self? {
    guard bytes.count <= 4000 else { return nil }
    guard case .array(let row) = try SessionCbor.decode(bytes), row.first == .text(Self.tag) else {
      return nil
    }
    guard bytes.count <= Self.maxBytes,
          row.count == 4,
          row[1] == .integer(1),
          case .integer(let kind) = row[2],
          case .array(let fields) = row[3] else {
      throw RemoteScrcpyWireError.malformed
    }
    switch kind {
    case 0:
      guard fields.count == 1, case .bool(let enabled) = fields[0] else {
        throw RemoteScrcpyWireError.malformed
      }
      return .capability(enabled: enabled)
    case 1:
      guard fields.count == 1, case .text(let model) = fields[0], model.utf8.count <= 128 else {
        throw RemoteScrcpyWireError.malformed
      }
      return .query(deviceModel: model)
    case 2:
      guard fields.count == 3,
            case .integer(let rawState) = fields[0], let state = RemoteScrcpyState(rawValue: rawState),
            case .integer(let rawTransport) = fields[1], let transport = RemoteScrcpyTransport(rawValue: rawTransport),
            case .text(let detail) = fields[2], detail.utf8.count <= 256 else {
        throw RemoteScrcpyWireError.malformed
      }
      return .status(state: state, transport: transport, detail: detail)
    case 3:
      guard fields.count == 2,
            case .integer(let rawAction) = fields[0], let action = RemoteScrcpyAction(rawValue: rawAction),
            case .text(let model) = fields[1], model.utf8.count <= 128 else {
        throw RemoteScrcpyWireError.malformed
      }
      return .command(action: action, deviceModel: model)
    default:
      throw RemoteScrcpyWireError.malformed
    }
  }

  private static func truncate(_ value: String, limit: Int) -> String {
    guard value.utf8.count > limit else { return value }
    var out = ""
    for ch in value {
      let next = out + String(ch)
      if next.utf8.count > limit { break }
      out = next
    }
    return out
  }
}
