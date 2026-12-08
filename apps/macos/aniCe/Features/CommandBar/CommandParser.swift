// SPDX-License-Identifier: GPL-3.0-or-later
// Tokenizes Command Bar input lines and validates bounded duration arguments.
import Foundation

enum ParsedDuration: Equatable, Sendable {
  case timed(TimeInterval)
  case indefinite
  case invalid
}

struct ParsedCommand: Equatable, Sendable {
  let raw: String
  let verb: String
  let args: [String]
  let rawArgs: String
}

enum CommandParser {
  /// Splits raw input into a lowercased verb and arguments while preserving quoted phrases and escaped spaces.
  static func parse(_ input: String) -> ParsedCommand? {
    let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }

    var tokens: [String] = []
    var current = ""
    var inQuotes: Character?
    var escaping = false
    var firstTokenEndIndex: String.Index?

    var index = trimmed.startIndex
    while index < trimmed.endIndex {
      let ch = trimmed[index]
      if escaping {
        current.append(ch)
        escaping = false
      } else if ch == "\\" {
        escaping = true
      } else if let quote = inQuotes {
        if ch == quote {
          inQuotes = nil
        } else {
          current.append(ch)
        }
      } else if ch == "\"" || ch == "'" {
        inQuotes = ch
      } else if ch.isWhitespace {
        if !current.isEmpty {
          tokens.append(current)
          if tokens.count == 1 && firstTokenEndIndex == nil {
            firstTokenEndIndex = index
          }
          current = ""
        }
      } else {
        current.append(ch)
      }
      index = trimmed.index(after: index)
    }

    if escaping {
      current.append("\\")
    }
    if !current.isEmpty {
      tokens.append(current)
    }

    guard let first = tokens.first else { return nil }
    let rawArgs: String
    if let split = firstTokenEndIndex {
      rawArgs = String(trimmed[split...]).trimmingCharacters(in: .whitespacesAndNewlines)
    } else {
      rawArgs = ""
    }
    return ParsedCommand(
      raw: trimmed,
      verb: first.lowercased(),
      args: Array(tokens.dropFirst()),
      rawArgs: rawArgs
    )
  }

  /// Parses connection pause intervals (`1m`–`1440m`, `1h`–`24h`, or `until`/`indefinite`).
  static func parseDuration(_ token: String?) -> ParsedDuration {
    guard let raw = token?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else {
      return .indefinite
    }
    if ["indefinite", "until", "forever", "off"].contains(raw) {
      return .indefinite
    }
    if raw.hasSuffix("m"), let minutes = Int(raw.dropLast()), (1...1440).contains(minutes) {
      return .timed(TimeInterval(minutes * 60))
    }
    if raw.hasSuffix("h"), let hours = Int(raw.dropLast()), (1...24).contains(hours) {
      return .timed(TimeInterval(hours * 3600))
    }
    return .invalid
  }

  /// Maps user input strictly to supported `ClipboardPauseDuration` presets without inventing custom timers.
  static func parseClipboardPauseDuration(_ token: String?) -> ClipboardPauseDuration? {
    guard let raw = token?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else {
      return .untilTurnedOn
    }
    switch raw {
    case "until", "indefinite", "on": return .untilTurnedOn
    case "11m": return .minutes11
    case "21m": return .minutes21
    case "45m": return .minutes45
    case "3h": return .hours3
    case "9h": return .hours9
    default: return nil
    }
  }
}
