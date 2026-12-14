// SPDX-License-Identifier: GPL-3.0-or-later
// Stores graphical scrcpy preferences and builds validated command arguments without CLI strings.
import Foundation

enum ScrcpyResolutionPreset: String, CaseIterable, Codable, Sendable, Identifiable {
  case auto = "auto"
  case p1080 = "1080"
  case p1600 = "1600"
  case native = "native"

  var id: Self { self }

  var title: String {
    switch self {
    case .auto: return "Auto (1600p)"
    case .p1080: return "1080p"
    case .p1600: return "1600p"
    case .native: return "Native"
    }
  }

  var maxSizePixels: Int? {
    switch self {
    case .auto, .p1600: return 1600
    case .p1080: return 1080
    case .native: return nil
    }
  }
}

enum ScrcpyFrameRatePreset: Int, CaseIterable, Codable, Sendable, Identifiable {
  case fps60 = 60
  case fps90 = 90
  case fps120 = 120
  case unlimited = 0

  var id: Self { self }

  var title: String {
    switch self {
    case .fps60: return "60 fps"
    case .fps90: return "90 fps"
    case .fps120: return "120 fps"
    case .unlimited: return "Unlimited"
    }
  }
}

enum ScrcpyBitratePreset: Int, CaseIterable, Codable, Sendable, Identifiable {
  case mbps8 = 8
  case mbps12 = 12
  case mbps16 = 16
  case mbps24 = 24

  var id: Self { self }

  var title: String { "\(rawValue) Mb/s" }
  var scrcpyFlagValue: String { "\(rawValue)M" }
}

enum ScrcpyVideoCodec: String, CaseIterable, Codable, Sendable, Identifiable {
  case h264 = "h264"
  case h265 = "h265"

  var id: Self { self }

  var title: String {
    switch self {
    case .h264: return "H.264"
    case .h265: return "H.265 (HEVC)"
    }
  }
}

struct ScrcpyOptions: Codable, Sendable, Equatable {
  static let storageKey = "advanced.scrcpy.options.v1"

  var resolution: ScrcpyResolutionPreset = .auto
  var maxFps: ScrcpyFrameRatePreset = .fps60
  var bitrate: ScrcpyBitratePreset = .mbps12
  var videoCodec: ScrcpyVideoCodec = .h264
  var forwardAudio: Bool = true
  var turnScreenOff: Bool = false
  var stayAwake: Bool = true
  var alwaysOnTop: Bool = false
  var borderless: Bool = false
  var showTouches: Bool = false
  var useUhidKeyboard: Bool = false

  static func load(from storage: UserDefaults = .standard) -> ScrcpyOptions {
    guard let data = storage.data(forKey: storageKey),
          let decoded = try? JSONDecoder().decode(ScrcpyOptions.self, from: data) else {
      return ScrcpyOptions()
    }
    return decoded
  }

  func save(to storage: UserDefaults = .standard) {
    if let data = try? JSONEncoder().encode(self) {
      storage.set(data, forKey: Self.storageKey)
    }
  }

  func buildArguments(for device: AdbDevice) -> [String] {
    var args: [String] = [
      "-s", device.serial,
      "--window-title", "\(device.displayName) — scrcpy"
    ]
    if let maxSize = resolution.maxSizePixels {
      args.append(contentsOf: ["-m", String(maxSize)])
    }
    if maxFps != .unlimited {
      args.append(contentsOf: ["--max-fps", String(maxFps.rawValue)])
    }
    args.append(contentsOf: ["-b", bitrate.scrcpyFlagValue])
    args.append(contentsOf: ["--video-codec", videoCodec.rawValue])
    if !forwardAudio {
      args.append("--no-audio")
    }
    if turnScreenOff {
      args.append("--turn-screen-off")
    }
    // --stay-awake only applies cleanly while plugged in via USB.
    if stayAwake && device.transport == .usb {
      args.append("--stay-awake")
    }
    if alwaysOnTop {
      args.append("--always-on-top")
    }
    if borderless {
      args.append("--window-borderless")
    }
    if showTouches {
      args.append("--show-touches")
    }
    if useUhidKeyboard {
      args.append("--keyboard=uhid")
    }
    return args
  }
}
