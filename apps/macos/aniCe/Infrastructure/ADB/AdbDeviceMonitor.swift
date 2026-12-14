// SPDX-License-Identifier: GPL-3.0-or-later
// Parses ADB device inventory, executes USB/Wireless ADB commands, and discovers Android Wireless Debugging endpoints.
import Foundation
import Network

enum AdbTransportKind: String, Sendable, Equatable {
  case usb
  case wireless

  var label: String {
    switch self {
    case .usb: return "USB"
    case .wireless: return "Wireless"
    }
  }
}

enum AdbDeviceState: Sendable, Equatable {
  case ready
  case unauthorized
  case offline
  case other(String)

  var label: String {
    switch self {
    case .ready: return "Ready"
    case .unauthorized: return "Allow USB debugging on phone"
    case .offline: return "Offline"
    case .other(let raw): return raw.capitalized
    }
  }
}

struct AdbDevice: Identifiable, Sendable, Equatable {
  let serial: String
  let state: AdbDeviceState
  let transport: AdbTransportKind
  let model: String?
  let product: String?
  let deviceCode: String?
  var friendlyName: String? = nil

  var id: String { serial }

  var modelDisplayName: String? {
    guard let model, !model.isEmpty else { return nil }
    return model.replacingOccurrences(of: "_", with: " ")
  }

  var displayName: String {
    if let friendlyName {
      let trimmed = friendlyName.trimmingCharacters(in: .whitespacesAndNewlines)
      if !trimmed.isEmpty, trimmed.lowercased() != "null" {
        return trimmed
      }
    }
    if let modelDisplayName {
      return modelDisplayName
    }
    return serial
  }

  var connectionDetail: String {
    switch transport {
    case .usb:
      if let modelDisplayName, modelDisplayName != displayName {
        return "USB · \(modelDisplayName)"
      }
      return "USB"
    case .wireless:
      if serial.contains("._adb-tls-") || serial.contains("._adb.") {
        return "Wi-Fi"
      }
      if let colon = serial.lastIndex(of: ":") {
        let host = String(serial[..<colon])
        return "Wi-Fi · \(host)"
      }
      return "Wi-Fi"
    }
  }

  /// Matches Android's `Build.MODEL` (e.g. `SM-A346E`) against ADB's `model:` token (`SM_A346E`)
  /// using case-insensitive alphanumeric comparison so a phone can only control its own ADB session.
  func matchesAndroidModel(_ androidModel: String) -> Bool {
    guard let localModel = model else { return false }
    let lhs = Self.normalizedModelKey(localModel)
    let rhs = Self.normalizedModelKey(androidModel)
    return !lhs.isEmpty && lhs == rhs
  }

  private static func normalizedModelKey(_ value: String) -> String {
    String(value.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
  }
}

struct AdbDiscoveredEndpoint: Identifiable, Sendable, Equatable {
  enum Kind: String, Sendable, Equatable {
    case pairing = "Pairing"
    case connect = "Connect"
  }

  let id: String
  let name: String
  let host: String
  let port: UInt16
  let kind: Kind

  var address: String { "\(host):\(port)" }
}

enum AdbCommandError: LocalizedError, Equatable {
  case commandFailed(String)
  case invalidEndpoint(String)
  case invalidPairingCode
  case wifiAddressUnavailable

  var errorDescription: String? {
    switch self {
    case .commandFailed(let detail):
      return detail
    case .invalidEndpoint(let value):
      return "Enter a valid IP address and port (for example 192.168.1.42:5555), not '\(value)'."
    case .invalidPairingCode:
      return "Enter the 6-digit Wireless Debugging pairing code shown on your phone."
    case .wifiAddressUnavailable:
      return "Could not read your phone's Wi-Fi IP address. Connect both devices to the same Wi-Fi network and try again."
    }
  }
}

enum AdbDeviceParser {
  static func parse(_ output: String) -> [AdbDevice] {
    var devices: [AdbDevice] = []
    for rawLine in output.split(whereSeparator: \.isNewline) {
      let line = rawLine.trimmingCharacters(in: .whitespaces)
      guard !line.isEmpty else { continue }
      if line.hasPrefix("List of devices") || line.hasPrefix("*") { continue }

      let tokens = line.split(whereSeparator: \.isWhitespace).map(String.init)
      guard tokens.count >= 2 else { continue }
      let serial = tokens[0]
      let rawState = tokens[1]

      let state: AdbDeviceState = switch rawState {
      case "device": .ready
      case "unauthorized": .unauthorized
      case "offline": .offline
      default: .other(rawState)
      }

      var model: String?
      var product: String?
      var deviceCode: String?
      for token in tokens.dropFirst(2) {
        if token.hasPrefix("model:") {
          model = String(token.dropFirst("model:".count))
        } else if token.hasPrefix("product:") {
          product = String(token.dropFirst("product:".count))
        } else if token.hasPrefix("device:") {
          deviceCode = String(token.dropFirst("device:".count))
        }
      }

      let transport: AdbTransportKind = isWirelessSerial(serial) ? .wireless : .usb
      devices.append(
        AdbDevice(
          serial: serial,
          state: state,
          transport: transport,
          model: model,
          product: product,
          deviceCode: deviceCode
        )
      )
    }
    return devices
  }

  static func isWirelessSerial(_ serial: String) -> Bool {
    if serial.contains("._adb-tls-") || serial.contains("._adb.") {
      return true
    }
    if let colon = serial.lastIndex(of: ":"),
       let port = UInt16(serial[serial.index(after: colon)...]),
       port > 0 {
      return true
    }
    return false
  }

  static func parseWifiIPv4(_ output: String) -> String? {
    // 1. Prefer `ip route` output containing `src <ip>` on a non-loopback interface.
    for rawLine in output.split(whereSeparator: \.isNewline) {
      let tokens = rawLine.split(whereSeparator: \.isWhitespace).map(String.init)
      if let srcIndex = tokens.firstIndex(of: "src"), srcIndex + 1 < tokens.count {
        let candidate = tokens[srcIndex + 1]
        if isUsableLanIPv4(candidate) { return candidate }
      }
      if let inetIndex = tokens.firstIndex(of: "inet"), inetIndex + 1 < tokens.count {
        let cidr = tokens[inetIndex + 1]
        let candidate = cidr.split(separator: "/").first.map(String.init) ?? cidr
        if isUsableLanIPv4(candidate) { return candidate }
      }
    }
    return nil
  }

  static func isUsableLanIPv4(_ ip: String) -> Bool {
    let octets = ip.split(separator: ".").compactMap { UInt8($0) }
    guard octets.count == 4 else { return false }
    if octets[0] == 127 || octets[0] == 0 { return false }
    if octets[0] == 169 && octets[1] == 254 { return false }
    return true
  }

  static func sanitizeHostPort(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }
    guard let colon = trimmed.lastIndex(of: ":") else { return nil }
    let host = String(trimmed[..<colon])
    let portStr = String(trimmed[trimmed.index(after: colon)...])
    guard !host.isEmpty, let port = UInt16(portStr), port > 0 else { return nil }
    return "\(host):\(port)"
  }

  static func sanitizePairingCode(_ raw: String) -> String? {
    let digits = raw.filter(\.isNumber)
    guard digits.count == 6 else { return nil }
    return digits
  }
}

struct AdbDeviceController: Sendable {
  private let runner: any AdbProcessRunning

  init(runner: any AdbProcessRunning = AdbProcessRunner()) {
    self.runner = runner
  }

  func listDevices(adbURL: URL) async throws -> [AdbDevice] {
    let result = try await runner.run(
      executableURL: adbURL,
      arguments: ["devices", "-l"],
      environment: nil,
      timeout: .seconds(8)
    )
    if result.timedOut {
      throw AdbCommandError.commandFailed("ADB did not respond in time.")
    }
    guard result.succeeded else {
      let message = preferredMessage(result)
      throw AdbCommandError.commandFailed(message.isEmpty ? "Could not list ADB devices." : message)
    }
    return AdbDeviceParser.parse(result.stdout)
  }

  func resolveFriendlyName(adbURL: URL, serial: String) async -> String? {
    if let deviceName = try? await runner.run(
      executableURL: adbURL,
      arguments: ["-s", serial, "shell", "settings", "get", "global", "device_name"],
      environment: nil,
      timeout: .seconds(3)
    ), deviceName.succeeded, let clean = cleanFriendlyName(deviceName.stdout) {
      return clean
    }
    if let marketName = try? await runner.run(
      executableURL: adbURL,
      arguments: ["-s", serial, "shell", "getprop", "ro.product.marketname"],
      environment: nil,
      timeout: .seconds(3)
    ), marketName.succeeded, let clean = cleanFriendlyName(marketName.stdout) {
      return clean
    }
    return nil
  }

  private func cleanFriendlyName(_ raw: String) -> String? {
    let firstLine = raw.split(whereSeparator: \.isNewline).first.map(String.init) ?? raw
    let trimmed = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.lowercased() != "null" else { return nil }
    return trimmed
  }

  func switchToWireless(adbURL: URL, serial: String, port: UInt16 = 5555) async throws -> String {
    let routeOutput = try await runner.run(
      executableURL: adbURL,
      arguments: ["-s", serial, "shell", "ip", "route"],
      environment: nil,
      timeout: .seconds(6)
    )
    var ip = AdbDeviceParser.parseWifiIPv4(routeOutput.stdout)
    if ip == nil {
      let addrOutput = try await runner.run(
        executableURL: adbURL,
        arguments: ["-s", serial, "shell", "ip", "-f", "inet", "addr", "show", "wlan0"],
        environment: nil,
        timeout: .seconds(6)
      )
      ip = AdbDeviceParser.parseWifiIPv4(addrOutput.stdout)
    }
    guard let phoneIP = ip else {
      throw AdbCommandError.wifiAddressUnavailable
    }

    let tcpipResult = try await runner.run(
      executableURL: adbURL,
      arguments: ["-s", serial, "tcpip", String(port)],
      environment: nil,
      timeout: .seconds(8)
    )
    guard tcpipResult.succeeded else {
      let msg = preferredMessage(tcpipResult)
      throw AdbCommandError.commandFailed(msg.isEmpty ? "Could not enable wireless ADB on this phone." : msg)
    }

    // Give adbd a short moment to restart in TCP mode before connecting.
    try? await Task.sleep(for: .milliseconds(1200))

    let endpoint = "\(phoneIP):\(port)"
    try await connectWireless(adbURL: adbURL, endpoint: endpoint)
    return endpoint
  }

  func pairWireless(adbURL: URL, endpoint: String, code: String) async throws {
    guard let cleanEndpoint = AdbDeviceParser.sanitizeHostPort(endpoint) else {
      throw AdbCommandError.invalidEndpoint(endpoint)
    }
    guard let cleanCode = AdbDeviceParser.sanitizePairingCode(code) else {
      throw AdbCommandError.invalidPairingCode
    }
    let result = try await runner.run(
      executableURL: adbURL,
      arguments: ["pair", cleanEndpoint, cleanCode],
      environment: nil,
      timeout: .seconds(15)
    )
    let combined = "\(result.stdout)\n\(result.stderr)"
    if result.timedOut {
      throw AdbCommandError.commandFailed("Wireless pairing timed out. Keep the pairing screen open on your phone and try again.")
    }
    if !result.succeeded || combined.localizedCaseInsensitiveContains("failed:") {
      let msg = preferredMessage(result)
      throw AdbCommandError.commandFailed(msg.isEmpty ? "Wireless ADB pairing failed." : msg)
    }
  }

  func connectWireless(adbURL: URL, endpoint: String) async throws {
    guard let cleanEndpoint = AdbDeviceParser.sanitizeHostPort(endpoint) else {
      throw AdbCommandError.invalidEndpoint(endpoint)
    }
    let result = try await runner.run(
      executableURL: adbURL,
      arguments: ["connect", cleanEndpoint],
      environment: nil,
      timeout: .seconds(10)
    )
    let combined = "\(result.stdout)\n\(result.stderr)"
    if result.timedOut {
      throw AdbCommandError.commandFailed("Timed out connecting to \(cleanEndpoint).")
    }
    if !result.succeeded
        || combined.localizedCaseInsensitiveContains("unable to connect")
        || combined.localizedCaseInsensitiveContains("failed to connect")
        || combined.localizedCaseInsensitiveContains("cannot connect") {
      let msg = preferredMessage(result)
      throw AdbCommandError.commandFailed(msg.isEmpty ? "Could not connect to \(cleanEndpoint)." : msg)
    }
  }

  func disconnectWireless(adbURL: URL, serial: String) async throws {
    let result = try await runner.run(
      executableURL: adbURL,
      arguments: ["disconnect", serial],
      environment: nil,
      timeout: .seconds(8)
    )
    guard result.succeeded else {
      let msg = preferredMessage(result)
      throw AdbCommandError.commandFailed(msg.isEmpty ? "Could not disconnect \(serial)." : msg)
    }
  }

  private func preferredMessage(_ output: AdbProcessOutput) -> String {
    let err = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
    if !err.isEmpty { return err }
    return output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

/// Discovers Android 11+ Wireless Debugging services on the local network via passive mDNS resolution
/// (never opens a TCP connection to the pairing port) while the pairing sheet is open.
@MainActor final class AdbWirelessDiscoveryBrowser: NSObject {
  var onEndpointsChanged: ([AdbDiscoveredEndpoint]) -> Void = { _ in }

  private var pairingBrowser: NWBrowser?
  private var connectBrowser: NWBrowser?
  private var resolvers: [String: NetService] = [:]
  private var serviceKinds: [ObjectIdentifier: (key: String, kind: AdbDiscoveredEndpoint.Kind)] = [:]
  private var endpointsByKey: [String: AdbDiscoveredEndpoint] = [:]
  private let queue = DispatchQueue(label: "anice.adb.wireless.discovery")

  func start() {
    stop()
    pairingBrowser = startBrowser(type: "_adb-tls-pairing._tcp", kind: .pairing)
    connectBrowser = startBrowser(type: "_adb-tls-connect._tcp", kind: .connect)
  }

  func stop() {
    pairingBrowser?.cancel()
    pairingBrowser = nil
    connectBrowser?.cancel()
    connectBrowser = nil
    for service in resolvers.values {
      service.delegate = nil
      service.stop()
    }
    resolvers.removeAll()
    serviceKinds.removeAll()
    endpointsByKey.removeAll()
    onEndpointsChanged([])
  }

  private func startBrowser(type: String, kind: AdbDiscoveredEndpoint.Kind) -> NWBrowser {
    let descriptor = NWBrowser.Descriptor.bonjour(type: type, domain: "local.")
    let browser = NWBrowser(for: descriptor, using: .tcp)
    browser.browseResultsChangedHandler = { [weak self] results, _ in
      Task { @MainActor [weak self] in
        self?.handleBrowseResults(results, kind: kind)
      }
    }
    browser.start(queue: queue)
    return browser
  }

  private func handleBrowseResults(_ results: Set<NWBrowser.Result>, kind: AdbDiscoveredEndpoint.Kind) {
    var activeKeys = Set<String>()
    for result in results {
      guard case .service(let name, let type, let domain, _) = result.endpoint else { continue }
      let key = "\(kind.rawValue):\(name)"
      activeKeys.insert(key)
      if endpointsByKey[key] == nil && resolvers[key] == nil {
        let service = NetService(domain: domain, type: type, name: name)
        service.delegate = self
        resolvers[key] = service
        serviceKinds[ObjectIdentifier(service)] = (key, kind)
        service.resolve(withTimeout: 5.0)
      }
    }

    for key in endpointsByKey.keys where key.hasPrefix("\(kind.rawValue):") && !activeKeys.contains(key) {
      endpointsByKey.removeValue(forKey: key)
    }
    for key in resolvers.keys where key.hasPrefix("\(kind.rawValue):") && !activeKeys.contains(key) {
      if let service = resolvers.removeValue(forKey: key) {
        service.delegate = nil
        service.stop()
        serviceKinds.removeValue(forKey: ObjectIdentifier(service))
      }
    }
    publish()
  }

  private func publish() {
    let sorted = endpointsByKey.values.sorted {
      if $0.kind != $1.kind { return $0.kind == .pairing }
      return $0.address < $1.address
    }
    onEndpointsChanged(sorted)
  }

  private static func extractIPv4(from addresses: [Data]) -> String? {
    for data in addresses {
      var hostBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      let result: String? = data.withUnsafeBytes { rawBuffer in
        guard let base = rawBuffer.baseAddress else { return nil }
        let sockAddr = base.assumingMemoryBound(to: sockaddr.self)
        guard Int32(sockAddr.pointee.sa_family) == AF_INET else { return nil }
        let status = getnameinfo(
          sockAddr,
          socklen_t(data.count),
          &hostBuffer,
          socklen_t(hostBuffer.count),
          nil,
          0,
          NI_NUMERICHOST
        )
        guard status == 0 else { return nil }
        let length = hostBuffer.firstIndex(of: 0) ?? hostBuffer.count
        let bytes = hostBuffer[..<length].map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
      }
      if let ip = result, AdbDeviceParser.isUsableLanIPv4(ip) {
        return ip
      }
    }
    return nil
  }
}

extension AdbWirelessDiscoveryBrowser: NetServiceDelegate {
  nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
    let port = sender.port
    let addresses = sender.addresses ?? []
    let name = sender.name
    let id = ObjectIdentifier(sender)
    Task { @MainActor [weak self] in
      guard let self, let info = self.serviceKinds.removeValue(forKey: id) else { return }
      self.resolvers.removeValue(forKey: info.key)?.stop()
      guard port > 0, port <= Int(UInt16.max), let host = Self.extractIPv4(from: addresses) else { return }
      self.endpointsByKey[info.key] = AdbDiscoveredEndpoint(
        id: info.key,
        name: name,
        host: host,
        port: UInt16(port),
        kind: info.kind
      )
      self.publish()
    }
  }

  nonisolated func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
    let id = ObjectIdentifier(sender)
    Task { @MainActor [weak self] in
      guard let self, let info = self.serviceKinds.removeValue(forKey: id) else { return }
      self.resolvers.removeValue(forKey: info.key)?.stop()
    }
  }
}
