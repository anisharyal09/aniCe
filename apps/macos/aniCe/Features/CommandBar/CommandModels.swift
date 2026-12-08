// SPDX-License-Identifier: GPL-3.0-or-later
// Defines declarative command specifications, inline confirmations, and structured outputs.
import Foundation

/// Controls whether the Command Bar closes immediately (navigation/toggles) or stays open to display output.
enum CommandDisposition: Equatable, Sendable {
  case dismiss
  case showResult
}

enum CommandResultTone: Equatable, Sendable {
  case neutral
  case success
  case warning
  case error
}

struct CommandResultRow: Identifiable, Equatable, Sendable {
  let id: String
  let label: String
  let value: String
  let symbol: String?

  init(id: String? = nil, label: String, value: String, symbol: String? = nil) {
    self.id = id ?? label
    self.label = label
    self.value = value
    self.symbol = symbol
  }
}

struct CommandResult: Equatable, Sendable {
  let title: String
  let detail: String?
  let rows: [CommandResultRow]
  let tone: CommandResultTone
  let disposition: CommandDisposition
  let sourceID: String?

  init(
    title: String,
    detail: String? = nil,
    rows: [CommandResultRow] = [],
    tone: CommandResultTone = .neutral,
    disposition: CommandDisposition = .showResult,
    sourceID: String? = nil
  ) {
    self.title = title
    self.detail = detail
    self.rows = rows
    self.tone = tone
    self.disposition = disposition
    self.sourceID = sourceID
  }

  var plainText: String {
    var lines = [title]
    if let detail, !detail.isEmpty { lines.append(detail) }
    for row in rows {
      lines.append("\(row.label): \(row.value)")
    }
    return lines.joined(separator: "\n")
  }
}

/// Inline confirmation rendered inside the non-activating panel so modal alerts never steal host-app focus.
struct CommandConfirmation {
  let prompt: String
  let detail: String?
  let confirmLabel: String
  let isDestructive: Bool
  let execute: @MainActor () async -> CommandResult
}

enum CommandExecutionOutcome {
  case completed(CommandResult)
  case needsConfirmation(CommandConfirmation)
}

enum CommandAvailability: Equatable, Sendable {
  case available
  case unavailable(String)

  var isAvailable: Bool {
    if case .available = self { return true }
    return false
  }

  var reason: String? {
    if case .unavailable(let reason) = self { return reason }
    return nil
  }
}

struct CommandSpec: Identifiable, Equatable {
  let id: String
  let verb: String
  let aliases: [String]
  let title: String
  let subtitle: String
  let symbol: String
  /// Gates bare-Return execution on fuzzy matches so remote/mutating actions require explicit selection or exact verb.
  let isMutatingOrRemote: Bool
  let availability: CommandAvailability
  let disposition: CommandDisposition
  let usage: String?
  let priority: Int

  init(
    id: String,
    verb: String,
    aliases: [String] = [],
    title: String,
    subtitle: String,
    symbol: String,
    isMutatingOrRemote: Bool = false,
    availability: CommandAvailability = .available,
    disposition: CommandDisposition = .showResult,
    usage: String? = nil,
    priority: Int = 0
  ) {
    self.id = id
    self.verb = verb
    self.aliases = aliases
    self.title = title
    self.subtitle = subtitle
    self.symbol = symbol
    self.isMutatingOrRemote = isMutatingOrRemote
    self.availability = availability
    self.disposition = disposition
    self.usage = usage
    self.priority = priority
  }
}
