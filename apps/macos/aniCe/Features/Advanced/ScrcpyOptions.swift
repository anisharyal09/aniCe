// SPDX-License-Identifier: GPL-3.0-or-later
// Stores graphical scrcpy preferences and builds validated command arguments without CLI strings.
import Foundation

enum ScrcpyResolutionPreset: String, CaseIterable, Codable, Sendable, Identifiable {
  case auto = "auto"
  case p1080 = "1080"
  case native = "native"

  var id: Self { self }
  var title: String {
    switch self {
    case .auto: "Auto (1600p)"
    case .p1080: "1080p"
    case .native: "Native"
    }
  }
  var maxSizePixels: Int? {
    switch self {
    case .auto: 1600
    case .p1080: 1080
    case .native: nil
    }
  }

  init(from decoder: Decoder) throws {
    let raw = try decoder.singleValueContainer().decode(String.self)
    self = raw == "1600" ? .auto : (Self(rawValue: raw) ?? .auto)
  }
}

enum ScrcpyFrameRatePreset: Int, CaseIterable, Codable, Sendable, Identifiable {
  case fps60 = 60, fps90 = 90, fps120 = 120, unlimited = 0

  var id: Self { self }
  var title: String { self == .unlimited ? "Unlimited" : "\(rawValue) fps" }
}

enum ScrcpyBitratePreset: Int, CaseIterable, Codable, Sendable, Identifiable {
  case mbps8 = 8, mbps12 = 12, mbps16 = 16, mbps24 = 24

  var id: Self { self }
  var title: String { "\(rawValue) Mb/s" }
  var scrcpyFlagValue: String { "\(rawValue)M" }
}

enum ScrcpyVideoCodec: String, CaseIterable, Codable, Sendable, Identifiable {
  case h264 = "h264", h265 = "h265"

  var id: Self { self }
  var title: String { self == .h264 ? "H.264" : "H.265 (HEVC)" }
}

struct ScrcpyOptions: Codable, Sendable, Equatable {
  static let storageKey = "advanced.scrcpy.options.v1"

  var resolution: ScrcpyResolutionPreset = .auto
  var maxFps: ScrcpyFrameRatePreset = .fps60
  var bitrate: ScrcpyBitratePreset = .mbps12
  var videoCodec: ScrcpyVideoCodec = .h264
  var forwardAudio = true
  var turnScreenOff = false
  var stayAwake = true
  var alwaysOnTop = false
  var borderless = false
  var showTouches = false
  var useUhidKeyboard = false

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
    var args = ["-s", device.serial, "--window-title", "\(device.displayName) — scrcpy"]
    if let maxSize = resolution.maxSizePixels { args += ["-m", String(maxSize)] }
    if maxFps != .unlimited { args += ["--max-fps", String(maxFps.rawValue)] }
    args += ["-b", bitrate.scrcpyFlagValue, "--video-codec", videoCodec.rawValue]
    if !forwardAudio { args.append("--no-audio") }
    if turnScreenOff { args.append("--turn-screen-off") }
    if stayAwake && device.transport == .usb { args.append("--stay-awake") }
    if alwaysOnTop { args.append("--always-on-top") }
    if borderless { args.append("--window-borderless") }
    if showTouches { args.append("--show-touches") }
    if useUhidKeyboard { args.append("--keyboard=uhid") }
    return args
  }
}
