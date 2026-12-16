// SPDX-License-Identifier: GPL-3.0-or-later
// Parses ADB device inventory, executes USB/Wireless ADB commands, and discovers Android Wireless Debugging endpoints.
import Darwin
import Foundation
import Network

enum AdbTransportKind: String, Sendable, Equatable {
  case usb
  case wireless
}

enum AdbDeviceState: Sendable, Equatable {
  case ready
  case unauthorized
  case offline
  case other(String)
}

struct AdbDevice: Identifiable, Sendable, Equatable {
  let serial: String
  let state: AdbDeviceState
  let transport: AdbTransportKind
  let model: String?
  var friendlyName: String? = nil

  var id: String { serial }

  var modelDisplayName: String? {
    guard let model, !model.isEmpty else { return nil }
    return model.replacingOccurrences(of: "_", with: " ")
  }

  var displayName: String {
    if let friendlyName, let clean = AdbDeviceParser.cleanDisplayName(friendlyName) {
      return clean
    }
    return modelDisplayName ?? serial
  }

  var connectionDetail: String {
    switch transport {
    case .usb:
      if let modelDisplayName, modelDisplayName != displayName {
        return "USB · \(modelDisplayName)"
      }
      return "USB"
    case .wireless:
      if serial.contains("._adb-tls-") || serial.contains("._adb.") { return "Wi-Fi" }
      if let colon = serial.lastIndex(of: ":") {
        return "Wi-Fi · \(serial[..<colon])"
      }
      return "Wi-Fi"
    }
  }

  /// Matches Android's `Build.MODEL` (e.g. `SM-A346E`) against ADB's `model:` token (`SM_A346E`).
  func matchesAndroidModel(_ androidModel: String) -> Bool {
    guard let localModel = model else { return false }
    return Self.normalizedEqual(localModel, androidModel)
  }

  /// Matches a paired peer's displayed name against either the ADB model token or queried friendly name.
  func matchesPeerName(_ name: String) -> Bool {
    if matchesAndroidModel(name) { return true }
    guard let friendlyName else { return false }
    return Self.normalizedEqual(friendlyName, name)
  }

  private static func normalizedEqual(_ lhsRaw: String, _ rhsRaw: String) -> Bool {
    let lhs = normalizedModelKey(lhsRaw)
    let rhs = normalizedModelKey(rhsRaw)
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
    case .commandFailed(let detail): return detail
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
  static func cleanDisplayName(_ raw: String) -> String? {
    let firstLine = raw.split(whereSeparator: \.isNewline).first.map(String.init) ?? raw
    let trimmed = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.lowercased() != "null" else { return nil }
    return trimmed
  }

  static func parse(_ output: String) -> [AdbDevice] {
    var devices: [AdbDevice] = []
    for rawLine in output.split(whereSeparator: \.isNewline) {
      let line = rawLine.trimmingCharacters(in: .whitespaces)
      guard !line.isEmpty,
            !line.hasPrefix("List of devices"),
            !line.hasPrefix("*"),
            !line.hasPrefix("adb server version") else { continue }

      let tokens = line.split(whereSeparator: \.isWhitespace).map(String.init)
      guard tokens.count >= 2 else { continue }
      let serial = tokens[0]
      let state: AdbDeviceState = switch tokens[1] {
      case "device": .ready
      case "unauthorized": .unauthorized
      case "offline": .offline
      default: .other(tokens[1])
      }
      let model = tokens.dropFirst(2)
        .first { $0.hasPrefix("model:") }
        .map { String($0.dropFirst("model:".count)) }

      devices.append(
        AdbDevice(
          serial: serial,
          state: state,
          transport: isWirelessSerial(serial) ? .wireless : .usb,
          model: model
        )
      )
    }
    return devices
  }

  static func isWirelessSerial(_ serial: String) -> Bool {
    if serial.contains("._adb-tls-") || serial.contains("._adb.") { return true }
    if let colon = serial.lastIndex(of: ":"),
       let port = UInt16(serial[serial.index(after: colon)...]),
       port > 0 {
      return true
    }
    return false
  }

  static func parseWifiIPv4(_ output: String, requireWlan: Bool = false) -> String? {
    var fallback: String?
    for rawLine in output.split(whereSeparator: \.isNewline) {
      let tokens = rawLine.split(whereSeparator: \.isWhitespace).map(String.init)
      let isWlanLine = tokens.indices.contains(where: { index in
        tokens[index] == "dev" && index + 1 < tokens.count && tokens[index + 1].hasPrefix("wlan")
      }) || tokens.contains(where: { $0.hasPrefix("wlan") })

      var candidate: String?
      if let srcIndex = tokens.firstIndex(of: "src"), srcIndex + 1 < tokens.count {
        candidate = tokens[srcIndex + 1]
      } else if let inetIndex = tokens.firstIndex(of: "inet"), inetIndex + 1 < tokens.count {
        candidate = tokens[inetIndex + 1].split(separator: "/").first.map(String.init)
      }
      guard let ip = candidate, isUsableLanIPv4(ip) else { continue }
      if isWlanLine { return ip }
      if !requireWlan, fallback == nil { fallback = ip }
    }
    return fallback
  }

  static func isUsableLanIPv4(_ ip: String) -> Bool {
    let octets = ip.split(separator: ".").compactMap { UInt8($0) }
    guard octets.count == 4 else { return false }
    return octets[0] != 127 && octets[0] != 0 && !(octets[0] == 169 && octets[1] == 254)
  }

  static func sanitizeHostPort(_ raw: String) -> String? {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }
    guard let colon = trimmed.lastIndex(of: ":") else { return nil }
    let host = String(trimmed[..<colon])
    let portStr = String(trimmed[trimmed.index(after: colon)...])
    guard !host.isEmpty, !host.hasPrefix("-"), let port = UInt16(portStr), port > 0 else { return nil }
    let validHost: Bool
    if host.hasPrefix("[") && host.hasSuffix("]") {
      let inner = host.dropFirst().dropLast()
      validHost = !inner.isEmpty && inner.allSatisfy { $0.isHexDigit || $0 == ":" }
    } else {
      validHost = host.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }
    }
    guard validHost else { return nil }
    return "\(host):\(port)"
  }

  static func sanitizePairingCode(_ raw: String) -> String? {
    let digits = raw.filter(\.isNumber)
    return digits.count == 6 ? digits : nil
  }
}

struct AdbDeviceController: Sendable {
  private let runner: any AdbProcessRunning

  init(runner: any AdbProcessRunning = AdbProcessRunner()) {
    self.runner = runner
  }

  private func runAdb(_ adbURL: URL, _ arguments: [String], timeout: Duration = .seconds(8)) async throws -> AdbProcessOutput {
    try await runner.run(executableURL: adbURL, arguments: arguments, timeout: timeout)
  }

  func listDevices(adbURL: URL) async throws -> [AdbDevice] {
    let result = try await runAdb(adbURL, ["devices", "-l"])
    if result.timedOut { throw AdbCommandError.commandFailed("ADB did not respond in time.") }
    guard result.succeeded else {
      let msg = preferredMessage(result)
      throw AdbCommandError.commandFailed(msg.isEmpty ? "Could not list ADB devices." : msg)
    }
    return AdbDeviceParser.parse(result.stdout)
  }

  func resolveFriendlyName(adbURL: URL, serial: String) async -> String? {
    for args in [
      ["-s", serial, "shell", "settings", "get", "global", "device_name"],
      ["-s", serial, "shell", "getprop", "ro.product.marketname"]
    ] {
      if let out = try? await runAdb(adbURL, args, timeout: .seconds(3)),
         out.succeeded,
         let clean = AdbDeviceParser.cleanDisplayName(out.stdout) {
        return clean
      }
    }
    return nil
  }

  func switchToWireless(adbURL: URL, serial: String, port: UInt16 = 5555) async throws -> String {
    let routeOutput = try await runAdb(adbURL, ["-s", serial, "shell", "ip", "route"], timeout: .seconds(6))
    var ip = AdbDeviceParser.parseWifiIPv4(routeOutput.stdout, requireWlan: true)
    if ip == nil {
      let addrOutput = try await runAdb(adbURL, ["-s", serial, "shell", "ip", "-f", "inet", "addr", "show", "wlan0"], timeout: .seconds(6))
      ip = AdbDeviceParser.parseWifiIPv4(addrOutput.stdout)
        ?? AdbDeviceParser.parseWifiIPv4(routeOutput.stdout)
    }
    guard let phoneIP = ip else { throw AdbCommandError.wifiAddressUnavailable }

    let tcpipResult = try await runAdb(adbURL, ["-s", serial, "tcpip", String(port)])
    guard tcpipResult.succeeded else {
      let msg = preferredMessage(tcpipResult)
      throw AdbCommandError.commandFailed(msg.isEmpty ? "Could not enable wireless ADB on this phone." : msg)
    }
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
    let result = try await runAdb(adbURL, ["pair", cleanEndpoint, cleanCode], timeout: .seconds(15))
    if result.timedOut {
      throw AdbCommandError.commandFailed("Wireless pairing timed out. Keep the pairing screen open on your phone and try again.")
    }
    let combined = "\(result.stdout)\n\(result.stderr)"
    if !result.succeeded || combined.localizedCaseInsensitiveContains("failed:") {
      let msg = preferredMessage(result)
      throw AdbCommandError.commandFailed(msg.isEmpty ? "Wireless ADB pairing failed." : msg)
    }
  }

  func connectWireless(adbURL: URL, endpoint: String) async throws {
    guard let cleanEndpoint = AdbDeviceParser.sanitizeHostPort(endpoint) else {
      throw AdbCommandError.invalidEndpoint(endpoint)
    }
    let result = try await runAdb(adbURL, ["connect", cleanEndpoint], timeout: .seconds(10))
    if result.timedOut { throw AdbCommandError.commandFailed("Timed out connecting to \(cleanEndpoint).") }
    let combined = "\(result.stdout)\n\(result.stderr)"
    if !result.succeeded
        || combined.localizedCaseInsensitiveContains("unable to connect")
        || combined.localizedCaseInsensitiveContains("failed to connect")
        || combined.localizedCaseInsensitiveContains("cannot connect") {
      let msg = preferredMessage(result)
      throw AdbCommandError.commandFailed(msg.isEmpty ? "Could not connect to \(cleanEndpoint)." : msg)
    }
  }

  func disconnectWireless(adbURL: URL, serial: String) async throws {
    let result = try await runAdb(adbURL, ["disconnect", serial])
    if result.timedOut { throw AdbCommandError.commandFailed("Timed out disconnecting \(serial).") }
    let combined = "\(result.stdout)\n\(result.stderr)"
    guard result.succeeded, !combined.localizedCaseInsensitiveContains("error:") else {
      let msg = preferredMessage(result)
      throw AdbCommandError.commandFailed(msg.isEmpty ? "Could not disconnect \(serial)." : msg)
    }
  }

  private func preferredMessage(_ output: AdbProcessOutput) -> String {
    let err = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
    return err.isEmpty ? output.stdout.trimmingCharacters(in: .whitespacesAndNewlines) : err
  }
}

/// Discovers Android 11+ Wireless Debugging services on the local network via passive mDNS resolution
/// (never opens a TCP connection to the pairing port) while the pairing sheet is open.
@MainActor final class AdbWirelessDiscoveryBrowser: NSObject {
  var onEndpointsChanged: ([AdbDiscoveredEndpoint]) -> Void = { _ in }

  private var generation: UInt64 = 0
  nonisolated(unsafe) private var pairingBrowser: NWBrowser?
  nonisolated(unsafe) private var connectBrowser: NWBrowser?
  nonisolated(unsafe) private var resolvers: [String: NetService] = [:]
  private var serviceKinds: [ObjectIdentifier: (key: String, kind: AdbDiscoveredEndpoint.Kind, generation: UInt64)] = [:]
  private var endpointsByKey: [String: AdbDiscoveredEndpoint] = [:]
  private let queue = DispatchQueue(label: "anice.adb.wireless.discovery")

  deinit {
    pairingBrowser?.cancel()
    connectBrowser?.cancel()
    for service in resolvers.values {
      service.delegate = nil
      service.stop()
    }
  }

  func start() {
    stop()
    let current = generation
    pairingBrowser = startBrowser(type: "_adb-tls-pairing._tcp", kind: .pairing, generation: current)
    connectBrowser = startBrowser(type: "_adb-tls-connect._tcp", kind: .connect, generation: current)
  }

  func stop() {
    generation &+= 1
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

  private func startBrowser(type: String, kind: AdbDiscoveredEndpoint.Kind, generation: UInt64) -> NWBrowser {
    let browser = NWBrowser(for: .bonjour(type: type, domain: "local."), using: .tcp)
    browser.browseResultsChangedHandler = { [weak self] results, _ in
      Task { @MainActor [weak self] in
        guard let self, self.generation == generation else { return }
        self.handleBrowseResults(results, kind: kind, generation: generation)
      }
    }
    browser.start(queue: queue)
    return browser
  }

  private func handleBrowseResults(_ results: Set<NWBrowser.Result>, kind: AdbDiscoveredEndpoint.Kind, generation: UInt64) {
    var activeKeys = Set<String>()
    for result in results {
      guard case .service(let name, let type, let domain, _) = result.endpoint else { continue }
      let key = "\(kind.rawValue):\(name)"
      activeKeys.insert(key)
      if endpointsByKey[key] == nil && resolvers[key] == nil {
        let service = NetService(domain: domain, type: type, name: name)
        service.delegate = self
        resolvers[key] = service
        serviceKinds[ObjectIdentifier(service)] = (key, kind, generation)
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
      $0.kind != $1.kind ? $0.kind == .pairing : $0.address < $1.address
    }
    onEndpointsChanged(sorted)
  }

  private static func extractIPv4(from addresses: [Data]) -> String? {
    for data in addresses where data.count >= MemoryLayout<sockaddr_in>.size {
      let ip: String? = data.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return nil }
        let addr = base.assumingMemoryBound(to: sockaddr_in.self)
        guard Int32(addr.pointee.sin_family) == AF_INET else { return nil }
        var inAddr = addr.pointee.sin_addr
        var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        guard inet_ntop(AF_INET, &inAddr, &buf, socklen_t(buf.count)) != nil else { return nil }
        let len = buf.firstIndex(of: 0) ?? buf.count
        return String(decoding: buf[..<len].map { UInt8(bitPattern: $0) }, as: UTF8.self)
      }
      if let ip, AdbDeviceParser.isUsableLanIPv4(ip) { return ip }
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
      guard let self, let info = self.serviceKinds[id], info.generation == self.generation else { return }
      // Keep resolving if Bonjour delivered IPv6 first; stop only once a usable IPv4 arrives.
      guard port > 0, port <= Int(UInt16.max), let host = Self.extractIPv4(from: addresses) else { return }
      self.serviceKinds.removeValue(forKey: id)
      if let service = self.resolvers.removeValue(forKey: info.key) {
        service.delegate = nil
        service.stop()
      }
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
      guard let self, let info = self.serviceKinds.removeValue(forKey: id), info.generation == self.generation else { return }
      if let service = self.resolvers.removeValue(forKey: info.key) {
        service.delegate = nil
        service.stop()
      }
    }
  }
}

/// Parses ADB `track-devices` 4-hex-digit length-prefixed frames, skipping optional daemon startup banners.
struct AdbTrackDevicesFrameParser: Sendable {
  private static let maxBufferBytes = 64 * 1024
  private var buffer = Data()

  mutating func append(_ chunk: Data) -> Int {
    guard !chunk.isEmpty else { return 0 }
    if buffer.count + chunk.count > Self.maxBufferBytes {
      buffer.removeAll(keepingCapacity: false)
      return 0
    }
    buffer.append(chunk)
    var frames = 0
    while !buffer.isEmpty {
      if buffer.first == 0x2A { // '*' daemon startup banner line
        guard let newline = buffer.firstIndex(of: 0x0A) else { break }
        buffer.removeSubrange(buffer.startIndex...newline)
        continue
      }
      guard buffer.count >= 4 else { break }
      let headerEnd = buffer.index(buffer.startIndex, offsetBy: 4)
      let header = String(decoding: buffer[buffer.startIndex..<headerEnd], as: UTF8.self)
      guard header.count == 4, let payloadLength = Int(header, radix: 16), payloadLength >= 0 else {
        buffer.removeAll(keepingCapacity: false)
        break
      }
      let frameLength = 4 + payloadLength
      guard buffer.count >= frameLength else { break }
      let frameEnd = buffer.index(buffer.startIndex, offsetBy: frameLength)
      buffer.removeSubrange(buffer.startIndex..<frameEnd)
      frames += 1
    }
    return frames
  }
}

/// Thread-safe box for `AdbTrackDevicesFrameParser` inside `FileHandle.readabilityHandler`.
private final class LockedTrackDevicesParser: @unchecked Sendable {
  private let lock = NSLock()
  private var parser = AdbTrackDevicesFrameParser()

  func append(_ chunk: Data) -> Int {
    lock.withLock { parser.append(chunk) }
  }
}

/// Watches `adb track-devices` over a long-lived pipe so device list updates are event-driven instead of polled.
@MainActor final class AdbDeviceTracker {
  var onDevicesChanged: () -> Void = {}

  private var currentAdbURL: URL?
  private var generation: UInt64 = 0
  private var consecutiveRestarts = 0
  nonisolated(unsafe) private var process: Process?
  nonisolated(unsafe) private var readHandle: FileHandle?
  nonisolated(unsafe) private var debounceTask: Task<Void, Never>?
  nonisolated(unsafe) private var restartTask: Task<Void, Never>?

  deinit {
    debounceTask?.cancel()
    restartTask?.cancel()
    readHandle?.readabilityHandler = nil
    try? readHandle?.close()
    if let process, process.isRunning {
      process.terminate()
    }
  }

  func start(adbURL: URL) {
    if currentAdbURL == adbURL, process?.isRunning == true {
      return
    }
    stop()
    currentAdbURL = adbURL
    launchProcess(adbURL: adbURL, generation: generation)
  }

  func stop() {
    generation &+= 1
    currentAdbURL = nil
    consecutiveRestarts = 0
    debounceTask?.cancel()
    debounceTask = nil
    restartTask?.cancel()
    restartTask = nil
    cleanupProcess()
  }

  private func cleanupProcess() {
    readHandle?.readabilityHandler = nil
    try? readHandle?.close()
    readHandle = nil
    if let process, process.isRunning {
      process.terminate()
    }
    process = nil
  }

  private func launchProcess(adbURL: URL, generation: UInt64) {
    cleanupProcess()
    let pipe = Pipe()
    let proc = Process()
    proc.executableURL = adbURL
    proc.arguments = ["track-devices"]
    proc.standardInput = FileHandle.nullDevice
    proc.standardError = FileHandle.nullDevice
    proc.standardOutput = pipe

    let handle = pipe.fileHandleForReading
    let parser = LockedTrackDevicesParser()

    handle.readabilityHandler = { [weak self] fileHandle in
      let chunk = fileHandle.availableData
      if chunk.isEmpty {
        fileHandle.readabilityHandler = nil
        Task { @MainActor [weak self] in
          self?.handleEOF(adbURL: adbURL, generation: generation)
        }
        return
      }
      let frames = parser.append(chunk)
      if frames > 0 {
        Task { @MainActor [weak self] in
          self?.handleFrames(generation: generation)
        }
      }
    }

    do {
      try proc.run()
      self.process = proc
      self.readHandle = handle
    } catch {
      handle.readabilityHandler = nil
      try? handle.close()
      handleEOF(adbURL: adbURL, generation: generation)
    }
  }

  private func handleFrames(generation: UInt64) {
    guard self.generation == generation else { return }
    consecutiveRestarts = 0
    debounceTask?.cancel()
    debounceTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(150))
      guard !Task.isCancelled, let self, self.generation == generation else { return }
      self.onDevicesChanged()
    }
  }

  private func handleEOF(adbURL: URL, generation: UInt64) {
    guard self.generation == generation, currentAdbURL == adbURL else { return }
    cleanupProcess()
    let delaySeconds = min(15, 2 << min(consecutiveRestarts, 3))
    consecutiveRestarts += 1
    restartTask?.cancel()
    restartTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(delaySeconds))
      guard !Task.isCancelled, let self, self.generation == generation, self.currentAdbURL == adbURL else { return }
      self.launchProcess(adbURL: adbURL, generation: generation)
    }
  }
}
